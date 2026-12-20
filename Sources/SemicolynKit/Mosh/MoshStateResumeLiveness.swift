// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// Timing for the state-resume liveness check: after a Mosh state-resume re-homes,
/// the server must answer the forced repaint (output past a small byte floor) within a
/// window, or the session is replaced by a fresh connect.
public enum MoshStateResumeLiveness {
    /// One window, from the first frame (or from the network coming back).
    public static let windowSeconds: Double = 4
    /// How many more windows a session that showed some sign of life may get.
    public static let maxExtensions = 1
    /// Output chunks mosh-client writes after a state-resume's first frame without a word
    /// from the server: its restore output (the terminal-open sequence) and the full
    /// repaint the app forces with Ctrl-^ Ctrl-L, which mosh-client draws from the screen
    /// it restored (`repaint_requested`, iosclient.cc). Neither says the server answered.
    public static let clientOwnChunks = 2
}

/// The verdict at the end of a liveness window with no repaint yet.
public enum MoshLivenessVerdict: Equatable, Sendable {
    /// Wait one more window.
    case extend
    /// Treat the server as unreachable: replace the session with a fresh connect.
    case dead
}

/// Decide what to do when a liveness window ends without the repaint.
///
/// A window that saw some sign of life gets one more (`MoshStateResumeLiveness.maxExtensions`):
/// output beyond mosh-client's own that stayed under the floor (the server is answering,
/// slowly), or a network that changed or had to be waited for (Wi-Fi joining, a VPN
/// coming up at wake). Silence on a steady network, or a window already extended, is
/// `dead`, so a dead server is still replaced within a bounded time.
/// - Parameters:
///   - outputChunksSinceFirstFrame: every output chunk since the first frame. The first
///     `MoshStateResumeLiveness.clientOwnChunks` are mosh-client's own, not the server's.
///   - networkChanged: the network path changed, or the check had to wait for one.
///   - extensionsUsed: windows already added.
public func moshStateResumeLivenessVerdict(outputChunksSinceFirstFrame: Int, networkChanged: Bool,
                                           extensionsUsed: Int) -> MoshLivenessVerdict {
    guard extensionsUsed < MoshStateResumeLiveness.maxExtensions else { return .dead }
    let serverAnswered = outputChunksSinceFirstFrame > MoshStateResumeLiveness.clientOwnChunks
    return serverAnswered || networkChanged ? .extend : .dead
}
