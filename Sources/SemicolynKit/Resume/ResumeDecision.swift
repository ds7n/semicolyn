// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// What the App should do to resume on launch. Pure + Linux-tested; the App tier
/// only executes the returned action.
public enum ResumeAction: Equatable, Sendable {
    /// Warm: the live ConnectionViewModel + transport are still in memory; re-show it.
    case reforeground
    /// Cold Mosh: rebuild the transport from this record and read its secret.
    case coldReattach(ResumableSession)
    /// Raw SSH: ask before reconnecting (a reconnect is a fresh shell).
    case promptRaw(ResumableSession)
    /// Nothing to resume.
    case none
}

/// Decide how to resume.
/// - record: the most-recent resumable session, or nil. A retired record
///   (`ResumableSession.isRetired`) is never resumed.
/// - isWarm: whether a live session object survived in memory (process not killed).
/// - secretPresent: whether the reconnect secret exists in the SecretStore (Mosh cold path).
public func resumeDecision(record: ResumableSession?, isWarm: Bool, secretPresent: Bool) -> ResumeAction {
    guard let record, !record.isRetired else { return .none }
    switch record.transport {
    case .ssh:
        return .promptRaw(record)
    case .mosh:
        if isWarm { return .reforeground }
        return secretPresent ? .coldReattach(record) : .none
    }
}

/// Decide whether a warm foreground re-homes a suspended Mosh session.
///
/// Only the session this screen owns may come back on it: `record` is the record saved
/// under `ownSessionID`, and one for any other session (another screen's, a newer one
/// in the store) is refused, so two screens never rejoin the same Mosh session.
/// - Returns: `.coldReattach(record)` for this session's own Mosh record when its
///   reconnect secret is present (or exists but could not be read: the reattach then
///   says so); `.none` otherwise (no record, another session's, a raw SSH or retired
///   record, no secret).
public func foregroundResumeDecision(ownSessionID: UUID, record: ResumableSession?,
                                     secretPresent: Bool) -> ResumeAction {
    guard let record, record.sessionID == ownSessionID else { return .none }
    guard case .coldReattach(let own) = resumeDecision(record: record, isWarm: false,
                                                        secretPresent: secretPresent) else { return .none }
    return .coldReattach(own)
}

/// The tmux session name a resume record carries, or nil for a session without tmux.
///
/// A session counts as tmux once the launch has chosen tmux: the gesture controller is
/// installed, OR its install is still pending because the terminal view has not mounted
/// yet. After a resume the view is rebuilt, and the record is captured at Mosh's first
/// frame, which can come before the new view mounts. Judging by the installed controller
/// alone then saved the record without the name, and the NEXT resume came back as a plain
/// shell, where a sideways swipe scrolls instead of switching windows (device 2026-12-16).
/// A launch that found tmux missing clears both, so it records nil.
/// - Parameters:
///   - name: the session name this connection launched tmux with.
///   - controllerInstalled: the gesture controller exists.
///   - installPending: the controller is waiting for the terminal view to mount.
public func resumeTmuxSessionName(_ name: String, controllerInstalled: Bool,
                                  installPending: Bool) -> String? {
    guard controllerInstalled || installPending, isValidTmuxSessionName(name) else { return nil }
    return name
}
