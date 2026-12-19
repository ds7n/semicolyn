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
/// ignored. After it, replies match sent commands in order (tmux answers one
/// client's commands in the order it received them).
public struct TmuxControlClient: Sendable {
    /// The probe's echo token.
    public static let readyToken = "semicolyn-ctl-ready"

    public private(set) var phase: TmuxControlPhase = .disconnected
    private var parser = TmuxControlParser()
    private var inFlight: [(id: Int, command: String)] = []
    private var nextID = 1

    public init() {}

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
    /// line to write. Fails fast unless `.ready`, so a gesture never waits on a
    /// dead connection.
    public mutating func send(_ command: String) -> Result<(id: Int, line: String), TmuxControlSendError> {
        guard phase == .ready else { return .failure(.notReady) }
        let id = nextID
        nextID += 1
        inFlight.append((id, command))
        return .success((id, command + "\n"))
    }

    /// Feeds bytes read from the channel.
    public mutating func feed(_ bytes: [UInt8]) -> TmuxControlOutput {
        var out = TmuxControlOutput()
        for event in parser.feed(bytes) {
            switch event {
            case .overflow:
                continue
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
                    guard !inFlight.isEmpty else { continue }
                    let sent = inFlight.removeFirst()
                    out.completions.append(TmuxControlCompletion(id: sent.id, command: sent.command, reply: reply))
                }
            }
        }
        return out
    }
}

/// A one-step window switch sent over the control channel.
public enum TmuxWindowStep: Equatable, Sendable {
    case next
    case previous

    /// The step for a swipe delta: non-negative moves forward.
    public init(delta: Int) {
        self = delta >= 0 ? .next : .previous
    }

    /// The tmux command that takes this step in `session`, targeted exactly (`=`)
    /// so a session whose name is a prefix of another is never hit by mistake.
    public func command(session: String) -> String {
        (self == .next ? "next-window" : "previous-window") + " -t =\(session)"
    }
}
