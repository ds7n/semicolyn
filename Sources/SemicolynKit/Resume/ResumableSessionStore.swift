// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import Foundation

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

    /// Whether a secret exists for this session (drives the cold-path decision).
    public func hasSecret(sessionID: UUID) -> Bool {
        guard let result = try? secrets.getSecret(.resumeSecret(sessionID: sessionID)) else {
            return false
        }
        return result != nil
    }

    /// The reconnect secret for `sessionID`, or nil (absent or unreadable). Read by
    /// the cold-reattach executor to rebuild the Mosh transport. The reconnect
    /// logic gets the secret ONLY through this chokepoint, never from Keychain APIs.
    public func secret(sessionID: UUID) -> Data? {
        (try? secrets.getSecret(.resumeSecret(sessionID: sessionID))) ?? nil
    }

    /// Prune orphans: a record whose transport needs a secret but has none, whose
    /// hostID no longer resolves, or that is retired (`ResumableSession.isRetired`). Returns the pruned sessionIDs. Also deletes any
    /// secret slot and Mosh state belonging to a pruned record (via `remove`), then
    /// sweeps Mosh state left with no session record at all (written by builds before
    /// `remove` cleared it, privacy audit P-M2).
    ///
    /// The sweep runs even when the pruning pass fails (a record that won't open, a
    /// delete that throws): it then keeps every snapshot whose session record still
    /// exists, opened or not, and the pruning error is rethrown afterwards.
    @discardableResult
    public func reconcile() throws -> [UUID] {
        var pruned: [UUID] = []
        var pruneError: Error?
        do {
            for record in try all() {
                let deadHost = !hostExists(record.hostID)
                let needsSecret = record.transport == .mosh
                let missingSecret = needsSecret && !hasSecret(sessionID: record.sessionID)
                guard deadHost || missingSecret || record.isRetired else { continue }
                try remove(sessionID: record.sessionID)
                pruned.append(record.sessionID)
            }
        } catch {
            pruneError = error
        }
        let sessions = Set(try records.ids(.resumableSession))
        for orphan in try records.ids(.moshState) where !sessions.contains(orphan) {
            try records.delete(.moshState, id: orphan)
        }
        if let pruneError { throw pruneError }
        return pruned
    }
}
