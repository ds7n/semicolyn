// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// The tmux window the app last showed, per host and tmux session, so the next launch
/// returns to it (`plainTmuxLaunchCommand(restoreWindow:)`): the app's grouped session
/// is destroyed when the connection drops, and with it the app's current window.
///
/// The App stores `entries` in UserDefaults under `defaultsKey`; Erase All Data clears
/// it with the rest of the app's settings. Only valid window ids (`isValidTmuxWindowID`)
/// are ever kept, since the launch types them.
public struct TmuxWindowMemory: Equatable, Sendable {
    /// The UserDefaults key the App stores `entries` under.
    public static let defaultsKey = "tmuxLastWindow"

    /// Window id by `"<host UUID>/<session name>"`.
    public private(set) var entries: [String: String]

    /// Reads a stored value: anything but a `[String: String]` reads as empty, and an
    /// entry whose value is not a valid window id is dropped.
    public init(stored: Any?) {
        let dictionary = stored as? [String: String] ?? [:]
        entries = dictionary.filter { isValidTmuxWindowID($0.value) }
    }

    /// The window last shown for `sessionName` on `hostID`, or nil.
    public func window(hostID: UUID, sessionName: String) -> String? {
        entries[Self.key(hostID: hostID, sessionName: sessionName)]
    }

    /// Remembers `windowID` for `sessionName` on `hostID`. Returns whether anything
    /// changed (an invalid id or the id already stored changes nothing), so the caller
    /// writes UserDefaults only when needed: titles arrive on every command change.
    @discardableResult
    public mutating func remember(_ windowID: String, hostID: UUID, sessionName: String) -> Bool {
        guard isValidTmuxWindowID(windowID) else { return false }
        let key = Self.key(hostID: hostID, sessionName: sessionName)
        guard entries[key] != windowID else { return false }
        entries[key] = windowID
        return true
    }

    /// Drops every window remembered for `hostID` (the host was deleted). Returns
    /// whether anything was dropped.
    @discardableResult
    public mutating func forget(hostID: UUID) -> Bool {
        let prefix = hostID.uuidString + "/"
        let kept = entries.filter { !$0.key.hasPrefix(prefix) }
        guard kept.count != entries.count else { return false }
        entries = kept
        return true
    }

    private static func key(hostID: UUID, sessionName: String) -> String {
        hostID.uuidString + "/" + sessionName
    }
}
