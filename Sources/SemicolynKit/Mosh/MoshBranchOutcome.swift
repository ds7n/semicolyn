// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only

import Foundation

/// The `ConnectionViewModel` Mosh-branch decision: hand off to a Mosh session,
/// or report why Mosh could not start. Extracted here (pure, Linux-tested) so the
/// decision is covered off the Apple-only bridge gate.
public enum MoshBranchOutcome: Equatable, Sendable {
    case mosh(port: Int, key: String)
    /// `reason` says why Mosh could not start and what to do about it. A host set to
    /// Mosh does not quietly use SSH, so it carries no "using SSH" wording.
    case fallback(reason: String)
}

/// Maps captured `mosh-server` bootstrap stdout + the resolved `mosh.enabled`
/// flag to a branch outcome. An empty `stdout` (used to represent a bootstrap
/// timeout with no output) parses as `.noConnectLine` → the not-found fallback.
public func moshBranchOutcome(stdout: String, enabled: Bool) -> MoshBranchOutcome {
    switch moshLaunchDecision(enabled: enabled, bootstrap: parseMoshConnect(stdout)) {
    case let .mosh(port, key):
        return .mosh(port: port, key: key)
    case .fallbackSSH:
        // Re-derive a user-facing banner from the underlying cause. Recompute the
        // parse to distinguish the failure classes (cheap; keeps this a pure map).
        if !enabled {
            return .fallback(reason: "Mosh is turned off for this host.")
        }
        switch parseMoshConnect(stdout) {
        case .failed(.noConnectLine):
            return .fallback(reason: moshServerMissingReason)
        case .failed(.malformed):
            return .fallback(reason: moshServerUnreadableReason)
        case .success:
            // Unreachable: enabled + success would have returned .mosh above.
            return .fallback(reason: moshServerMissingReason)
        }
    }
}

/// mosh-server did not answer the bootstrap: not installed, or not on the SSH login's PATH.
public let moshServerMissingReason =
    "mosh-server isn't installed on this host, or isn't on its PATH. "
    + "Install mosh on the server, or set the Server path under Mosh in this host's settings."

/// mosh-server answered, but not in a form the app can use.
public let moshServerUnreadableReason =
    "mosh-server replied in a way Semicolyn couldn't read. "
    + "Check that mosh is installed correctly on the server."

/// The SSH exec that starts mosh-server could not be opened, or did not open within
/// `MoshBootstrapLimits.openSeconds`: mosh-server never ran, so nothing is known about it.
public let moshBootstrapNotRunReason =
    "Semicolyn couldn't run mosh-server on this host over SSH. "
    + "Check your network, then try again."

/// No numeric address to start the UDP session against.
public func moshUnresolvedReason(hostName: String) -> String {
    "Semicolyn couldn't find an address for \(hostName) to start Mosh. Check the host name."
}

/// Mosh was running (or starting) and stopped before it connected, and the session
/// carried on over SSH. `detail` is mosh's own message when it gave one.
public func moshFellBackToSSHText(detail: String?) -> String {
    let because = normalizeMoshReason(detail).map { " (\($0))" } ?? ""
    return "Mosh couldn't connect\(because), so this session is using SSH. "
        + "Check that UDP ports 60000 to 61000 are open on the server."
}
