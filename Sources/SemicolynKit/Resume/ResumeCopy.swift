// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// Why a cold reattach to a saved Mosh session did not work.
public enum ResumeFailureCause: Equatable, Sendable {
    /// The session's saved key is gone from this device.
    case noStoredSecret
    /// The key-access check (Face ID or passcode) was refused or cancelled.
    case keyAccessRefused
    /// The saved server address no longer resolves.
    case cannotResolveHost
    /// The session on the server ended or never answered; `reason` is Mosh's message if any.
    case serverSessionEnded(reason: String?)
}

/// What the "couldn't resume" card says: shown centered on the screen, with the host and
/// the reason, rather than as a strip over a blank page.
public struct ResumeFailureCard: Equatable, Sendable {
    public let title: String
    public let message: String
    /// Try the same session again.
    public let retryLabel: String
    /// Open a new connection to the host.
    public let startFreshLabel: String
    public let backLabel: String
}

/// Words for a failed resume. `hadTmux`: the saved session ran tmux, so a new connection
/// reattaches it instead of starting from nothing, and the button says so.
public func resumeFailureCard(hostLabel: String, cause: ResumeFailureCause, hadTmux: Bool) -> ResumeFailureCard {
    let message: String
    switch cause {
    case .noStoredSecret:
        message = "The saved details for this session are gone, so it can't be picked up again."
    case .keyAccessRefused:
        message = "Your key wasn't unlocked, so semicolyn didn't reconnect."
    case .cannotResolveHost:
        message = "semicolyn couldn't find this host's address. Check your network, then try again."
    case .serverSessionEnded(let reason):
        let detail = reason?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        message = detail.isEmpty
            ? "The session on the server is no longer running."
            : "The session on the server is no longer running (\(detail))."
    }
    return ResumeFailureCard(
        title: "Couldn't resume \(hostLabel)",
        message: message,
        retryLabel: "Try Again",
        startFreshLabel: hadTmux ? "Reconnect to tmux" : "Start New Session",
        backLabel: "Back to Hosts")
}

/// What the "Reconnect?" card for a saved SSH session says.
public struct ResumePromptCard: Equatable, Sendable {
    public let title: String
    public let message: String
    public let reconnectLabel: String
    public let notNowLabel: String
}

public func resumePromptCard(hostLabel: String, hadTmux: Bool) -> ResumePromptCard {
    ResumePromptCard(
        title: "Reconnect to \(hostLabel)?",
        message: hadTmux
            ? "Your connection closed when the app did. Reconnecting reattaches your tmux session."
            : "Your connection closed when the app did. Reconnecting starts a new shell; "
              + "whatever was running in the old one is gone.",
        reconnectLabel: "Reconnect",
        notNowLabel: "Not Now")
}
