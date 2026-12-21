// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only

/// What happens to a saved session (its record, secret and saved Mosh state) when its
/// state-resume went unanswered and a fresh connect starts in its place.
public enum UnansweredResumeRecordAction: Equatable, Sendable {
    /// Keep it, marked (`ResumableSession.keptAfterUnansweredResume`), until the
    /// replacement settles (`replacedResumeRecordRetires`): if the replacement never gets
    /// through, the next launch may resume it once more.
    case keepForOneMoreResume
    /// It already had its one more resume: remove it now.
    case retire
}

/// The saved session whose state-resume went unanswered, as a fresh connect replaces it.
///
/// The liveness verdict is a guess (a VPN still coming up, a weak network), so the first
/// unanswered resume keeps the session for one more launch. A session kept that way
/// whose resume goes unanswered again is removed, so it can never be replayed on every
/// launch.
/// - Parameter keptAfterUnansweredResume: the session's record carried the mark when it
///   was read for this resume.
public func unansweredResumeRecordAction(keptAfterUnansweredResume: Bool) -> UnansweredResumeRecordAction {
    keptAfterUnansweredResume ? .retire : .keepForOneMoreResume
}

/// How the fresh connect that replaced an unanswered state-resume ended.
public enum ReplacementEnd: Equatable, Sendable {
    /// It reached its connected edge.
    case connected
    /// The user left it before it connected: Cancel or Close (the password form's
    /// Cancel and the failure screen's Close included), a dismissed sign-in, or
    /// Disconnect.
    case userLeft
    /// It failed without the user choosing that (the network, the server, a refused
    /// sign-in). The failure screen's Retry carries the replacement on; its Close is
    /// `userLeft`.
    case failed
}

/// Whether the replaced session (record, secret and saved state) goes now. It goes once
/// the replacement connects, or once the user leaves the replacement: they chose not to
/// continue, so the old session must not come back at the next launch. A failure the
/// user did not choose keeps it, so the next launch can still resume it (at most once
/// more: `unansweredResumeRecordAction`).
public func replacedResumeRecordRetires(after end: ReplacementEnd) -> Bool {
    switch end {
    case .connected, .userLeft: return true
    case .failed: return false
    }
}
