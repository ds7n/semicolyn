// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// What `ResumableSessionStore.reconcileReport()` did.
public struct ResumeReconcileReport: Equatable, Sendable {
    /// Records removed (with their secret and saved Mosh state): orphaned (no secret
    /// for a Mosh record, a deleted host, a retired transport) or `corrupt`.
    public let pruned: [UUID]
    /// Of `pruned`, the records that could not be opened or decoded.
    public let corrupt: [UUID]
    /// Records that exist but could not be read this time: kept, with their secret and
    /// saved Mosh state, for a later launch.
    public let unreadable: [UUID]

    public init(pruned: [UUID], corrupt: [UUID], unreadable: [UUID]) {
        self.pruned = pruned
        self.corrupt = corrupt
        self.unreadable = unreadable
    }
}

/// Ties the two persistence tiers together: non-secret `ResumableSession` metadata
/// in `EncryptedRecordStore` (RecordType.resumableSession) + the reconnect secret in
/// the Keychain-backed `SecretStore` (SecretRef.resumeSecret). The reconnect logic
/// talks only to this; it never touches Keychain/blob APIs directly.
public struct ResumableSessionStore {
    private let records: EncryptedRecordStore
    private let secrets: SecretStore
    private let hostExists: @Sendable (UUID) -> Bool

    public init(records: EncryptedRecordStore, secrets: SecretStore,
                hostExists: @escaping @Sendable (UUID) -> Bool) {
        self.records = records
        self.secrets = secrets
        self.hostExists = hostExists
    }

    /// Write metadata FIRST, then the secret, so a crash never leaves a secret with
    /// no owning record (at worst a record with no secret, which `reconcile` prunes).
    public func upsert(_ record: ResumableSession, secret: Data?) throws {
        try records.put(record, type: .resumableSession, id: record.sessionID)
        if let secret {
            try secrets.setSecret(secret, for: .resumeSecret(sessionID: record.sessionID))
        }
    }

    /// Remove a record, its secret slot and its saved Mosh state (the encrypted screen
    /// snapshot `MoshStateBlobStore` keeps under the same id, privacy audit P-M2), so no
    /// snapshot outlives the session it belongs to. Idempotent.
    public func remove(sessionID: UUID) throws {
        try records.delete(.resumableSession, id: sessionID)
        try secrets.deleteSecret(.resumeSecret(sessionID: sessionID))
        try records.delete(.moshState, id: sessionID)
    }

    /// All records, most-recent first (by `lastConnectedAt`).
    public func all() throws -> [ResumableSession] {
        let rows = try records.list(.resumableSession, as: ResumableSession.self)
        return rows.map(\.value).sorted { $0.lastConnectedAt > $1.lastConnectedAt }
    }

    /// Every record that can be read now, most-recent first, plus the ids of those that
    /// could not be (corrupt or unreadable). Unlike `all()`, one bad record does not
    /// hide the rest. Throws only when the records can't be listed at all.
    public func allReadable() throws -> (records: [ResumableSession], skipped: [UUID]) {
        var found: [ResumableSession] = []
        var skipped: [UUID] = []
        for id in try records.ids(.resumableSession) {
            switch record(sessionID: id) {
            case .found(let record): found.append(record)
            case .corrupt, .unreadable: skipped.append(id)
            case .absent: continue
            }
        }
        return (found.sorted { $0.lastConnectedAt > $1.lastConnectedAt }, skipped)
    }

    /// The record saved for `sessionID` (and only that one, never another session's),
    /// classified as found, absent, corrupt or unreadable.
    public func record(sessionID: UUID) -> SavedRead<ResumableSession> {
        records.read(.resumableSession, id: sessionID, as: ResumableSession.self)
    }

    /// Whether a secret exists for this session (drives the cold-path decision). False
    /// when it is absent AND when it can't be read; use `secretRead` to tell them apart.
    public func hasSecret(sessionID: UUID) -> Bool {
        secretRead(sessionID: sessionID).value != nil
    }

    /// The reconnect secret for `sessionID`, or nil (absent or unreadable). Read by
    /// the cold-reattach executor to rebuild the Mosh transport. The reconnect
    /// logic gets the secret ONLY through this chokepoint (or `secretRead`), never from
    /// Keychain APIs.
    public func secret(sessionID: UUID) -> Data? {
        secretRead(sessionID: sessionID).value
    }

    /// The reconnect secret for `sessionID`: found, absent, or unreadable (a Keychain
    /// error, which must not be mistaken for a missing secret). Never `corrupt`.
    public func secretRead(sessionID: UUID) -> SavedRead<Data> {
        do {
            guard let secret = try secrets.getSecret(.resumeSecret(sessionID: sessionID)) else { return .absent }
            return .found(secret)
        } catch {
            return .unreadable(reason: String(describing: error))
        }
    }

    /// Prune orphans: a record whose transport needs a secret but has none, whose
    /// hostID no longer resolves, or that is retired (`ResumableSession.isRetired`). Returns the pruned sessionIDs. Also deletes any
    /// secret slot and Mosh state belonging to a pruned record (via `remove`), then
    /// sweeps Mosh state left with no session record at all (written by builds before
    /// `remove` cleared it, privacy audit P-M2). See `reconcileReport`.
    @discardableResult
    public func reconcile() throws -> [UUID] {
        try reconcileReport().pruned
    }

    /// `reconcile`, reporting what it did.
    ///
    /// Each record is read on its own, so one bad record never blocks the rest:
    /// - a record that can't be opened or decoded (`corrupt`) is removed, with its
    ///   secret and saved Mosh state, so it can't disable resume on every launch;
    /// - a record that exists but can't be read this time (`unreadable`) is kept, and
    ///   so is its saved Mosh state;
    /// - a Mosh record counts as missing its secret only when the secret is `absent`:
    ///   a Keychain read error is not a missing secret, so the record stays.
    ///
    /// The sweep runs even when the pruning pass fails (a delete that throws): it then
    /// keeps every snapshot whose session record still exists, readable or not, and the
    /// pruning error is rethrown afterwards.
    public func reconcileReport() throws -> ResumeReconcileReport {
        var pruned: [UUID] = []
        var corrupt: [UUID] = []
        var unreadable: [UUID] = []
        var pruneError: Error?
        do {
            for id in try records.ids(.resumableSession) {
                switch record(sessionID: id) {
                case .found(let record):
                    let deadHost = !hostExists(record.hostID)
                    let missingSecret = record.transport == .mosh
                        && secretRead(sessionID: record.sessionID) == .absent
                    guard deadHost || missingSecret || record.isRetired else { continue }
                    try remove(sessionID: id)
                    pruned.append(id)
                case .corrupt:
                    try remove(sessionID: id)
                    pruned.append(id)
                    corrupt.append(id)
                case .unreadable:
                    unreadable.append(id)
                case .absent:
                    continue   // deleted between the listing and the read
                }
            }
        } catch {
            pruneError = error
        }
        let sessions = Set(try records.ids(.resumableSession))
        for orphan in try records.ids(.moshState) where !sessions.contains(orphan) {
            try records.delete(.moshState, id: orphan)
        }
        if let pruneError { throw pruneError }
        return ResumeReconcileReport(pruned: pruned, corrupt: corrupt, unreadable: unreadable)
    }
}
