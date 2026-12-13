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

/// The clock the banner code runs on: wall-clock seconds, which keep counting while the
/// device sleeps (a monotonic uptime clock stops, which would freeze "last seen").
public func bannerClockNow() -> TimeInterval { Date().timeIntervalSinceReferenceDate }

/// Tracks `LinkState` from the signals the app has: whether the device has a usable
/// network path, and when the server was last heard from. Pure and clocked by the
/// caller (seconds on `bannerClockNow`), so every transition is testable.
///
/// This is the locked "connection status" banner: it shows only when something is wrong,
/// counts "last seen" up live, can be swiped away (and returns if the state changes),
/// and disappears when the link is healthy again. A path that drops for under
/// `defaultGraceSeconds` (a handover between networks) never shows it.
public struct LinkStatusTracker: Equatable, Sendable {
    /// How long without a network path before `reconnecting` becomes `lost`.
    public static let defaultLostAfter: TimeInterval = 30
    /// How long a path drop must last before the banner appears at all.
    public static let defaultGraceSeconds: TimeInterval = 1.5

    public private(set) var state: LinkState = .healthy
    /// The later of the last time the server was heard from and the last time the device
    /// reported a working path. Never moved back by a path loss.
    public private(set) var lastHealthyAt: TimeInterval
    public private(set) var dismissed = false
    private var unsatisfiedSince: TimeInterval?
    private let lostAfter: TimeInterval
    private let grace: TimeInterval

    public init(now: TimeInterval, lostAfter: TimeInterval = LinkStatusTracker.defaultLostAfter,
                grace: TimeInterval = LinkStatusTracker.defaultGraceSeconds) {
        self.lastHealthyAt = now
        self.lostAfter = lostAfter
        self.grace = grace
    }

    /// Whether the device currently reports a working network path.
    public var isPathSatisfied: Bool { unsatisfiedSince == nil }

    /// The device's network path changed (`satisfied` = it can reach the network).
    public mutating func pathChanged(satisfied: Bool, now: TimeInterval) {
        if satisfied {
            unsatisfiedSince = nil
            lastHealthyAt = max(lastHealthyAt, now)
            transition(to: .healthy)
            return
        }
        guard unsatisfiedSince == nil else { return }
        unsatisfiedSince = now
        tick(now: now)
    }

    /// The server sent something (terminal output, a Mosh frame). Proof the link works,
    /// unless the device says it has no path (late bytes already in flight prove nothing).
    public mutating func heardFromServer(now: TimeInterval) {
        guard unsatisfiedSince == nil else { return }
        lastHealthyAt = max(lastHealthyAt, now)
    }

    /// Time passed: a path drop that outlasts the grace becomes `reconnecting`, and a long
    /// one `lost`.
    public mutating func tick(now: TimeInterval) {
        guard let since = unsatisfiedSince else { return }
        let outage = now - since
        if outage >= lostAfter {
            transition(to: .lost)
        } else if outage >= grace {
            transition(to: .reconnecting)
        }
    }

    /// The user swiped the banner away. It stays away until the state changes.
    public mutating func dismiss() { dismissed = true }

    /// The soonest time `tick` will change the state, for scheduling; nil when none pending.
    public var nextDeadline: TimeInterval? {
        guard let since = unsatisfiedSince else { return nil }
        switch state {
        case .healthy: return since + grace
        case .reconnecting: return since + lostAfter
        case .lost: return nil
        }
    }

    private mutating func transition(to new: LinkState) {
        guard new != state else { return }
        state = new
        dismissed = false
    }

    /// The banner for the current state, or nil when healthy or swiped away.
    ///
    /// Only Disconnect is offered: Mosh recovers by itself when the network returns, and
    /// an SSH session that is still open survives a gap, so a Retry (which replaces the
    /// session) would only destroy something that may come back. If SSH really ends, the
    /// session-ended banner offers Reconnect.
    public func banner(transport: Transport) -> SessionBanner? {
        guard !dismissed else { return nil }
        let isMosh = transport == .mosh
        let actions = [BannerAction(id: BannerActionID.disconnect, label: "Disconnect")]
        switch state {
        case .healthy:
            return nil
        case .reconnecting:
            return SessionBanner(
                id: BannerSlot.connectionStatus, priority: BannerSlot.connectionStatusPriority,
                severity: .warning,
                text: isMosh ? "Reconnecting" : "No network. Waiting to reconnect",
                lastSeenAt: lastHealthyAt, actions: actions)
        case .lost:
            return SessionBanner(
                id: BannerSlot.connectionStatus, priority: BannerSlot.connectionStatusPriority,
                severity: .error,
                text: isMosh ? "Can't reach the server" : "No network. Waiting to reconnect",
                lastSeenAt: lastHealthyAt, actions: actions)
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
