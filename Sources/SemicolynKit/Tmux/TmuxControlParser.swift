// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// One command's reply in tmux control mode: the lines between a `%begin` and
/// its matching `%end` (success) or `%error` (failure).
public struct TmuxControlReply: Equatable, Sendable {
    /// tmux's command number from the `%begin` line (server-wide, not per client).
    public let number: Int
    /// True when the block ended with `%error`.
    public let isError: Bool
    /// The payload lines, without line terminators.
    public let lines: [String]

    public init(number: Int, isError: Bool, lines: [String]) {
        self.number = number
        self.isError = isError
        self.lines = lines
    }
}

/// The control-mode notifications the app acts on. Anything else is `.other`.
public enum TmuxNotification: Equatable, Sendable {
    /// `%session-window-changed $S @W`: the current window of a session changed.
    case sessionWindowChanged(sessionID: String, windowID: String)
    /// `%window-add @W`
    case windowAdd(windowID: String)
    /// `%window-close @W`
    case windowClose(windowID: String)
    /// `%session-changed $S name`: the control client now shows this session.
    case sessionChanged(sessionID: String, name: String)
    /// `%exit [reason]`: tmux is detaching the control client.
    case exit(reason: String?)
    /// Any other `%` notification, by name (without the `%`).
    case other(name: String)
}

/// One parsed unit of control-mode output.
public enum TmuxControlEvent: Equatable, Sendable {
    case reply(TmuxControlReply)
    case notification(TmuxNotification)
    /// A line longer than `TmuxControlParser.maxLineBytes` was dropped.
    case overflow
}

/// Incremental parser for `tmux -C` output (no PTY: lines end in LF; a trailing
/// CR is tolerated). Feed it raw chunks as they arrive; it buffers partial lines.
///
/// A block ends only at a `%end`/`%error` line whose time, number and flags
/// equal its `%begin`, so payload text that happens to start with `%end` cannot
/// end a block early.
public struct TmuxControlParser: Sendable {
    /// The longest line kept, in bytes. Longer lines are dropped (`.overflow`)
    /// so a runaway stream cannot grow memory without bound.
    public static let maxLineBytes = 1 << 20

    private var pending: [UInt8] = []
    private var discarding = false
    private var block: (guardSuffix: String, number: Int, lines: [String])?

    public init() {}

    /// Consumes `bytes` and returns the events completed by them, in order.
    public mutating func feed(_ bytes: [UInt8]) -> [TmuxControlEvent] {
        var events: [TmuxControlEvent] = []
        for byte in bytes {
            if byte == 0x0A {
                if discarding {
                    discarding = false
                    pending.removeAll(keepingCapacity: true)
                    continue
                }
                var line = pending
                pending.removeAll(keepingCapacity: true)
                if line.last == 0x0D { line.removeLast() }
                if let event = handle(line: String(decoding: line, as: UTF8.self)) {
                    events.append(event)
                }
                continue
            }
            if discarding { continue }
            if pending.count >= Self.maxLineBytes {
                discarding = true
                pending.removeAll(keepingCapacity: true)
                events.append(.overflow)
                continue
            }
            pending.append(byte)
        }
        return events
    }

    private mutating func handle(line: String) -> TmuxControlEvent? {
        if var open = block {
            if let end = Self.blockEnd(line), end.suffix == open.guardSuffix {
                block = nil
                return .reply(TmuxControlReply(number: open.number, isError: end.isError, lines: open.lines))
            }
            open.lines.append(line)
            block = open
            return nil
        }
        if line.hasPrefix("%begin ") {
            let suffix = String(line.dropFirst("%begin ".count))
            let fields = suffix.split(separator: " ")
            let number = fields.count >= 2 ? Int(fields[1]) ?? -1 : -1
            block = (suffix, number, [])
            return nil
        }
        guard line.hasPrefix("%") else { return nil }
        return .notification(Self.notification(line))
    }

    /// `%end <suffix>` or `%error <suffix>` -> (isError, suffix).
    private static func blockEnd(_ line: String) -> (isError: Bool, suffix: String)? {
        if line.hasPrefix("%end ") { return (false, String(line.dropFirst("%end ".count))) }
        if line.hasPrefix("%error ") { return (true, String(line.dropFirst("%error ".count))) }
        return nil
    }

    private static func notification(_ line: String) -> TmuxNotification {
        let parts = line.dropFirst().split(separator: " ", maxSplits: 2, omittingEmptySubsequences: false)
        let name = parts.first.map(String.init) ?? ""
        let arg1 = parts.count > 1 ? String(parts[1]) : nil
        let arg2 = parts.count > 2 ? String(parts[2]) : nil
        switch name {
        case "session-window-changed":
            if let s = arg1, let w = arg2 { return .sessionWindowChanged(sessionID: s, windowID: w) }
        case "window-add":
            if let w = arg1 { return .windowAdd(windowID: w) }
        case "window-close":
            if let w = arg1 { return .windowClose(windowID: w) }
        case "session-changed":
            if let s = arg1, let n = arg2 { return .sessionChanged(sessionID: s, name: n) }
        case "exit":
            let reason = [arg1, arg2].compactMap { $0 }.joined(separator: " ")
            return .exit(reason: reason.isEmpty ? nil : reason)
        default:
            break
        }
        return .other(name: name)
    }
}
