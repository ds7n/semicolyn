// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// How a session ended, as far as the app can tell.
public enum SessionEndKind: Equatable, Sendable {
    /// The shell or Mosh exited on its own (`exit`, a tmux detach): not an error.
    case cleanExit
    /// The shell exited with a non-zero status. Still the user's own doing, not a fault.
    case exitedWithStatus(Int)
    /// The remote process was killed by a signal.
    case killedBySignal(String)
    /// The connection went away without the shell saying goodbye (keepalive timeout,
    /// network drop, a transport error).
    case connectionLost(detail: String?)
    /// Mosh stopped after it had been running; `reason` is mosh's own captured message.
    case moshCrashed(reason: String)
}

/// Classifies how an SSH shell ended from the channel's close details.
public func classifySSHExit(exitStatus: UInt32?, signal: String?, error: String?) -> SessionEndKind {
    if let error, !error.isEmpty { return .connectionLost(detail: error) }
    if let signal, !signal.isEmpty { return .killedBySignal(signal) }
    guard let exitStatus else { return .connectionLost(detail: nil) }
    return exitStatus == 0 ? .cleanExit : .exitedWithStatus(Int(exitStatus))
}

/// Classifies a Mosh exit after the session was up: no reason = a clean exit.
public func classifyMoshEnd(reason: String?) -> SessionEndKind {
    let trimmed = reason?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    return trimmed.isEmpty ? .cleanExit : .moshCrashed(reason: trimmed)
}

/// The longest Mosh failure text a banner carries; the rest is in the log.
let maxMoshReasonLength = 200

/// The banner that stays over an ended session. It cannot be dismissed (the terminal
/// behind it no longer takes input, so it must not look alive) and offers Reconnect or Close.
public func sessionEndedBanner(_ kind: SessionEndKind) -> SessionBanner {
    let text: String
    let severity: BannerSeverity
    switch kind {
    case .cleanExit:
        text = "Session ended"; severity = .neutral
    case .exitedWithStatus(let code):
        text = "Session ended (exit \(code))"; severity = .neutral
    case .killedBySignal(let signal):
        text = "Session ended by signal \(signal)"; severity = .warning
    case .connectionLost:
        text = "Connection lost"; severity = .error
    case .moshCrashed(let reason):
        let shown = reason.count > maxMoshReasonLength ? String(reason.prefix(maxMoshReasonLength)) + "..." : reason
        text = "Mosh stopped: \(shown)"; severity = .error
    }
    return SessionBanner(
        id: BannerSlot.sessionEnded, priority: BannerSlot.sessionEndedPriority,
        severity: severity, text: text,
        actions: [BannerAction(id: BannerActionID.reconnect, label: "Reconnect", isPrimary: true),
                  BannerAction(id: BannerActionID.close, label: "Close")],
        isDismissible: false, autoDismissAfter: nil)
}

/// How long the tmux fallback notice stays up when nobody dismisses it.
public let tmuxFallbackBannerSeconds: TimeInterval = 10

/// The banner for a tmux launch that did not happen, or nil when none is due. A host
/// that has tmux turned off on purpose gets nothing: the user did not ask for tmux.
public func degradeBanner(_ reason: DegradeReason) -> SessionBanner? {
    let text: String
    switch reason {
    case .optedOut:
        return nil
    case .tmuxNotFound:
        text = "tmux isn't installed on this host, so you're in a plain shell. Install tmux 3.0 or newer to get windows and panes."
    case .tooOld(let v):
        text = "tmux \(v.major).\(v.minor) is too old (3.0 or newer is needed), so you're in a plain shell."
    case .couldNotStart:
        text = "Couldn't start tmux. Check the session name in this host's settings. You're in a plain shell."
    }
    return SessionBanner(
        id: BannerSlot.tmuxDegraded, priority: BannerSlot.tmuxDegradedPriority,
        severity: .warning, text: text, autoDismissAfter: tmuxFallbackBannerSeconds)
}

/// The banner for a Mosh session that fell back to SSH. It carries the real reason, so
/// it stays until the user dismisses it.
public func moshFallbackBanner(text: String) -> SessionBanner {
    SessionBanner(id: BannerSlot.moshFallback, priority: BannerSlot.moshFallbackPriority,
                  severity: .warning, text: text)
}

/// How long the "previous session was gone" notice stays up when nobody dismisses it.
public let resumeNoticeSeconds: TimeInterval = 15

/// A Mosh session that could not be resumed was replaced by a new connection: say so,
/// rather than letting a fresh shell pass for the old one.
public func lostSessionNotice(tmuxSessionName: String?) -> SessionBanner {
    let text = tmuxSessionName == nil
        ? "Your previous session was no longer running, so this is a new one. Anything that was running in it is gone."
        : "Your previous session was no longer running, so this is a new connection. It reattached your tmux session."
    return SessionBanner(
        id: BannerSlot.resumeNotice, priority: BannerSlot.resumeNoticePriority,
        severity: .warning, text: text, autoDismissAfter: resumeNoticeSeconds)
}

/// How long a short notice stays up: long enough to read, from 4 seconds up to 12 for a
/// long one (about 14 characters a second, plus two seconds to notice it).
public func noticeSeconds(for text: String) -> TimeInterval {
    min(12, max(4, 2 + Double(text.count) / 14))
}

/// A brief notice over the session (a refused clipboard write, a host-key note).
public func noticeBanner(_ text: String) -> SessionBanner {
    SessionBanner(id: BannerSlot.notice, priority: BannerSlot.noticePriority, severity: .neutral,
                  text: text, autoDismissAfter: noticeSeconds(for: text))
}
