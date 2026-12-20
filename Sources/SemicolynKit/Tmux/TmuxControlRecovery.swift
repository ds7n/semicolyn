// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// How long the control channel waits before it counts as lost.
public enum TmuxControlDeadlines {
    /// From `start` to ready (probe answered, app session known and answered). Ready
    /// normally takes about 0.5 s; the slowest legitimate path, the app session not
    /// created yet and its id asked for again every 0.3 s, fits many times over. A hung
    /// rc file, an exec the server never runs, or a session that never appears ends here
    /// instead of leaving the channel "running" for good.
    public static let readySeconds: TimeInterval = 10
    /// The longest a command may wait for its reply while ready. A reply normally
    /// comes in one round trip (5 to 14 ms on device); 6 s leaves room for TCP's
    /// retransmission backoff (a segment lost twice is resent about 3 s in) and a slow
    /// cellular round trip, and is 20 times sooner than SSH keepalive notices a dead
    /// path (120 s), during which gestures would vanish and could replay late.
    public static let replySeconds: TimeInterval = 6
}

/// What the reply deadline should do now.
public enum TmuxControlReplyCheck: Equatable, Sendable {
    /// Nothing waits for a reply.
    case idle
    /// The oldest waiting command is not overdue yet: check again after this long.
    case wait(seconds: TimeInterval)
    /// The oldest waiting command is overdue: the channel is lost.
    case overdue
}

/// Checks the reply deadline. `oldestSentAt` is when the oldest command still waiting
/// for its reply was sent (nil when none waits); same clock as `now`.
public func tmuxControlReplyCheck(oldestSentAt: TimeInterval?, now: TimeInterval) -> TmuxControlReplyCheck {
    guard let sent = oldestSentAt else { return .idle }
    let waited = now - sent
    if waited >= TmuxControlDeadlines.replySeconds { return .overdue }
    return .wait(seconds: TmuxControlDeadlines.replySeconds - waited)
}

/// Why the control channel stopped without being asked to (`stop`).
public enum TmuxControlLoss: Equatable, Sendable {
    /// Its exec ended: tmux exited (`%exit`, the server went away), the SSH channel or
    /// connection failed, or the server refused the exec. `stderrTail` is the end of
    /// what `tmux -C attach` wrote to stderr; `preReadyOutput` is the start of what it
    /// wrote to stdout before the channel was ready (at most
    /// `tmuxControlPreReadyCaptureBytes`), nil once it was ready. Both are server text:
    /// log them only through `logServerText`.
    case closed(exitStatus: UInt32?, stderrTail: String?, preReadyOutput: String? = nil)
    /// The exec channel, or the fresh SSH connection under it, could not be opened.
    case openFailed
    /// A fresh control connection's sign-in was refused, or the user cancelled it.
    case signInFailed(cancelled: Bool)
    /// Not ready within `TmuxControlDeadlines.readySeconds` of `start`.
    case readyTimeout
    /// A command waited `TmuxControlDeadlines.replySeconds` for its reply while ready.
    case replyTimeout
    /// A cold resume that did not know the app session's name found no single attached
    /// one (none, or several: another device is attached too), so there is no session
    /// it may safely drive.
    case appSessionUnknown
}

/// Why tmux gestures are off for the rest of the session (until `reset`).
public enum TmuxControlUnavailableReason: Equatable, Sendable {
    /// `TmuxControlRestartPolicy.maxAttempts` reconnects in a row never got ready.
    case retriesExhausted
    /// Signing in again would repeat a refused credential (lockout risk) or a prompt
    /// the user just cancelled.
    case signInFailed
    /// The app session cannot be identified (`TmuxControlLoss.appSessionUnknown`).
    case appSessionUnknown
    /// tmux rejected the control attach as a usage error: it is older than
    /// `minimumTmuxVersion`, whose `attach -f` the channel needs. A fact about the
    /// server, so `reset` keeps it.
    case tmuxTooOld
}

/// The most stdout bytes the control channel keeps from before it is ready, for
/// `tmuxControlAttachUnsupported`. tmux's usage line is under 100 bytes and comes
/// first, so 1 KiB holds it while a chatty server cannot grow memory.
public let tmuxControlPreReadyCaptureBytes = 1024

/// Whether what `tmux -C attach -f no-output,ignore-size` wrote says this tmux does not
/// know the attach command's `-f`: tmux before 3.2 fails to parse it, prints a line
/// starting `usage: attach-session` and exits. tmux 3.2 and later write it to stderr;
/// 3.0 and 3.1 write a control client's errors to stdout, so `preReadyOutput` (stdout
/// from before ready) is checked too. Only a line that starts with the usage text
/// counts (control-mode notifications start with `%`). Other attach failures (no
/// server yet, no such session) can clear up, so they do not count.
public func tmuxControlAttachUnsupported(stderrTail: String?, preReadyOutput: String? = nil) -> Bool {
    [stderrTail, preReadyOutput].contains { text in
        guard let text else { return false }
        return text.split(whereSeparator: \.isNewline).contains { $0.hasPrefix("usage: attach-session") }
    }
}

/// When the control channel reconnects after a loss, and when it stops trying.
///
/// Reconnects back off 1, 2, then 3 s, at most `maxAttempts` in a row until one reaches
/// ready (`noteReady` starts over). Every attempt counts, whether a loss scheduled it or
/// a gesture forced it (`beginAttempt`), so neither can loop. Some losses cannot be
/// fixed by trying again (`TmuxControlUnavailableReason`): they, or running out of
/// attempts, make gestures unavailable once, until `reset` (a new network path, the
/// app coming back to the foreground). After running out of attempts a gesture may
/// still force one now and then (`beginGestureAttempt`), so a server that comes back
/// without the device noticing a network change is found again.
public struct TmuxControlRestartPolicy: Equatable, Sendable {
    /// The most reconnects in a row that may fail to reach ready.
    public static let maxAttempts = 5
    /// After `retriesExhausted`, the least time between two attempts gestures force.
    public static let gestureRetrySeconds: TimeInterval = 30

    /// Reconnects started since the channel was last ready.
    public private(set) var attempts = 0
    /// Set once gestures are off; nil while the channel may still recover.
    public private(set) var unavailable: TmuxControlUnavailableReason?
    /// When a gesture last forced an attempt after `retriesExhausted` (the caller's
    /// monotonic clock); nil when none has since the last give-up.
    public private(set) var lastGestureAttemptAt: TimeInterval?

    public init() {}

    /// What to do about a loss.
    public enum Decision: Equatable, Sendable {
        /// Reconnect after this many seconds.
        case retry(afterSeconds: Int)
        /// Stop: gestures are now unavailable for `reason` (decided once; tell the user).
        case giveUp(TmuxControlUnavailableReason)
        /// Gestures were already unavailable: nothing to do, nothing to say.
        case ignore
    }

    /// The channel reached ready: the streak, and any give-up, are over.
    public mutating func noteReady() {
        attempts = 0
        unavailable = nil
        lastGestureAttemptAt = nil
    }

    /// Starts over (new network path, foreground). A server too old for the channel
    /// stays unavailable: no reconnect can change that.
    public mutating func reset() {
        attempts = 0
        lastGestureAttemptAt = nil
        if unavailable != .tmuxTooOld { unavailable = nil }
    }

    /// The app came back to the foreground (`.active`) with the session still up, so
    /// nothing else starts the policy over (an SSH session: no Mosh re-home, no path
    /// change restart). Starts over only once gestures were given up on, so an
    /// `.inactive`/`.active` blip never adds attempts to a streak still in progress,
    /// and never for `tmuxTooOld`. Starts no reconnect itself: the next gesture forces
    /// one. Returns whether it started over.
    public mutating func noteForeground() -> Bool {
        guard let reason = unavailable, reason != .tmuxTooOld else { return false }
        reset()
        return true
    }

    /// Whether a reconnect may start now; counts it when it may.
    public mutating func beginAttempt() -> Bool {
        guard unavailable == nil, attempts < Self.maxAttempts else { return false }
        attempts += 1
        return true
    }

    /// Whether a gesture, arriving with no channel running and no reconnect scheduled,
    /// may start a reconnect now; records it when it may. While the channel may still
    /// recover this is `beginAttempt`. After the reconnects ran out (`retriesExhausted`)
    /// a gesture may force one attempt at most once per `gestureRetrySeconds` (the first
    /// one at once): the server may be back without a network change to say so. Gestures
    /// stay unavailable until that attempt reaches ready (`noteReady`), and its failure
    /// says nothing new (`noteLoss`). Never after any other give-up: a refused or
    /// cancelled sign-in, an app session that can't be told apart or a tmux too old would
    /// only fail the same way (or raise the same prompt) again.
    /// - Parameter now: the caller's monotonic clock, in seconds.
    public mutating func beginGestureAttempt(now: TimeInterval) -> Bool {
        switch unavailable {
        case nil:
            return beginAttempt()
        case .retriesExhausted?:
            if let last = lastGestureAttemptAt, now - last < Self.gestureRetrySeconds { return false }
            lastGestureAttemptAt = now
            return true
        case .signInFailed?, .appSessionUnknown?, .tmuxTooOld?:
            return false
        }
    }

    /// The channel was lost: reconnect after the backoff, or give up. Once gestures are
    /// unavailable a loss changes nothing the user sees (`.ignore`); one that no retry
    /// can fix, from an attempt a gesture forced after `retriesExhausted`, becomes the
    /// reason instead, which ends those attempts (a refused sign-in is never repeated).
    public mutating func noteLoss(_ loss: TmuxControlLoss) -> Decision {
        if let current = unavailable {
            if current == .retriesExhausted, let reason = Self.unrecoverable(loss) { unavailable = reason }
            return .ignore
        }
        if let reason = Self.unrecoverable(loss) {
            unavailable = reason
            return .giveUp(reason)
        }
        guard attempts < Self.maxAttempts else {
            unavailable = .retriesExhausted
            return .giveUp(.retriesExhausted)
        }
        return .retry(afterSeconds: min(attempts + 1, 3))
    }

    /// The give-up reason for a loss that trying again cannot fix, else nil.
    private static func unrecoverable(_ loss: TmuxControlLoss) -> TmuxControlUnavailableReason? {
        switch loss {
        case .signInFailed: return .signInFailed
        case .appSessionUnknown: return .appSessionUnknown
        case .closed(_, let tail, let output)
            where tmuxControlAttachUnsupported(stderrTail: tail, preReadyOutput: output):
            return .tmuxTooOld
        case .closed, .openFailed, .readyTimeout, .replyTimeout: return nil
        }
    }
}

/// The one notice shown when the control channel gives up (`TmuxControlRestartPolicy`):
/// gestures will not work until the network changes or the app comes back to the
/// foreground. Plain words, never server text.
public func tmuxGesturesUnavailableNotice(_ reason: TmuxControlUnavailableReason) -> String {
    switch reason {
    case .retriesExhausted:
        return "Can't reach tmux, so gestures are off for now."
    case .signInFailed:
        return "Couldn't sign in for tmux gestures, so they're off for now."
    case .appSessionUnknown:
        return "Couldn't tell which tmux session is this app's, so gestures are off."
    case .tmuxTooOld:
        return "Gestures need tmux \(minimumTmuxVersion.major).\(minimumTmuxVersion.minor) or newer on this host."
    }
}

/// The device's network path, as far as the control channel cares.
public struct NetworkPathSnapshot: Equatable, Sendable {
    /// The device can reach a network.
    public let satisfied: Bool
    /// The interface traffic leaves on (the path's first interface, e.g. `en0`), nil
    /// when there is none.
    public let primaryInterface: String?

    public init(satisfied: Bool, primaryInterface: String?) {
        self.satisfied = satisfied
        self.primaryInterface = primaryInterface
    }
}

/// Whether a path change from `old` to `new` kills the control channel's TCP
/// connection under Mosh (Mosh itself roams; the SSH connection under the channel does
/// not): the network came back, or traffic moved to another interface (Wi-Fi to
/// cellular and back). False for the first report (`old` nil), while there is no
/// network, and for changes on the same interface, so a path update that changes
/// nothing that matters (cost, constraints) never forces a new sign-in.
public func tmuxControlShouldRestart(afterPathChangeFrom old: NetworkPathSnapshot?,
                                     to new: NetworkPathSnapshot) -> Bool {
    guard let old, new.satisfied else { return false }
    return !old.satisfied || old.primaryInterface != new.primaryInterface
}
