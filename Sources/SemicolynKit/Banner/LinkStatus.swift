// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// "4s", "1m 20s", "2m", "1h 5m": the age shown in the "last seen" counter. Negative
/// input counts as zero.
public func lastSeenAgo(_ seconds: TimeInterval) -> String {
    let total = Int(max(0, seconds).rounded(.down))
    if total < 60 { return "\(total)s" }
    if total < 3600 {
        let m = total / 60, s = total % 60
        return s == 0 ? "\(m)m" : "\(m)m \(s)s"
    }
    let h = total / 3600, m = (total % 3600) / 60
    return m == 0 ? "\(h)h" : "\(h)h \(m)m"
}

/// Where the link to the server stands, as far as the app can tell.
public enum LinkState: Equatable, Sendable {
    /// Nothing wrong: no banner.
    case healthy
    /// The device has no network path; the session may come back on its own
    /// (Mosh roams, an SSH connection survives a short gap).
    case reconnecting
    /// No network path for long enough that the user should decide what to do.
    case lost
}

/// Tracks `LinkState` from the signals the app has: whether the device has a usable
/// network path, and when the server was last heard from. Pure and clocked by the
/// caller (monotonic seconds), so every transition is testable.
///
/// This is the locked "connection status" banner: it shows only when something is wrong,
/// counts "last seen" up live, can be swiped away (and returns if the state changes),
/// and disappears when the link is healthy again.
public struct LinkStatusTracker: Equatable, Sendable {
    /// How long without a network path before `reconnecting` becomes `lost`.
    public static let defaultLostAfter: TimeInterval = 30

    public private(set) var state: LinkState = .healthy
    /// The last moment the link was known to be working.
    public private(set) var lastHealthyAt: TimeInterval
    public private(set) var dismissed = false
    private var unsatisfiedSince: TimeInterval?
    private let lostAfter: TimeInterval

    public init(now: TimeInterval, lostAfter: TimeInterval = LinkStatusTracker.defaultLostAfter) {
        self.lastHealthyAt = now
        self.lostAfter = lostAfter
    }

    /// The device's network path changed (`satisfied` = it can reach the network).
    public mutating func pathChanged(satisfied: Bool, now: TimeInterval) {
        if satisfied {
            unsatisfiedSince = nil
            lastHealthyAt = now
            transition(to: .healthy)
            return
        }
        guard unsatisfiedSince == nil else { return }
        // The path was up until this instant, so that is the last time the link was good.
        lastHealthyAt = now
        unsatisfiedSince = now
        transition(to: .reconnecting)
    }

    /// The server sent something (terminal output, a Mosh frame). Proof the link works,
    /// unless the device says it has no path (late bytes already in flight prove nothing).
    public mutating func heardFromServer(now: TimeInterval) {
        guard unsatisfiedSince == nil else { return }
        lastHealthyAt = now
    }

    /// Time passed: a long enough gap without a network path becomes `lost`.
    public mutating func tick(now: TimeInterval) {
        guard state == .reconnecting, let since = unsatisfiedSince, now - since >= lostAfter else { return }
        transition(to: .lost)
    }

    /// The user swiped the banner away. It stays away until the state changes.
    public mutating func dismiss() { dismissed = true }

    /// The soonest time `tick` will change the state, for scheduling; nil when none pending.
    public var nextDeadline: TimeInterval? {
        guard state == .reconnecting, let since = unsatisfiedSince else { return nil }
        return since + lostAfter
    }

    private mutating func transition(to new: LinkState) {
        guard new != state else { return }
        state = new
        dismissed = false
    }

    /// The banner for the current state, or nil when healthy or swiped away.
    public func banner(transport: Transport) -> SessionBanner? {
        guard !dismissed else { return nil }
        let isMosh = transport == .mosh
        switch state {
        case .healthy:
            return nil
        case .reconnecting:
            return SessionBanner(
                id: BannerSlot.connectionStatus, priority: BannerSlot.connectionStatusPriority,
                severity: .warning,
                text: isMosh ? "Reconnecting" : "Waiting for the network",
                lastSeenAt: lastHealthyAt,
                actions: [BannerAction(id: BannerActionID.disconnect, label: "Disconnect")])
        case .lost:
            return SessionBanner(
                id: BannerSlot.connectionStatus, priority: BannerSlot.connectionStatusPriority,
                severity: .error,
                text: isMosh ? "Can't reach the server" : "Connection lost",
                lastSeenAt: lastHealthyAt,
                actions: [BannerAction(id: BannerActionID.retry, label: "Retry", isPrimary: true),
                          BannerAction(id: BannerActionID.disconnect, label: "Disconnect")])
        }
    }
}

/// The action ids the app maps to handlers.
public enum BannerActionID {
    public static let retry = "retry"
    public static let reconnect = "reconnect"
    public static let disconnect = "disconnect"
    public static let close = "close"
}
