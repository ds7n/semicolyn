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
///
/// Every `start` opens a new channel instance with its own output sink, writer and
/// `generation`; `stop`, a loss or the next `start` advance the generation, so output,
/// a close, a timer or an `openExecRaw` result from an earlier instance is ignored (and
/// a channel that opens after it was stopped is closed at once). The instance is lost
/// (`onClosed`) when its exec ends, when it is not ready `TmuxControlDeadlines.readySeconds`
/// after `start`, or when a command waits `TmuxControlDeadlines.replySeconds` for its
/// reply.
@MainActor
final class TmuxControlChannel {
    let baseSession: String
    /// The app's grouped session; nil until known (from the launch nonce, or
    /// discovered with `list-sessions` after a cold resume).
    private(set) var mobileSession: String?
    private var client = TmuxControlClient()
    private var session: ShellSession?
    /// The current instance's sink, writer and write gate (nil while none is open).
    private var sink: ControlSink?
    private var writer: SerialByteWriter?
    private var writeSink: ControlWriteSink?
    /// Advanced whenever the current channel instance ends (see the type's doc).
    private var generation: UInt64 = 0
    private var startedAt: TimeInterval = 0
    private var sentAt: [Int: TimeInterval] = [:]
    private var replies: [Int: @MainActor (TmuxControlReply) -> Void] = [:]
    private var mobileSessionID: String?
    private var discoveryID: Int?
    private var sessionIDQueryID: Int?
    private var sessionIDRetries = 0
    /// The start of this instance's stdout until it is ready, so a close before ready
    /// can tell an old tmux's usage error (3.0 and 3.1 print it to stdout) from other
    /// failures (`tmuxControlAttachUnsupported`).
    private var preReadyOutput = BoundedByteCapture(limit: tmuxControlPreReadyCaptureBytes)
    private var sessionIDRetry: Task<Void, Never>?
    private var readyTimer: Task<Void, Never>?
    private var replyTimer: Task<Void, Never>?
    private var hold = TmuxGestureHold<TmuxControlRequest>()
    private var holdTimer: Task<Void, Never>?
    /// Why `start` ran (`connect`, `foreground`, `cold`, `reconnect`), for the logs.
    private var origin = ""

    /// Gestures dropped after waiting the whole hold, or sent but never answered (the
    /// count); the owner shows a "reconnecting" notice.
    var onDropped: ((Int) -> Void)?
    /// The channel was lost on its own (not `stop`), or failed to open; the owner
    /// decides whether to reconnect (`TmuxControlRestartPolicy`).
    var onClosed: ((TmuxControlLoss) -> Void)?
    /// The channel reached ready (the app session answered).
    var onReady: (() -> Void)?

    /// Ready for commands: the app session is known and answered.
    var isReady: Bool { client.phase == .ready && mobileSession != nil && mobileSessionID != nil }
    /// An SSH channel is open or being opened (ready or not).
    private(set) var isRunning = false

    /// `mobileSession` is kept only when it is an app session name
    /// (`isValidTmuxMobileSessionName`); anything else is treated as unknown, and found
    /// again by discovery, so no unchecked name is ever put into a command.
    init(baseSession: String, mobileSession: String?) {
        self.baseSession = baseSession
        self.mobileSession = mobileSession.flatMap { isValidTmuxMobileSessionName($0) ? $0 : nil }
    }

    private static func now() -> TimeInterval { ProcessInfo.processInfo.systemUptime }

    private static func ms(_ since: TimeInterval) -> Int { Int((now() - since) * 1000) }

    /// The app session's name changed (a new launch); takes effect at the next `start`.
    /// Checked like `init`'s.
    func setMobileSession(_ name: String?) {
        mobileSession = name.flatMap { isValidTmuxMobileSessionName($0) ? $0 : nil }
    }

    /// Marks a channel as being opened (before the SSH sign-in of a fresh connection),
    /// so a second reconnect is not started meanwhile. `failedToStart` undoes it.
    func noteStarting() { isRunning = true }

    /// The fresh connection under a `noteStarting` failed; the owner may retry.
    func failedToStart() {
        isRunning = false
    }

    /// Opens the control channel on `conn` (authenticated). `since` is the instant
    /// the measured interval starts (the foreground edge on a resume). A channel
    /// already open, or still opening, is closed first.
    func start(conn: Connection, origin: String, since: TimeInterval) async {
        closeChannel()
        let instance = generation
        self.origin = origin
        startedAt = since
        sessionIDRetries = 0
        preReadyOutput = BoundedByteCapture(limit: tmuxControlPreReadyCaptureBytes)
        isRunning = true
        let sink = ControlSink()
        sink.onBytes = { [weak self] bytes in self?.handle(bytes, instance: instance) }
        sink.onExit = { [weak self] exit in self?.handleClosed(exit, instance: instance) }
        self.sink = sink
        armReadyTimer(instance: instance)
        let command = "tmux -C attach -f no-output,ignore-size -t =\(baseSession)"
        do {
            let opened = try await conn.openExecRaw(command: command, output: sink)
            guard instance == generation else {
                // Stopped, lost or restarted while the channel opened: nobody wants it.
                DebugLog.shared.log(.tmux, "ctl:open stale origin=\(origin) → closed")
                Task { try? await opened.close() }
                return
            }
            session = opened
            let gate = ControlWriteSink(session: opened)
            writeSink = gate
            writer = SerialByteWriter(sink: gate, onError: { error in
                let text = String(describing: error)
                Task { @MainActor in
                    DebugLog.shared.log(.tmux, "ctl:write FAILED error=\(logServerText(text))")
                }
            })
            DebugLog.shared.log(.tmux, "ctl:open origin=\(origin) ms=\(Self.ms(since))")
            write(client.channelOpened())
        } catch {
            guard instance == generation else { return }
            DebugLog.shared.log(.tmux, "ctl:open FAILED origin=\(origin) error=\(logServerText(String(describing: error)))")
            lose(.openFailed)
        }
    }

    /// Closes the channel (backgrounding, a new network path); held gestures stay held.
    func stop(reason: String) {
        DebugLog.shared.log(.tmux, "ctl:stop reason=\(reason) phase=\(client.phase)")
        closeChannel()
        isRunning = false
    }

    /// Ends the channel for good (teardown): nothing held survives.
    func end() {
        stop(reason: "teardown")
        dropHeld()
        onDropped = nil
        onClosed = nil
        onReady = nil
    }

    /// Drops every held gesture with no notice (the owner has said gestures are
    /// unavailable, or the session is over).
    func dropHeld() {
        holdTimer?.cancel(); holdTimer = nil
        let dropped = hold.clear()
        if dropped > 0 { DebugLog.shared.log(.tmux, "ctl:hold cleared dropped=\(dropped)") }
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
            armReplyTimer()
            return sent.id
        case .failure(let error):
            DebugLog.shared.log(.tmux, "ctl:send refused \(error) command=\(command.split(separator: " ").first ?? "")")
            return nil
        }
    }

    /// Queues `line` on this instance's writer: written in order, one at a time, and
    /// never after the instance closed (`ControlWriteSink`).
    private func write(_ line: String) {
        writer?.enqueue(Array(line.utf8))
    }

    /// Ends the current channel instance (see the type's doc). Unanswered commands are
    /// dropped with it, never replayed.
    private func closeChannel() {
        generation &+= 1
        client.channelClosed()
        sink?.onBytes = nil
        sink?.onExit = nil
        sink = nil
        readyTimer?.cancel(); readyTimer = nil
        replyTimer?.cancel(); replyTimer = nil
        sessionIDRetry?.cancel(); sessionIDRetry = nil
        mobileSessionID = nil
        discoveryID = nil
        sessionIDQueryID = nil
        sentAt = [:]
        replies = [:]
        writeSink?.close()
        writeSink = nil
        writer?.finish()
        writer = nil
        if let session { Task { try? await session.close() } }
        session = nil
    }

    /// The current instance is lost: close it and tell the owner why.
    private func lose(_ loss: TmuxControlLoss) {
        closeChannel()
        isRunning = false
        onClosed?(loss)
    }

    /// Loses the instance unless it is ready `TmuxControlDeadlines.readySeconds` after
    /// `start`.
    private func armReadyTimer(instance: UInt64) {
        readyTimer?.cancel()
        let wait = UInt64(TmuxControlDeadlines.readySeconds * 1_000_000_000)
        readyTimer = Task { [weak self] in
            try? await Task.sleep(nanoseconds: wait)
            guard let self, !Task.isCancelled, self.generation == instance, !self.isReady else { return }
            self.readyTimer = nil
            DebugLog.shared.log(.tmux, decisionLine(
                "ctl:readyTimeout", inputs: [("origin", self.origin)],
                outputs: [("phase", "\(self.client.phase)"), ("mobileKnown", "\(self.mobileSession != nil)"),
                          ("sessionIDRetries", "\(self.sessionIDRetries)")],
                reason: "not ready \(Int(TmuxControlDeadlines.readySeconds))s after start"))
            self.lose(.readyTimeout)
        }
    }

    /// Watches the oldest unanswered command; one timer at a time.
    private func armReplyTimer() {
        guard replyTimer == nil else { return }
        let instance = generation
        replyTimer = Task { [weak self] in
            var wait = TmuxControlDeadlines.replySeconds
            while true {
                try? await Task.sleep(nanoseconds: UInt64(max(0, wait) * 1_000_000_000))
                guard let self, !Task.isCancelled, self.generation == instance else { return }
                switch tmuxControlReplyCheck(oldestSentAt: self.sentAt.values.min(), now: Self.now()) {
                case .idle:
                    self.replyTimer = nil
                    return
                case .wait(let seconds):
                    wait = seconds
                case .overdue:
                    self.replyTimer = nil
                    let unanswered = self.sentAt.count
                    // Gestures only: the app's own session queries are no one's to retry.
                    let gestures = self.sentAt.keys.filter {
                        $0 != self.discoveryID && $0 != self.sessionIDQueryID
                    }.count
                    DebugLog.shared.log(.tmux, "ctl:reply timeout unanswered=\(unanswered) gestures=\(gestures) origin=\(self.origin)")
                    // Say so first: the owner's answer to the loss (a give-up notice)
                    // must be the last word.
                    if gestures > 0 { self.onDropped?(gestures) }
                    self.lose(.replyTimeout)
                    return
                }
            }
        }
    }

    private func handle(_ bytes: [UInt8], instance: UInt64) {
        guard instance == generation else { return }
        if !isReady { preReadyOutput.append(bytes) }
        let out = client.feed(bytes)
        if out.becameReady { onProbeAnswered() }
        for done in out.completions {
            // A completion can end this instance (discovery found no app session).
            guard instance == generation else { return }
            complete(done)
        }
        guard instance == generation else { return }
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
    /// ask again shortly, until the ready deadline. A known name is never swapped for
    /// a discovered one (that could be another device's app session).
    private func retrySessionIDQuery() {
        sessionIDRetries += 1
        DebugLog.shared.log(.tmux, "ctl:sessionID missing retry=\(sessionIDRetries)")
        let instance = generation
        sessionIDRetry = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 300_000_000)
            guard let self, !Task.isCancelled, self.generation == instance else { return }
            self.sessionIDRetry = nil
            self.querySessionID()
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
            guard mobileSession != nil else {
                // None attached, or several (another device): no session is safe to drive.
                lose(.appSessionUnknown)
                return
            }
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
            readyTimer?.cancel(); readyTimer = nil
            onReady?()
            releaseHeld()
        }
    }

    private func notify(_ note: TmuxNotification) {
        if case .exit(let reason) = note {
            DebugLog.shared.log(.tmux, "ctl:exit reason=\(logServerText(reason ?? "none"))")
        }
    }

    private func handleClosed(_ exit: ShellExit, instance: UInt64) {
        guard instance == generation else {
            DebugLog.shared.log(.tmux, "ctl:closed from an earlier channel → ignored")
            return
        }
        DebugLog.shared.log(.tmux, "ctl:closed status=\(exit.exitStatus.map { "\($0)" } ?? "none") error=\(exit.error.map(logServerText) ?? "none") stderr=\(exit.stderrTail.map(logServerText) ?? "none")")
        let output = isReady ? nil : String(decoding: preReadyOutput.bytes, as: UTF8.self)
        if let output, !output.isEmpty {
            DebugLog.shared.log(.tmux, "ctl:closed before ready stdout=\(logServerText(output))")
        }
        lose(.closed(exitStatus: exit.exitStatus, stderrTail: exit.stderrTail, preReadyOutput: output))
    }
}

/// Hops the Rust pump's callbacks to the main actor in order (the
/// `TerminalShellOutput` pattern). One per channel instance.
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

/// The control channel's write path for one instance (`SerialByteWriter`'s sink):
/// writes go out in order, and once `close` runs nothing more is written, so a command
/// still queued when the instance ends is dropped, never written late.
private final class ControlWriteSink: AsyncByteSink, @unchecked Sendable {
    private let session: ShellSession
    private let lock = NSLock()
    private var closed = false

    init(session: ShellSession) {
        self.session = session
    }

    /// No further write leaves this sink.
    func close() {
        lock.withLock { closed = true }
    }

    func send(_ bytes: [UInt8]) async throws {
        guard !lock.withLock({ closed }) else { return }
        try await session.write(data: Data(bytes))
    }
}
