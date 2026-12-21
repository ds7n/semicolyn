// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// Bounds on the one-shot SSH exec that starts `mosh-server` (and on the stale-session
/// cleanup that reuses it), so a half-dead link or a chatty server can neither stall the
/// connect nor grow memory without limit.
public enum MoshBootstrapLimits {
    /// The longest the exec channel may take to open (session channel, PTY, exec: three
    /// round trips). Normally well under a second; a link that has not answered by then
    /// is not going to carry a Mosh bootstrap.
    public static let openSeconds: Double = 10
    /// After the open, the longest to wait for the command to finish (it prints its
    /// `MOSH CONNECT` line and exits).
    public static let exitSeconds: Double = 2
    /// The most output kept: the real answer is a few lines (a few hundred bytes).
    public static let captureBytes = 64 * 1024
}

/// Collects a command's output up to `limit` bytes; anything after that is dropped
/// and counted.
public struct BoundedByteCapture: Equatable, Sendable {
    /// The most bytes kept (never negative).
    public let limit: Int
    /// The bytes kept, in arrival order.
    public private(set) var bytes: [UInt8] = []
    /// Bytes dropped because the limit was reached.
    public private(set) var droppedCount = 0

    /// - Parameter limit: the most bytes to keep; a negative limit keeps none.
    public init(limit: Int) {
        self.limit = max(0, limit)
    }

    /// Keeps as much of `chunk` as fits and counts the rest as dropped.
    public mutating func append(_ chunk: [UInt8]) {
        let room = max(0, limit - bytes.count)
        bytes.append(contentsOf: chunk.prefix(room))
        droppedCount += max(0, chunk.count - room)
    }

    /// True once anything was dropped.
    public var truncated: Bool { droppedCount > 0 }
}
