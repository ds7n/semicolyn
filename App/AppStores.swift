// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import SemicolynKit

/// A live session whose in-memory predictor engine can be reset by a panic-purge
/// (and whose learned word count Settings shows). Kept minimal so `AppStores` holds
/// only a weak, narrow reference to the active session rather than the whole view-model. `ConnectionViewModel`
/// conforms; `AppStores.purgePredictorLearned()` calls it before the disk delete.
@MainActor
protocol PredictorPurgeable: AnyObject {
    /// Reset the running predictor engine to empty (seed preserved) so no stale
    /// learned state can be flushed back to disk after a purge.
    func purgeLearnedEngine() async
    /// The running engine's learned word count (unigram literals), for the Settings
    /// "Learned words" row while this session is open.
    func learnedWordCount() async -> Int
}

/// The app's composition root for the live storage stack: hosts via `HostStore`
/// (encrypted records on disk), host keys via `HostKeyStore` (Keychain), and
/// trust decisions via `HostKeyTrustEvaluator`. Singleton lifetime matches the app.
@MainActor
final class AppStores: ObservableObject {
    /// Shared instance, initialized once at app startup via `try!`.
    static let shared = try! AppStores()

    let hosts: HostStore
    let hostKeys: HostKeyStore
    let trust: HostKeyTrustEvaluator
    /// The Keychain-backed secret store. Exposed so the host editor can persist
    /// and resolve host passwords via `SecretRef.password(id:)`.
    let secrets: SecretStore
    /// Mint/import + resolve SSH identities (publickey auth).
    let identities: IdentityService
    /// Two-tier connection-resume store: non-secret `ResumableSession` metadata in
    /// `EncryptedRecordStore` + the reconnect secret in the Keychain. Held under the
    /// same `@MainActor` confinement as the other stores (it is not `Sendable`, its
    /// deps aren't). The App-side `ResumeCoordinator` wraps it.
    let resumableSessions: ResumableSessionStore
    /// The `EncryptedRecordStore` backing `resumableSessions` (same blob backend +
    /// record key). Held so `moshState` can share the identical instance rather than
    /// re-deriving a second store over the same key.
    private let encryptedRecords: EncryptedRecordStore
    /// Terminal rendering preferences (font, cursor, scrollback).
    let terminalSettings = TerminalSettingsStore()
    /// User keybar customization (three-region slot layout + library), sealed in the
    /// record store (privacy audit P-L1).
    let keybarSettings: KeybarSettingsStore
    /// User-selected theme id (Appearance), persisted. The root view resolves it
    /// through the Pro-gate and injects the result into `\.theme`.
    let appearance = ThemeSettingsStore()
    /// Pro entitlement (stub seam; real StoreKit is a later slice).
    let pro = ProStore()
    /// App-side connection-resume orchestrator over `resumableSessions`. Shared so the
    /// capture edge (`ConnectionViewModel`), the launch-resume flow (`HostListView`),
    /// and the banner/prompt (`SessionView`) all read/write one store.
    private(set) lazy var resume = ResumeCoordinator(store: resumableSessions)
    /// Encrypted, device-local store for the latest mosh transport-state blob per
    /// session (crypto seq + screen). Shares the record store + key with `resume`.
    private(set) lazy var moshState = MoshStateBlobStore(records: encryptedRecords)
    /// Base Application Support directory (`…/semicolyn/`). Retained so store
    /// factory methods can build sub-paths without repeating the FileManager call.
    private let baseDirectory: URL
    /// The sealed learned-vocabulary store (`predictor/learned.sealed`), built in
    /// `init` with the record key so the key itself isn't kept on the instance.
    private let learnedStore: LearnedStore

    /// Initializes the storage stack: Application Support directory, Keychain
    /// secrets, AES record key, file-backed blob store, and trust evaluator.
    ///
    /// - Throws: `KeychainError` if Keychain operations fail, or `FileBlobStore`
    ///   errors if the Application Support directory cannot be created.
    init() throws {
        let dir = try Self.baseDirectoryURL()
        self.baseDirectory = dir

        // Keychain-backed secrets (iCloud Keychain synced).
        let secrets = KeychainSecretStore()

        // Security audit M4: credentials written before the per-item accessibility change
        // are `AfterFirstUnlock`; move them to `WhenUnlocked`. A failure (e.g. launched
        // while locked) leaves them as they were and the next launch retries.
        do {
            let result = try secrets.migrateAccessibility()
            DebugLog.shared.log(.lifecycle,
                "keychain:accessibility migrated=\(result.changed) failed=\(result.failed)")
        } catch {
            DebugLog.shared.log(.lifecycle, "keychain:accessibility migrate-failed error=\(error)")
        }

        // Generate or retrieve the AES-256 record encryption key.
        let key = try recordKey(in: secrets)
        self.learnedStore = LearnedStore(
            directory: dir.appendingPathComponent("predictor", isDirectory: true), key: key)

        // File-backed blob store for encrypted host records.
        let blobs = FileBlobStore(directory: try Self.recordsDirectory())
        Self.excludeSessionStateFromBackup(blobs)

        // Encrypted record store wraps the blob store with AES-GCM sealing.
        self.hosts = HostStore(records: EncryptedRecordStore(backend: blobs, key: key))

        // Expose the secret store so the host editor can persist/resolve passwords.
        self.secrets = secrets

        // Host-key store for TOFU host-key tracking (Keychain-backed).
        self.hostKeys = HostKeyStore(secrets: secrets)

        // Trust evaluator for first-trust and key-rotation decisions.
        self.trust = HostKeyTrustEvaluator(store: hostKeys)

        // Identity service: mint/import + resolve SSH identities for publickey auth.
        // Constructed last so both `self.hosts` and `self.secrets` are already set.
        self.identities = IdentityService(store: self.hosts, secrets: secrets, minter: CoreIdentityMinter())

        // Connection-resume store: a SEPARATE `EncryptedRecordStore` over the SAME
        // blob store + record key as `hosts` (the record TYPE, not the store, keys the
        // namespace, so reusing blobs+key is safe and correct). `hostExists` resolves a
        // saved-host UUID at reconcile time. It is `@Sendable`, but `reconcile()` is
        // only ever invoked synchronously on the main actor (via
        // `ResumeCoordinator.resumeOnLaunch`), so reading the main-actor-confined
        // `HostStore` under `MainActor.assumeIsolated` is concurrency-correct here
        // (the alternative, snapshotting host IDs at construction, is WRONG: the host
        // library changes over the app's lifetime, so a stale snapshot would keep
        // orphaned records or prune live ones). `AppStores.shared` is read (not the
        // still-initializing `self`) so the closure never captures a partially-built
        // instance; by the time `reconcile()` runs, `shared` is fully assigned.
        // Resume reconnect secrets get a SEPARATE, NON-synchronizable Keychain store:
        // the spec ("Two-tier storage") requires the ephemeral per-session Mosh
        // reattach key to be `AfterFirstUnlock` AND NOT iCloud-synced (it is device-
        // local roaming state, not a credential to fan out across the user's devices).
        // The main `secrets` store stays synchronizable (identities/hosts/passwords ride
        // iCloud Keychain). `resumeSecret/<uuid>` accounts live in a distinct item space
        // (sync vs non-sync are separate query domains), so there is no collision.
        let resumeSecrets = KeychainSecretStore(synchronizable: false)
        self.encryptedRecords = EncryptedRecordStore(backend: blobs, key: key)
        self.keybarSettings = KeybarSettingsStore(records: encryptedRecords)
        self.resumableSessions = ResumableSessionStore(
            records: encryptedRecords,
            secrets: resumeSecrets,
            hostExists: { hostID in
                MainActor.assumeIsolated { () -> Bool in
                    // A host that can't be read now is not a deleted host: keep its resume
                    // record (reconcile deletes on "false").
                    do {
                        return try AppStores.shared.hosts.host(id: hostID) != nil
                    } catch {
                        DebugLog.shared.log(.connect, "resume:reconcile host unreadable (\(error)), record kept")
                        return true
                    }
                }
            })

        // The single-ranker predictor reads the shipped dictionaries directly from the
        // bundle (`englishDictionary()` / `commandTree()`), so the copies the old seeds
        // installed under Application Support are dead weight: delete them.
        removeLegacySeedInstalls()
        // Builds that attached through a tmux session of their own remembered the last
        // window per host and tmux session here; nothing reads it now.
        UserDefaults.standard.removeObject(forKey: Self.retiredTmuxWindowMemoryKey)
    }

    /// The UserDefaults key of the retired per-host last-window memory (window ids by
    /// `"<host UUID>/<session name>"`), removed at launch.
    private static let retiredTmuxWindowMemoryKey = "tmuxLastWindow"

    // MARK: - Locations

    /// `Application Support/semicolyn/`, created if needed. Nonisolated so the
    /// thread-safe `LogServerStore` can find the records without the main actor.
    nonisolated static func baseDirectoryURL() throws -> URL {
        try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                    appropriateFor: nil, create: true)
            .appendingPathComponent("semicolyn", isDirectory: true)
    }

    /// `Application Support/semicolyn/records/`: the encrypted record files.
    nonisolated static func recordsDirectory() throws -> URL {
        try baseDirectoryURL().appendingPathComponent("records", isDirectory: true)
    }

    // MARK: - Host deletion

    /// Deletes a host with everything kept for it: the record, its trusted host keys
    /// and saved password (Keychain), and any resume record with its secret and Mosh
    /// snapshot. The one path both the Hosts list and the host editor use.
    ///
    /// - Throws: `StoreError.jumpHostInUse` when another host uses it as a jump host
    ///   (nothing is deleted), or a store/Keychain error.
    func deleteHost(id: UUID) throws {
        try deleteHostAndSecrets(id: id, hosts: hosts, secrets: secrets)
        resume.clear(hostID: id)
    }

    // MARK: - Erase All Data

    /// Live sessions on screen. Erase All Data is only offered at zero, so no session
    /// can write its state back after the erase.
    @Published private(set) var openSessions = 0
    func sessionOpened() { openSessions += 1 }
    func sessionClosed() { openSessions = max(0, openSessions - 1) }

    /// Erases the app's data on this device and returns the app to its first-launch
    /// state (privacy audit P-M2): every record, learned word, imported font, setting
    /// and device-only Keychain item. With `alsoFromOtherDevices`, also the iCloud
    /// Keychain passwords, keys and host keys, which removes them from the user's
    /// other devices. The in-memory stores are reset to match.
    ///
    /// - Throws: `EraseIncomplete` naming what couldn't be removed; everything else
    ///   was still erased.
    func eraseAllData(alsoFromOtherDevices: Bool) throws {
        predictorPurgeGeneration &+= 1
        if let session = activePredictorSession { Task { await session.purgeLearnedEngine() } }
        var directories = [baseDirectory]
        if let fonts = TerminalFontProvider.importedFontsDirectory { directories.append(fonts) }
        defer {
            // Whatever happened, bring the in-memory state in line with the disk.
            keybarSettings.reload()
            terminalSettings.resetToDefaults()
            appearance.resetToDefault()
            pro.resetToDefault()
            LogServerStore.shared.reload()
            TerminalFontProvider.shared.resetImported()
            // The on-screen log buffer can name hosts (and hold keystrokes if that
            // logging was on).
            DebugLog.shared.clear()
            if let records = try? Self.recordsDirectory() {
                Self.excludeSessionStateFromBackup(FileBlobStore(directory: records))
            }
            DebugLog.shared.configureFromDefaults(reason: "erase-all")
        }
        try eraseAllAppData(directories: directories,
                            deviceSecrets: KeychainSecretStore(synchronizable: false),
                            syncedSecrets: secrets as? BulkErasableSecretStore ?? KeychainSecretStore(),
                            alsoFromOtherDevices: alsoFromOtherDevices,
                            defaults: .standard,
                            defaultsDomain: Bundle.main.bundleIdentifier ?? "com.truepositive.semicolyn")
    }

    /// Keeps session state (resume records, Mosh screen snapshots) out of iCloud and
    /// computer backups (privacy audit P-M1). Run every launch: idempotent, and it
    /// re-applies after Erase All Data removed the directories.
    private static func excludeSessionStateFromBackup(_ blobs: FileBlobStore) {
        for type in backupExcludedRecordTypes {
            do {
                try blobs.excludeFromBackup(type: type.rawValue)
            } catch {
                DebugLog.shared.log(.lifecycle, "storage:backup-exclude failed type=\(type.rawValue) error=\(error)")
            }
        }
    }

    // MARK: - Predictor stores

    /// The on-device predictor learned-state store: `predictor/learned.sealed`,
    /// sealed with the record key (privacy P-H2).
    func predictorLearnedStore() -> LearnedStore { learnedStore }

    /// The live session whose in-memory predictor engine must also be reset by a
    /// panic-purge. Weak so a torn-down session deregisters itself simply by
    /// deallocating; nil when no session is active (purge is then disk-only). Set on
    /// `startPredictor`, cleared on `teardown`.
    weak var activePredictorSession: (any PredictorPurgeable)?

    /// Panic-purge: wipe all user-derived predictor learned state. Resets the LIVE
    /// in-memory engine first (if a session is active) so no stale state can be
    /// flushed back, THEN deletes the on-disk store. Ordering matters: resetting the
    /// engine before the delete closes the stale-write-back window that a disk-only
    /// purge left open (a backgrounding session would otherwise re-flush the old
    /// learned state via `flushPredictor`). The bundled seed is separate and
    /// untouched; a missing file is not an error.
    func purgePredictorLearned() async throws {
        predictorPurgeGeneration &+= 1
        let session = activePredictorSession
        let store = predictorLearnedStore()
        try await purgeLearnedWords(
            resetEngine: { await session?.purgeLearnedEngine() },
            deleteStore: { try store.delete() })
    }

    /// Bumped by every purge. A flush that took its snapshot before a purge compares this
    /// before saving and drops the save, so old words cannot be written back over a clear.
    private(set) var predictorPurgeGeneration = 0

    /// Delete the installed copies of the retired seeds: `predictor/seed_pinned.sketch`
    /// (the learned store beside it is untouched) and the whole `predictor-prose/`
    /// directory. Missing paths are skipped, so after the first launch this is a no-op.
    /// Never throws into launch.
    private func removeLegacySeedInstalls() {
        let legacy = [
            baseDirectory.appendingPathComponent("predictor", isDirectory: true)
                .appendingPathComponent("seed_pinned.sketch"),
            baseDirectory.appendingPathComponent("predictor-prose", isDirectory: true),
        ]
        let fm = FileManager.default
        for url in legacy where fm.fileExists(atPath: url.path) {
            do {
                try fm.removeItem(at: url)
                DebugLog.shared.log(.seed, "seed:legacy removed=\(url.lastPathComponent)")
            } catch {
                DebugLog.shared.log(.seed, "seed:legacy remove-failed=\(url.lastPathComponent) error=\(error)")
            }
        }
    }

    /// The shipped English dictionary (`english_v2.bin`), loaded once and cached. Nil
    /// when the resource is absent or fails to parse; the predictor then works from
    /// learned words, the command tree and screen words.
    func englishDictionary() -> WordDictionary? { cachedEnglish }

    /// The shipped command tree (`commands_v2.bin`), loaded once and cached. Nil when
    /// the resource is absent or fails to parse.
    func commandTree() -> CommandTree? { cachedCommands }

    private lazy var cachedEnglish: WordDictionary? = {
        guard let data = AppStores.mappedResource("english_v2", "bin") else {
            DebugLog.shared.log(.seed, "dict:load english skipped=no-resource")
            return nil
        }
        guard let dict = WordDictionary(deserializing: [UInt8](data)) else {
            DebugLog.shared.log(.seed, "dict:load english skipped=unparseable bytes=\(data.count)")
            return nil
        }
        DebugLog.shared.log(.seed, "dict:load english words=\(dict.wordCount) bytes=\(data.count)")
        return dict
    }()

    /// The shipped English trigram table (`english_trigrams_v1.bin`) adapted for the
    /// ranker, loaded once and cached. Nil when the resource is absent (builds without
    /// the table) or fails to parse; two-word English context then comes only from
    /// learned trigrams.
    func englishTrigrams() -> (any TrigramSuccessorSource)? { cachedTrigrams }

    private lazy var cachedTrigrams: (any TrigramSuccessorSource)? = {
        guard let data = AppStores.mappedResource("english_trigrams_v1", "bin") else {
            DebugLog.shared.log(.seed, "dict:load trigrams skipped=no-resource")
            return nil
        }
        guard let table = EnglishTrigramTable(deserializing: [UInt8](data)) else {
            DebugLog.shared.log(.seed, "dict:load trigrams skipped=unparseable bytes=\(data.count)")
            return nil
        }
        DebugLog.shared.log(.seed, "dict:load trigrams pairs=\(table.pairCount) bytes=\(data.count)")
        return EnglishTrigramSuccessors(table: table, english: self.cachedEnglish)
    }()

    private lazy var cachedCommands: CommandTree? = {
        guard let data = AppStores.mappedResource("commands_v2", "bin") else {
            DebugLog.shared.log(.seed, "dict:load commands skipped=no-resource")
            return nil
        }
        guard let tree = CommandTree(deserializing: [UInt8](data)) else {
            DebugLog.shared.log(.seed, "dict:load commands skipped=unparseable bytes=\(data.count)")
            return nil
        }
        DebugLog.shared.log(.seed, "dict:load commands tools=\(tree.toolCount) bytes=\(data.count)")
        return tree
    }()

    /// A bundled resource memory-mapped, or nil when it is absent or unreadable.
    /// The AI agent programs whose prompt is predicted as prose, from the bundled
    /// `agent_commands.txt` (edit that file to change the list). Loaded once; falls back
    /// to `defaultAgentCommands` when the file is missing or lists nothing.
    func agentCommands() -> Set<String> { cachedAgentCommands }

    private lazy var cachedAgentCommands: Set<String> = {
        guard let url = Bundle.main.url(forResource: "agent_commands", withExtension: "txt"),
              let text = try? String(contentsOf: url, encoding: .utf8) else {
            DebugLog.shared.log(.seed, "agents:load fallback=no-resource")
            return defaultAgentCommands
        }
        let names = parseProgramList(text)
        guard !names.isEmpty else {
            DebugLog.shared.log(.seed, "agents:load fallback=empty")
            return defaultAgentCommands
        }
        DebugLog.shared.log(.seed, "agents:load count=\(names.count)")
        return names
    }()

    private static func mappedResource(_ name: String, _ ext: String) -> Data? {
        guard let url = Bundle.main.url(forResource: name, withExtension: ext) else { return nil }
        return try? Data(contentsOf: url, options: .alwaysMapped)
    }

    /// The runtime `TokenFilter` the predictor is constructed with: the default
    /// exclude patterns plus a `.blocklist` loaded from the bundled profanity word
    /// list, so profanity the user types is never learned or suggested back.
    /// Graceful: if the resource is missing or unreadable, returns the plain
    /// default filter (no blocklist) so the app behaves exactly as it did before
    /// this resource existed. Never crashes, never force-unwraps.
    func predictorTokenFilter() -> TokenFilter {
        guard let url = Bundle.main.url(forResource: "profanity_blocklist", withExtension: "txt"),
              let contents = try? String(contentsOf: url, encoding: .utf8) else {
            DebugLog.shared.log(.seed, "predictor:blocklist skipped=no-resource")
            return TokenFilter()
        }
        let words = Set(
            contents
                .split(whereSeparator: \.isNewline)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
                .filter { !$0.isEmpty }
        )
        DebugLog.shared.log(.seed, "predictor:blocklist loaded words=\(words.count)")
        return TokenFilter(patterns: TokenFilter.defaultPatterns + [.blocklist(words)])
    }
}
