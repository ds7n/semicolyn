// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import SemicolynKit
import SemicolynSSHCoreFFI

/// One gesture's tmux work: the commands, built once the app's session name is known
/// (`TmuxAction.controlCommand(session:)`), and an optional handler for the LAST
/// command's reply (the tap's layout query).
struct TmuxControlRequest {
    /// For the logs: what the gesture was (`zoom`, `tapPane`, ...). Never user text.
    let label: String
    let commands: @MainActor (_ session: String) -> [String]
    var reply: (@MainActor (TmuxControlReply) -> Void)? = nil
}

/// The `tmux -C` control client every tmux gesture runs through: on its own SSH exec
/// channel (no PTY) beside the screen (Mosh, or the SSH shell), attached to the base
/// session `S` with `no-output,ignore-size` (it never receives pane output and never
/// constrains the window size), addressing the app's own grouped session `M`
/// explicitly, so commands move the phone's view only.
///
/// Lives as long as the tmux session on screen; the SSH channel under it comes and
/// goes (`start` / `stop`: backgrounding, network changes). Gestures made while it is
/// not ready are held (`TmuxGestureHold`) and run once it is, or dropped after the
/// hold with `onDropped`.
@MainActor
final class TmuxControlChannel {
    let baseSession: String
    /// The app's grouped session; nil until known (from the launch nonce, or
    /// discovered with `list-sessions` after a cold resume).
    private(set) var mobileSession: String?
    private var client = TmuxControlClient()
    private var session: ShellSession?
    private let sink = ControlSink()
    private var startedAt: TimeInterval = 0
    private var sentAt: [Int: TimeInterval] = [:]
    private var replies: [Int: @MainActor (TmuxControlReply) -> Void] = [:]
    private var mobileSessionID: String?
    private var discoveryID: Int?
    private var sessionIDQueryID: Int?
    private var sessionIDRetries = 0
    private var hold = TmuxGestureHold<TmuxControlRequest>()
    private var holdTimer: Task<Void, Never>?
    /// Why `start` ran (`connect`, `foreground`, `cold`, `reconnect`), for the logs.
    private var origin = ""

    /// Gestures dropped after waiting the whole hold (the count); the owner shows a
    /// "reconnecting" notice.
    var onDropped: ((Int) -> Void)?
    /// The SSH channel closed on its own (not `stop`), or failed to open; the owner
    /// may reconnect.
    var onClosed: (() -> Void)?
    /// The channel reached ready (the app session answered).
    var onReady: (() -> Void)?

    /// Ready for commands: the app session is known and answered.
    var isReady: Bool { client.phase == .ready && mobileSession != nil && mobileSessionID != nil }
    /// An SSH channel is open or being opened (ready or not).
    private(set) var isRunning = false

    init(baseSession: String, mobileSession: String?) {
        self.baseSession = baseSession
        self.mobileSession = mobileSession
    }

    private static func now() -> TimeInterval { ProcessInfo.processInfo.systemUptime }

    private static func ms(_ since: TimeInterval) -> Int { Int((now() - since) * 1000) }

    /// The app session's name changed (a new launch); takes effect at the next `start`.
    func setMobileSession(_ name: String?) {
        mobileSession = name
    }

    /// Marks a channel as being opened (before the SSH sign-in of a fresh connection),
    /// so a second reconnect is not started meanwhile. `failedToStart` undoes it.
    func noteStarting() { isRunning = true }

    /// The fresh connection under a `noteStarting` failed; the owner may retry.
    func failedToStart() {
        isRunning = false
    }

    /// Opens the control channel on `conn` (authenticated). `since` is the instant
    /// the measured interval starts (the foreground edge on a resume).
    func start(conn: Connection, origin: String, since: TimeInterval) async {
        closeChannel()
        self.origin = origin
        startedAt = since
        sessionIDRetries = 0
        isRunning = true
        sink.onBytes = { [weak self] bytes in self?.handle(bytes) }
        sink.onExit = { [weak self] exit in self?.handleClosed(exit) }
        let command = "tmux -C attach -f no-output,ignore-size -t =\(baseSession)"
        do {
            let opened = try await conn.openExecRaw(command: command, output: sink)
            session = opened
            DebugLog.shared.log(.tmux, "ctl:open origin=\(origin) ms=\(Self.ms(since))")
            write(client.channelOpened())
        } catch {
            isRunning = false
            DebugLog.shared.log(.tmux, "ctl:open FAILED origin=\(origin) error=\(logServerText(String(describing: error)))")
            onClosed?()
        }
    }

    /// Closes the channel (backgrounding); held gestures stay held.
    func stop(reason: String) {
        DebugLog.shared.log(.tmux, "ctl:stop reason=\(reason) phase=\(client.phase)")
        closeChannel()
        isRunning = false
    }

    /// Ends the channel for good (teardown): nothing held survives.
    func end() {
        stop(reason: "teardown")
        holdTimer?.cancel(); holdTimer = nil
        hold.clear()
        onDropped = nil
        onClosed = nil
        onReady = nil
    }

    /// Runs `request` now if ready, else holds it.
    func perform(_ request: TmuxControlRequest) {
        if isReady, let mobileSession {
            dispatch(request, session: mobileSession)
            return
        }
        let dropped = hold.hold(request, at: Self.now())
        DebugLog.shared.log(.tmux, "ctl:hold \(request.label) held=\(hold.count) running=\(isRunning) phase=\(client.phase)")
        if dropped > 0 { onDropped?(dropped) }
        armHoldTimer()
    }

    private func dispatch(_ request: TmuxControlRequest, session: String) {
        let commands = request.commands(session)
        var last: Int?
        for command in commands { last = send(command) }
        if let last, let reply = request.reply { replies[last] = reply }
        DebugLog.shared.log(.tmux, "ctl:gesture \(request.label) commands=\(commands.count) sent=\(last != nil)")
    }

    private func armHoldTimer() {
        guard holdTimer == nil else { return }
        let wait = UInt64(TmuxGestureHold<TmuxControlRequest>.holdSeconds * 1_000_000_000) + 50_000_000
        holdTimer = Task { [weak self] in
            try? await Task.sleep(nanoseconds: wait)
            guard let self, !Task.isCancelled else { return }
            self.holdTimer = nil
            let dropped = self.hold.expire(at: Self.now())
            if dropped > 0 {
                DebugLog.shared.log(.tmux, "ctl:hold expired dropped=\(dropped)")
                self.onDropped?(dropped)
            }
            if self.hold.count > 0 { self.armHoldTimer() }
        }
    }

    private func releaseHeld() {
        guard let mobileSession else { return }
        let ready = hold.release(at: Self.now())
        holdTimer?.cancel(); holdTimer = nil
        if !ready.isEmpty { DebugLog.shared.log(.tmux, "ctl:hold released=\(ready.count)") }
        for request in ready { dispatch(request, session: mobileSession) }
    }

    @discardableResult
    private func send(_ command: String) -> Int? {
        switch client.send(command) {
        case .success(let sent):
            sentAt[sent.id] = Self.now()
            write(sent.line)
            return sent.id
        case .failure(let error):
            DebugLog.shared.log(.tmux, "ctl:send refused \(error) command=\(command.split(separator: " ").first ?? "")")
            return nil
        }
    }

    private func write(_ line: String) {
        guard let session else { return }
        let data = Data(line.utf8)
        Task { try? await session.write(data: data) }
    }

    private func closeChannel() {
        client.channelClosed()
        sink.onBytes = nil
        sink.onExit = nil
        mobileSessionID = nil
        discoveryID = nil
        sessionIDQueryID = nil
        sentAt = [:]
        replies = [:]
        if let session { Task { try? await session.close() } }
        session = nil
    }

    private func handle(_ bytes: [UInt8]) {
        let out = client.feed(bytes)
        if out.becameReady { onProbeAnswered() }
        for done in out.completions { complete(done) }
        for note in out.notifications { notify(note) }
    }

    private func onProbeAnswered() {
        DebugLog.shared.log(.tmux, decisionLine(
            "ctl:probe", inputs: [("origin", origin)],
            outputs: [("ms", "\(Self.ms(startedAt))"), ("mobileKnown", "\(mobileSession != nil)")],
            reason: nil))
        if mobileSession == nil {
            discoveryID = send("list-sessions -F \"#{session_name} #{session_attached}\"")
        } else {
            querySessionID()
        }
    }

    /// The launch may not have created the app session yet when the probe answers:
    /// retry briefly, then fall back to discovery.
    private func retrySessionIDQuery() {
        sessionIDRetries += 1
        DebugLog.shared.log(.tmux, "ctl:sessionID missing retry=\(sessionIDRetries)")
        if sessionIDRetries > 20 {
            DebugLog.shared.log(.tmux, "ctl:sessionID gave up")
            return
        }
        if sessionIDRetries > 10 {
            mobileSession = nil
            discoveryID = send("list-sessions -F \"#{session_name} #{session_attached}\"")
            return
        }
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 300_000_000)
            self?.querySessionID()
        }
    }

    private func querySessionID() {
        guard let mobileSession, client.phase == .ready else { return }
        sessionIDQueryID = send("display-message -p -t =\(mobileSession): \"#{session_id}\"")
    }

    private func complete(_ done: TmuxControlCompletion) {
        let ms = sentAt.removeValue(forKey: done.id).map(Self.ms) ?? -1
        DebugLog.shared.log(.tmux, "ctl:cmd \(done.command.split(separator: " ").first ?? "") ms=\(ms) error=\(done.reply.isError)")
        if let reply = replies.removeValue(forKey: done.id) {
            reply(done.reply)
        } else if done.id == discoveryID {
            discoveryID = nil
            mobileSession = attachedMobileSession(in: done.reply.lines, base: baseSession)
            DebugLog.shared.log(.tmux, "ctl:discover found=\(mobileSession != nil) candidates=\(done.reply.lines.count)")
            querySessionID()
        } else if done.id == sessionIDQueryID {
            sessionIDQueryID = nil
            if done.reply.isError {
                retrySessionIDQuery()
                return
            }
            mobileSessionID = done.reply.lines.first
            DebugLog.shared.log(.tmux, decisionLine(
                "ctl:ready", inputs: [("origin", origin)],
                outputs: [("ms", "\(Self.ms(startedAt))"), ("ready", "\(isReady)")],
                reason: nil))
            guard isReady else { return }
            onReady?()
            releaseHeld()
        }
    }

    private func notify(_ note: TmuxNotification) {
        if case .exit(let reason) = note {
            DebugLog.shared.log(.tmux, "ctl:exit reason=\(logServerText(reason ?? "none"))")
        }
    }

    private func handleClosed(_ exit: ShellExit) {
        DebugLog.shared.log(.tmux, "ctl:closed status=\(exit.exitStatus.map { "\($0)" } ?? "none") error=\(exit.error.map(logServerText) ?? "none")")
        closeChannel()
        isRunning = false
        onClosed?()
    }
}

/// Hops the Rust pump's callbacks to the main actor in order (the
/// `TerminalShellOutput` pattern).
@MainActor
private final class ControlSink: ShellOutput {
    var onBytes: (([UInt8]) -> Void)?
    var onExit: ((ShellExit) -> Void)?

    nonisolated func onOutput(data: Data) {
        let bytes = [UInt8](data)
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated { self?.onBytes?(bytes) }
        }
    }

    nonisolated func onClosed(exit: ShellExit) {
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated { self?.onExit?(exit) }
        }
    }
}
