// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// Lifecycle of the tmux control connection.
public enum TmuxControlPhase: Equatable, Sendable {
    /// No channel.
    case disconnected
    /// Channel open, readiness probe sent, waiting for its reply.
    case attaching
    /// The probe answered: commands may be sent.
    case ready
}

/// Why a command could not be sent.
public enum TmuxControlSendError: Error, Equatable, Sendable {
    /// The control connection is not ready yet (or was lost).
    case notReady
}

/// A reply matched to the command that produced it.
public struct TmuxControlCompletion: Equatable, Sendable {
    /// The id `send` returned.
    public let id: Int
    public let command: String
    public let reply: TmuxControlReply
}

/// What one fed chunk produced, for the app to act on.
public struct TmuxControlOutput: Equatable, Sendable {
    /// True when this chunk moved the client to `.ready`.
    public var becameReady = false
    public var completions: [TmuxControlCompletion] = []
    public var notifications: [TmuxNotification] = []
    public init() {}
}

/// Pure client state for a `tmux -C` control connection (no I/O). The app owns
/// the channel: it writes the strings this returns and feeds back what it reads.
///
/// Readiness: tmux answers the attach command line with blocks of its own, so the
/// client sends a probe (`display-message -p <token>`) and treats the block whose
/// only line is the token as the moment it is ready. Replies before it are
/// ignored.
///
/// After it, replies match sent commands in order (tmux answers one client's lines
/// in the order it received them), with two corrections for blocks that are not one
/// line's own reply:
/// - a block with flags 0 (`TmuxControlReply.answersClientLine`) is a command tmux ran
///   by itself on this client's queue, such as a user's `after-*` hook: skipped;
/// - a line that runs further commands (`needsFence`: `if-shell`) gets one block per
///   command it runs, all with flags 1, and how many depends on the condition. Such a
///   line is followed by a fence, `display-message -p semicolyn-ctl-fence-<id>`: its
///   first block is its reply, every later block until the fence's is dropped.
/// Every other command the app sends answers with exactly one block of its own.
public struct TmuxControlClient: Sendable {
    /// The probe's echo token.
    public static let readyToken = "semicolyn-ctl-ready"
    /// The fence's echo token, before the command id.
    public static let fenceTokenPrefix = "semicolyn-ctl-fence-"

    /// One sent line waiting for its reply (and, when fenced, for its fence).
    private struct InFlight: Sendable {
        let id: Int
        let command: String
        let fenced: Bool
        /// The reply was delivered; a fenced line stays until its fence's block.
        var answered = false
    }

    public private(set) var phase: TmuxControlPhase = .disconnected
    private var parser = TmuxControlParser()
    private var inFlight: [InFlight] = []
    private var nextID = 1

    public init() {}

    /// Whether `command` makes tmux run further commands that answer with blocks of
    /// their own (`if-shell`, or its alias `if`), so it needs a fence.
    public static func needsFence(_ command: String) -> Bool {
        let name = command.prefix { $0 != " " }
        return name == "if-shell" || name == "if"
    }

    /// The channel opened. Returns the probe line to write.
    public mutating func channelOpened() -> String {
        parser = TmuxControlParser()
        inFlight.removeAll()
        phase = .attaching
        return "display-message -p \(Self.readyToken)\n"
    }

    /// The channel closed or failed. In-flight commands are dropped.
    public mutating func channelClosed() {
        phase = .disconnected
        inFlight.removeAll()
        parser = TmuxControlParser()
    }

    /// Queues `command` (one tmux command, no newline). Returns its id and the
    /// text to write: the command's line, then its fence's line when it needs one
    /// (`needsFence`). Fails fast unless `.ready`, so a gesture never waits on a
    /// dead connection.
    public mutating func send(_ command: String) -> Result<(id: Int, line: String), TmuxControlSendError> {
        guard phase == .ready else { return .failure(.notReady) }
        let id = nextID
        nextID += 1
        let fenced = Self.needsFence(command)
        inFlight.append(InFlight(id: id, command: command, fenced: fenced))
        let fence = fenced ? "display-message -p \(Self.fenceTokenPrefix)\(id)\n" : ""
        return .success((id, command + "\n" + fence))
    }

    /// Feeds bytes read from the channel.
    public mutating func feed(_ bytes: [UInt8]) -> TmuxControlOutput {
        var out = TmuxControlOutput()
        for event in parser.feed(bytes) {
            switch event {
            case .overflow:
                continue
            case .blockOverflow(let number, let flags):
                // The dropped block was the oldest line's reply (replies come in order):
                // complete that command with an empty error reply, so every later reply
                // still matches its own command. A flags-0 block answered no line (a
                // hook tmux ran on its own), so it is skipped like its reply would be.
                let lost = TmuxControlReply(number: number, isError: true, lines: [], flags: flags)
                guard phase == .ready, lost.answersClientLine else { continue }
                if let done = answerOldest(with: lost) { out.completions.append(done) }
            case .notification(let n):
                out.notifications.append(n)
                if case .exit = n { channelClosed() }
            case .reply(let reply):
                switch phase {
                case .disconnected:
                    continue
                case .attaching:
                    if !reply.isError && reply.lines == [Self.readyToken] {
                        phase = .ready
                        out.becameReady = true
                    }
                case .ready:
                    guard reply.answersClientLine else { continue }
                    if let fenceID = fenceID(of: reply) {
                        out.completions += closeThroughFence(fenceID, number: reply.number)
                    } else if let done = answerOldest(with: reply) {
                        out.completions.append(done)
                    }
                }
            }
        }
        return out
    }

    /// `reply` answers the oldest line still waiting for one: completes it (an
    /// unfenced line is then done; a fenced one waits for its fence). Nil when nothing
    /// waits, or when the oldest line already has its reply and waits for its fence:
    /// then `reply` is a further block of that line (a command its `if-shell` ran).
    private mutating func answerOldest(with reply: TmuxControlReply) -> TmuxControlCompletion? {
        guard let oldest = inFlight.first, !oldest.answered else { return nil }
        if oldest.fenced {
            inFlight[0].answered = true
        } else {
            inFlight.removeFirst()
        }
        return TmuxControlCompletion(id: oldest.id, command: oldest.command, reply: reply)
    }

    /// The command id a fence block names, when `reply` is one: a successful block
    /// whose only line is `fenceTokenPrefix` and a number.
    private func fenceID(of reply: TmuxControlReply) -> Int? {
        guard !reply.isError, reply.lines.count == 1,
              reply.lines[0].hasPrefix(Self.fenceTokenPrefix) else { return nil }
        return Int(reply.lines[0].dropFirst(Self.fenceTokenPrefix.count))
    }

    /// The fence of line `id` arrived: that line, and any older one, is over. A line
    /// that never got a reply of its own is completed with an empty error reply, so
    /// every command completes exactly once. A fence for no line in flight changes
    /// nothing.
    private mutating func closeThroughFence(_ id: Int, number: Int) -> [TmuxControlCompletion] {
        guard inFlight.contains(where: { $0.id == id }) else { return [] }
        var completions: [TmuxControlCompletion] = []
        while let first = inFlight.first {
            inFlight.removeFirst()
            if !first.answered {
                let lost = TmuxControlReply(number: number, isError: true, lines: [])
                completions.append(TmuxControlCompletion(id: first.id, command: first.command, reply: lost))
            }
            if first.id == id { break }
        }
        return completions
    }
}
