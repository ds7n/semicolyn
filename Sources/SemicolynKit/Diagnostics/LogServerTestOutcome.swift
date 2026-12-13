// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only

/// The result of Diagnostics' "Test Connection" against the log server, with a short
/// reason category when it fails so the tester knows what to fix.
public enum LogServerTestOutcome: Equatable, Sendable {
    case connected
    /// No answer within the test's time limit.
    case timedOut
    /// The name didn't resolve to an address.
    case hostNotFound
    /// The host answered but nothing is listening on that port.
    case refused
    /// No route to the host (offline, unreachable or firewalled).
    case unreachable
    /// The TLS handshake failed (certificate or protocol mismatch).
    case tlsFailed
    case failed

    /// One line for the Diagnostics screen.
    public var text: String {
        switch self {
        case .connected: return "Connected"
        case .timedOut: return "Failed: no answer from the server. Check the host and port."
        case .hostNotFound: return "Failed: couldn't find that host. Check the spelling, or for a .local name that Local Network is allowed."
        case .refused: return "Failed: the server refused the connection. Check the port."
        case .unreachable: return "Failed: can't reach the server. Check your network or firewall."
        case .tlsFailed: return "Failed: secure connection didn't start. Check the server uses TLS, or whether its certificate changed (Forget Certificate)."
        case .failed: return "Failed: couldn't connect."
        }
    }

    public var isSuccess: Bool { self == .connected }
}
