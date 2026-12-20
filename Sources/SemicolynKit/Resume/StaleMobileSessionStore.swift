// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// Why `StaleMobileSessionStore` (or `StaleMobileSessions.add`) refused a call.
public enum StaleMobileSessionStoreError: Error, Equatable, Sendable {
    /// Not an app session name (`isValidTmuxMobileSessionName`): never kept, so it can
    /// never reach `staleMobileSessionCleanupCommand`.
    case invalidName
    /// The host's saved list exists but could not be read this time (a locked device, an
    /// I/O error). Nothing was written or removed, so the list stays for later. `reason`
    /// is for the log only.
    case unreadable(reason: String)
}

/// The app sessions (`<base>-mobile-<nonce>`) left behind on one host, oldest first.
/// Holds only app session names, each once, at most `maxNames`. Decoding applies the
/// same rules, so a saved list never yields a name that could reach a command unchecked.
public struct StaleMobileSessions: Codable, Equatable, Sendable {
    /// The most names kept for one host; past it the oldest is dropped.
    public static let maxNames = 8

    /// Oldest first.
    public private(set) var names: [String] = []

    /// The app session names among `names`, in order, kept as `add` keeps them; any
    /// other name is left out.
    public init(names: [String] = []) {
        for name in names where isValidTmuxMobileSessionName(name) { insert(name) }
    }

    /// Adds `name` as the newest (a name already listed moves there, so it is kept once)
    /// and drops the oldest past `maxNames`.
    ///
    /// - Throws: `StaleMobileSessionStoreError.invalidName` when `name` is not an app
    ///   session name (nothing changes).
    public mutating func add(_ name: String) throws {
        guard isValidTmuxMobileSessionName(name) else { throw StaleMobileSessionStoreError.invalidName }
        insert(name)
    }

    /// `add` for a name already checked.
    private mutating func insert(_ name: String) {
        names.removeAll { $0 == name }
        names.append(name)
        if names.count > Self.maxNames { names.removeFirst(names.count - Self.maxNames) }
    }

    private enum CodingKeys: String, CodingKey {
        case names
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(names: try c.decode([String].self, forKey: .names))
    }
}

/// App sessions left behind by connections that can no longer be resumed, kept per
/// host until the next connection to that host retires them, with their mosh-server
/// (`staleMobileSessionCleanupCommand`). Sealed in the record store under the host's
/// id (`RecordType.staleMobileSessions`), so a note outlives the screen that made it
/// (the user leaving, the app closing). Session names only, never a secret.
public struct StaleMobileSessionStore {
    private let records: EncryptedRecordStore

    public init(records: EncryptedRecordStore) {
        self.records = records
    }

    /// Notes `name` as left behind on `hostID`: it becomes the newest in that host's list,
    /// which keeps at most `StaleMobileSessions.maxNames` (the oldest dropped). A saved
    /// list that can never be opened (corrupt) is replaced.
    ///
    /// - Returns: the host's list as saved.
    /// - Throws: `StaleMobileSessionStoreError.invalidName` for a name that is not an app
    ///   session, `.unreadable` when the saved list can't be read now (nothing is written,
    ///   so it is not overwritten), or the store's write error.
    @discardableResult
    public func add(_ name: String, hostID: UUID) throws -> StaleMobileSessions {
        guard isValidTmuxMobileSessionName(name) else { throw StaleMobileSessionStoreError.invalidName }
        var list: StaleMobileSessions
        switch records.read(.staleMobileSessions, id: hostID, as: StaleMobileSessions.self) {
        case .found(let saved): list = saved
        case .absent, .corrupt: list = StaleMobileSessions()
        case .unreadable(let reason): throw StaleMobileSessionStoreError.unreadable(reason: reason)
        }
        try list.add(name)
        try records.put(list, type: .staleMobileSessions, id: hostID)
        return list
    }

    /// Takes every name noted for `hostID`, oldest first, and removes them: the caller
    /// retires them now. Empty when none are noted, or when the saved list can never be
    /// opened (corrupt), which is removed.
    ///
    /// - Throws: `StaleMobileSessionStoreError.unreadable` when the saved list can't be
    ///   read now, or the store's delete error. The list stays either way, for a later
    ///   connection.
    public func take(hostID: UUID) throws -> [String] {
        switch records.read(.staleMobileSessions, id: hostID, as: StaleMobileSessions.self) {
        case .absent:
            return []
        case .corrupt:
            try records.delete(.staleMobileSessions, id: hostID)
            return []
        case .unreadable(let reason):
            throw StaleMobileSessionStoreError.unreadable(reason: reason)
        case .found(let list):
            try records.delete(.staleMobileSessions, id: hostID)
            return list.names
        }
    }

    /// Forgets every name noted for `hostID` (the host was deleted). Idempotent.
    public func clear(hostID: UUID) throws {
        try records.delete(.staleMobileSessions, id: hostID)
    }
}
