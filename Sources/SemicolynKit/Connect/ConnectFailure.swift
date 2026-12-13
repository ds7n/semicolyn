// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only

import Foundation

/// Which kind of error the SSH core reported, mirroring its `ConnectError` cases so
/// the wording below can live (and be tested) here without the UniFFI bridge.
public enum ConnectErrorKind: Equatable, Sendable {
    /// The user (or a failed trust-store read) refused the server's host key.
    case hostKeyRejected
    /// A transport or protocol error; the raw message says which.
    case transport
    /// The client certificate is unusable.
    case certificateInvalid
    /// The handshake did not finish in time.
    case timeout
    /// The core refused an outdated algorithm the user had not accepted.
    case tier3NotAccepted
    /// Anything that is not a `ConnectError`.
    case other
}

/// Why a connection or sign-in failed, as far as the app can tell.
public enum ConnectFailureCause: Equatable, Sendable {
    // Reaching the server
    case hostKeyRejected
    case timeout
    case dnsFailure
    case connectionRefused
    case unreachable
    /// No route to a private or `.local` address: usually the Local Network permission.
    case localNetworkDenied
    case noCommonAlgorithm
    /// The core refused an outdated algorithm the user had not accepted.
    case outdatedAlgorithmRefused
    case connectionClosed
    case certificateInvalid
    /// The server was reached and signed in to, but Mosh could not be started on it.
    case moshUnavailable
    case unknown
    // Signing in
    case passwordNeeded
    case passwordRejected
    case keyRejected
    case keyAndPasswordRejected
    case keyNotOnDevice
    case keyUnusable
    case methodNotAccepted
    case secondFactorIncomplete
    case keyboardInteractiveRejected
}

/// A follow-up the failure screen can offer next to the message.
public enum ConnectFailureAction: Equatable, Sendable {
    /// Open the app's page in Settings so the user can allow Local Network.
    case openLocalNetworkSettings
    /// Turn on the host's older (Tier 2) algorithms and retry. Offered only while that
    /// toggle is off; outdated (Tier 3) algorithms are never switched on this way.
    case allowOlderAlgorithms
    /// Open the host's editor at its older-algorithms section, where the outdated (Tier 3)
    /// toggle and its warning live.
    case openAlgorithmSettings
    /// Open this one session over SSH instead of Mosh (the host stays set to Mosh).
    case connectWithSSHThisTime
}

/// A connection or sign-in failure in plain words: what happened, what to do next,
/// and the raw error text for a "Details" disclosure.
public struct ConnectFailure: Equatable, Sendable {
    public var cause: ConnectFailureCause
    /// A few words: what happened.
    public var title: String
    /// One or two sentences: why, and the next step.
    public var message: String
    public var nextAction: ConnectFailureAction?
    /// The unmodified error text, or nil when there is none.
    public var rawDetail: String?

    public init(cause: ConnectFailureCause, title: String, message: String,
                nextAction: ConnectFailureAction? = nil, rawDetail: String? = nil) {
        self.cause = cause; self.title = title; self.message = message
        self.nextAction = nextAction; self.rawDetail = rawDetail
    }

    /// The host has no user, here or in Connection Defaults: nothing was tried.
    public static let userUnset = ConnectFailure(
        cause: .unknown, title: "No user set",
        message: "Set a user for this host, or in Connection Defaults, then try again.")

    /// Title and message as one string, for places that show a single line of text.
    public var summary: String { "\(title). \(message)" }

    /// True when the typed password was the problem, so the app should ask for it
    /// again (a blank field, with this failure shown) instead of offering Retry.
    public var isPasswordProblem: Bool {
        switch cause {
        case .passwordRejected, .keyAndPasswordRejected, .passwordNeeded: return true
        default: return false
        }
    }
}

/// Words for a failed connect.
///
/// - Parameters:
///   - kind: the SSH core's error case.
///   - rawMessage: the error's text (the `Transport`/`CertificateInvalid` message,
///     or `String(describing:)` of any other error).
///   - host: the host name or address that was dialed, to recognise a private or
///     `.local` target.
///   - algorithms: which older algorithm tiers the failed attempt already allowed, so the
///     "no common algorithm" next step moves on to the next tier instead of repeating.
public func describeConnectFailure(kind: ConnectErrorKind, rawMessage: String,
                                   host: String, algorithms: AlgorithmPolicy = .modern) -> ConnectFailure {
    let raw = rawMessage.trimmingCharacters(in: .whitespacesAndNewlines)
    let detail: String? = raw.isEmpty ? nil : raw
    let text = raw.lowercased()

    switch kind {
    case .hostKeyRejected:
        return ConnectFailure(
            cause: .hostKeyRejected, title: "Host key not trusted",
            message: "Semicolyn didn't connect because the server's key wasn't trusted. "
                + "Connect again and compare the fingerprint with the one on your server.",
            rawDetail: detail)
    case .timeout:
        return timeoutFailure(detail)
    case .certificateInvalid:
        return certificateFailure(text: text, detail: detail)
    case .tier3NotAccepted:
        return ConnectFailure(
            cause: .outdatedAlgorithmRefused, title: "Outdated encryption not accepted",
            message: "Semicolyn stopped because the server needed outdated encryption you haven't "
                + "accepted. Connect again and choose Continue when asked, or update the server.",
            rawDetail: detail)
    case .transport, .other:
        break
    }

    if text.contains("no common") || text.contains("unknown algorithm") {
        return noCommonAlgorithmFailure(raw: raw, algorithms: algorithms, detail: detail)
    }
    if containsAny(text, ["failed to lookup address", "nodename nor servname", "name or service not known",
                          "name resolution", "no address associated", "could not resolve"]) {
        return dnsFailure(host: host, detail: detail)
    }
    if text.contains("connection refused") {
        return ConnectFailure(
            cause: .connectionRefused, title: "Connection refused",
            message: "The server's computer answered, but nothing accepted the connection. "
                + "Check the port number and that the SSH server is running.",
            rawDetail: detail)
    }
    if containsAny(text, ["no route to host", "network is unreachable", "host is unreachable",
                          "host is down", "network is down"]) {
        return unreachableFailure(host: host, detail: detail)
    }
    if containsAny(text, ["timed out", "timeout"]) {
        return timeoutFailure(detail)
    }
    if containsAny(text, ["connection reset", "broken pipe", "closed by the remote", "disconnected",
                          "connection aborted"]) {
        return ConnectFailure(
            cause: .connectionClosed, title: "Connection closed",
            message: "The server closed the connection. Check that your account is allowed to log in, "
                + "then try again.",
            rawDetail: detail)
    }
    return ConnectFailure(
        cause: .unknown, title: "Couldn't connect",
        message: "Something went wrong while connecting. Try again, and check Details if it keeps happening.",
        rawDetail: detail)
}

/// "No algorithm in common": offer exactly the tier that gives this failure an algorithm
/// in common, read from what the server offered. Tier 2 (no warning) is one tap; Tier 3
/// goes through the editor, where its warning is, and never switches Tier 2 on the way.
/// When the text can't be read, fall back to climbing the tiers one at a time.
private func noCommonAlgorithmFailure(raw: String, algorithms: AlgorithmPolicy,
                                      detail: String?) -> ConnectFailure {
    let title = "Server needs older algorithms"
    let tier2 = ConnectFailure(
        cause: .noCommonAlgorithm, title: title,
        message: "This server only offers older security algorithms that Semicolyn doesn't use by "
            + "default. You can allow them for this host only.",
        nextAction: .allowOlderAlgorithms, rawDetail: detail)
    let tier3 = ConnectFailure(
        cause: .noCommonAlgorithm, title: title,
        message: "This server needs outdated, weak algorithms (SHA-1). You can allow them in this "
            + "host's settings, or update the server's SSH settings to offer current algorithms.",
        nextAction: .openAlgorithmSettings, rawDetail: detail)
    let neither = ConnectFailure(
        cause: .noCommonAlgorithm, title: "Server's algorithms aren't supported",
        message: "This server only offers algorithms Semicolyn doesn't support (for example "
            + "diffie-hellman-group1-sha1). Update the server's SSH settings to offer current algorithms.",
        rawDetail: detail)
    if let parsed = parseNoCommonAlgorithm(raw) {
        switch algorithmHelp(for: parsed, policy: algorithms) {
        case .tier2: return tier2
        case .tier3: return tier3
        case .neither: return neither
        }
    }
    if !algorithms.allowLegacy { return tier2 }
    if !algorithms.allowDeprecated { return tier3 }
    return ConnectFailure(
        cause: .noCommonAlgorithm, title: title,
        message: "No algorithm in common, even with older and outdated ones allowed. Update the "
            + "server's SSH settings to offer current algorithms.",
        rawDetail: detail)
}

/// A failure after the user spent a while on the outdated-encryption warning: the server
/// may simply have given up waiting, so a dropped connection says so.
public func connectFailureAfterWarning(_ failure: ConnectFailure) -> ConnectFailure {
    switch failure.cause {
    case .connectionClosed, .unknown, .timeout:
        return ConnectFailure(
            cause: .connectionClosed, title: "Connection closed",
            message: "The server closed the connection while waiting. Try again.",
            rawDetail: failure.rawDetail)
    default:
        return failure
    }
}

private func containsAny(_ text: String, _ needles: [String]) -> Bool {
    needles.contains { text.contains($0) }
}

private func timeoutFailure(_ detail: String?) -> ConnectFailure {
    ConnectFailure(
        cause: .timeout, title: "Connection timed out",
        message: "The server didn't answer in time. Check the address and your network, then try again.",
        rawDetail: detail)
}

private func dnsFailure(host: String, detail: String?) -> ConnectFailure {
    var message = "The server's name couldn't be looked up. Check the spelling and your internet connection."
    var action: ConnectFailureAction?
    if isLocalNetworkHost(host) {
        // A denied Local Network permission makes `.local` lookups fail like this too.
        message += " For a .local name, also check that Semicolyn is allowed to use your local network."
        action = .openLocalNetworkSettings
    }
    return ConnectFailure(cause: .dnsFailure, title: "Can't find that server", message: message,
                          nextAction: action, rawDetail: detail)
}

private func unreachableFailure(host: String, detail: String?) -> ConnectFailure {
    if isLocalNetworkHost(host) {
        return ConnectFailure(
            cause: .localNetworkDenied, title: "Can't reach this device on your local network",
            message: "Semicolyn may not be allowed to use your local network. Turn on Local Network for "
                + "Semicolyn in Settings, then try again. Also check that you are on the same Wi-Fi.",
            nextAction: .openLocalNetworkSettings, rawDetail: detail)
    }
    return ConnectFailure(
        cause: .unreachable, title: "Can't reach the server",
        message: "There's no network route to it. Check your internet connection and the server's address.",
        rawDetail: detail)
}

private func certificateFailure(text: String, detail: String?) -> ConnectFailure {
    let message: String
    if text.contains("expired") {
        message = "This host's sign-in certificate has expired. Get a new one, or pick a different key for this host."
    } else if text.contains("not yet valid") {
        message = "This host's sign-in certificate isn't valid yet. Check this device's date and time."
    } else if text.contains("does not match") {
        message = "The certificate doesn't belong to this key. Pick the matching key for this host."
    } else if text.contains("malformed") {
        message = "The certificate couldn't be read. Add it to this host again."
    } else {
        message = "The sign-in certificate can't be used. Check the certificate and key set for this host."
    }
    return ConnectFailure(cause: .certificateInvalid, title: "Certificate problem",
                          message: message, rawDetail: detail)
}

/// A host set to Mosh whose server could not start Mosh: the specific reason, and a way
/// to get in anyway. The session does not quietly use SSH instead, so this is the screen
/// the user sees, with Retry (same attempt) and "Connect with SSH this time".
public func moshSetupFailure(reason: String) -> ConnectFailure {
    ConnectFailure(
        cause: .moshUnavailable, title: "Mosh couldn't start", message: reason,
        nextAction: .connectWithSSHThisTime, rawDetail: nil)
}
