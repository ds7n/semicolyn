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
    /// The `%begin` line's flags field: tmux writes 1 for a command that came from a
    /// line this control client wrote (and for commands such a line runs, as
    /// `if-shell` does), 0 for one tmux ran on this client's queue on its own: the
    /// attach command line, a user's `after-*` hook (tmux `cmdq_guard`, flag
    /// `CMDQ_STATE_CONTROL`). -1 when the field is missing or not a number.
    public let flags: Int

    public init(number: Int, isError: Bool, lines: [String], flags: Int = 1) {
        self.number = number
        self.isError = isError
        self.lines = lines
        self.flags = flags
    }

    /// Whether the block can answer a line this client wrote: every flags value but
    /// 0 (an unreadable field counts, so a reply is never lost to a format change).
    public var answersClientLine: Bool { flags != 0 }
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
    /// The reply block `%begin`-numbered `number` grew past
    /// `TmuxControlParser.maxBlockLines` lines or `maxBlockBytes` bytes before its end:
    /// its payload was dropped and the parser went back to reading top-level lines, so
    /// an unterminated `%begin` cannot hold the rest of the stream. `flags` is the
    /// `%begin` line's flags field, as in `TmuxControlReply.flags` (0: tmux ran the
    /// command on its own, so the block answered no line the client wrote).
    case blockOverflow(number: Int, flags: Int)
}

/// Incremental parser for `tmux -C` output (no PTY: lines end in LF; a trailing
/// CR is tolerated). Feed it raw chunks as they arrive; it buffers partial lines.
///
/// A block ends only at a `%end`/`%error` line whose time, number and flags
/// equal its `%begin`, so payload text that happens to start with `%end` cannot
/// end a block early. A tmux notification line (`%window-add @3`, one of
/// `notificationNames`) inside a block is not part of the reply and is dropped:
/// tmux before 3.8 could write one between a waiting command's `%begin` and `%end`,
/// where it would otherwise pass for the reply's first line. A pane id (`%12 ...`) is
/// not a notification name, so `list-panes` payload stays.
public struct TmuxControlParser: Sendable {
    /// The longest line kept, in bytes. Longer lines are dropped (`.overflow`)
    /// so a runaway stream cannot grow memory without bound.
    public static let maxLineBytes = 1 << 20
    /// The most payload lines one reply block keeps; one more ends it as
    /// `.blockOverflow`. The app's own replies are a few lines (one per pane or session).
    public static let maxBlockLines = 10_000
    /// The most payload bytes (UTF-8, terminators excluded) one reply block keeps; more
    /// ends it as `.blockOverflow`. At least `maxLineBytes`, so one longest line fits.
    public static let maxBlockBytes = 4 << 20

    /// Every notification tmux writes in control mode (tmux(1), CONTROL MODE), by name.
    static let notificationNames: Set<String> = [
        "client-detached", "client-session-changed", "config-error", "continue", "exit",
        "extended-output", "layout-change", "message", "output", "pane-mode-changed",
        "paste-buffer-changed", "paste-buffer-deleted", "pause", "session-changed",
        "session-renamed", "session-window-changed", "sessions-changed",
        "subscription-changed", "unlinked-window-add", "unlinked-window-close",
        "unlinked-window-renamed", "window-add", "window-close", "window-pane-changed",
        "window-renamed",
    ]

    private let blockLineLimit: Int
    private let blockByteLimit: Int
    private var pending: [UInt8] = []
    private var discarding = false
    /// The open reply block's `%begin` suffix, number and flags; its payload is kept
    /// apart in `blockLines` so appending a line never copies the whole array.
    private var block: (guardSuffix: String, number: Int, flags: Int)?
    private var blockLines: [String] = []
    private var blockBytes = 0

    public init() {
        self.init(maxBlockLines: Self.maxBlockLines, maxBlockBytes: Self.maxBlockBytes)
    }

    /// A parser with its own block limits (tests use small ones).
    init(maxBlockLines: Int, maxBlockBytes: Int) {
        blockLineLimit = maxBlockLines
        blockByteLimit = maxBlockBytes
    }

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
        if let open = block {
            if let end = Self.blockEnd(line), end.suffix == open.guardSuffix {
                let lines = blockLines
                closeBlock()
                return .reply(TmuxControlReply(number: open.number, isError: end.isError, lines: lines,
                                               flags: open.flags))
            }
            if Self.isNotification(line) { return nil }
            let bytes = line.utf8.count
            guard blockLines.count < blockLineLimit, bytes <= blockByteLimit - blockBytes else {
                closeBlock()
                return .blockOverflow(number: open.number, flags: open.flags)
            }
            blockLines.append(line)
            blockBytes += bytes
            return nil
        }
        if line.hasPrefix("%begin ") {
            let suffix = String(line.dropFirst("%begin ".count))
            let fields = suffix.split(separator: " ")
            let number = fields.count >= 2 ? Int(fields[1]) ?? -1 : -1
            let flags = fields.count >= 3 ? Int(fields[2]) ?? -1 : -1
            block = (suffix, number, flags)
            return nil
        }
        guard line.hasPrefix("%") else { return nil }
        return .notification(Self.notification(line))
    }

    private mutating func closeBlock() {
        block = nil
        blockLines = []
        blockBytes = 0
    }

    /// Whether `line` is a tmux notification: `%` then one of `notificationNames`, then
    /// a space or the end.
    private static func isNotification(_ line: String) -> Bool {
        guard line.hasPrefix("%") else { return false }
        let name = line.dropFirst().prefix { $0 != " " }
        return notificationNames.contains(String(name))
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
