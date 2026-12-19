// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import SemicolynKit
import SemicolynSSHCoreFFI

/// SPIKE (Settings > Diagnostics > "Experimental: tmux control channel"): a
/// `tmux -C` control client on its own SSH exec channel (no PTY), beside the Mosh
/// screen. It attaches to the base session `S` with `no-output,ignore-size` (never
/// receives pane output, never constrains window size) and addresses the app's own
/// grouped session `M` explicitly, so commands move the phone's view only.
///
/// Measures what the spike is for: `ctl:ready` (ms from `start` to ready),
/// `ctl:cmd` (ms per command), `ctl:switch` (ms from a window command to tmux's
/// `%session-window-changed` for `M`), `ctl:clients` (attached clients' sizes).
@MainActor
final class TmuxControlChannel {
    /// UserDefaults key of the experiment gate (default off).
    static let gateKey = "semicolyn.experimental.tmuxControlChannel"

    /// Whether the experiment is switched on.
    static var isEnabled: Bool { UserDefaults.standard.bool(forKey: gateKey) }

    private let baseSession: String
    /// The app's grouped session; nil until known (from the launch nonce, or
    /// discovered with `list-sessions` after a cold resume).
    private(set) var mobileSession: String?
    private var client = TmuxControlClient()
    private var session: ShellSession?
    private let sink = ControlSink()
    private var startedAt: TimeInterval = 0
    private var sentAt: [Int: TimeInterval] = [:]
    private var lastSwitchAt: TimeInterval?
    private var mobileSessionID: String?
    private var discoveryID: Int?
    private var clientsID: Int?
    private var sessionIDQueryID: Int?
    private var sessionIDRetries = 0
    /// Why `start` ran (`connect`, `foreground`, `cold`), for the logs.
    private var origin = ""

    /// Ready for commands: the probe answered and the app session is known.
    var isReady: Bool { client.phase == .ready && mobileSession != nil }

    init(baseSession: String, mobileSession: String?) {
        self.baseSession = baseSession
        self.mobileSession = mobileSession
    }

    private static func now() -> TimeInterval { ProcessInfo.processInfo.systemUptime }

    private static func ms(_ since: TimeInterval) -> Int { Int((now() - since) * 1000) }

    /// Opens the control channel on `conn` (authenticated). `since` is the instant
    /// the measured interval starts (the foreground edge on a resume).
    func start(conn: Connection, origin: String, since: TimeInterval) async {
        self.origin = origin
        startedAt = since
        sink.onBytes = { [weak self] bytes in self?.handle(bytes) }
        sink.onExit = { [weak self] exit in self?.handleClosed(exit) }
        let command = "tmux -C attach -t =\(baseSession) \\; refresh-client -f no-output,ignore-size"
        do {
            let opened = try await conn.openExecRaw(command: command, output: sink)
            session = opened
            DebugLog.shared.log(.tmux, "ctl:open origin=\(origin) ms=\(Self.ms(since))")
            write(client.channelOpened())
        } catch {
            DebugLog.shared.log(.tmux, "ctl:open FAILED origin=\(origin) error=\(logServerText(String(describing: error)))")
        }
    }

    /// Closes the channel (backgrounding, teardown).
    func stop(reason: String) {
        DebugLog.shared.log(.tmux, "ctl:stop reason=\(reason) phase=\(client.phase)")
        client.channelClosed()
        sink.onBytes = nil
        sink.onExit = nil
        if let session { Task { try? await session.close() } }
        session = nil
    }

    /// Sends a window switch to the app session. Returns false when not ready, so
    /// the caller uses the in-band path.
    func switchWindow(next: Bool) -> Bool {
        guard let mobileSession else { return false }
        let command = (next ? "next-window" : "previous-window") + " -t =\(mobileSession)"
        guard send(command) != nil else { return false }
        lastSwitchAt = Self.now()
        return true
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
        clientsID = send("list-clients -F \"#{client_session} #{client_width}x#{client_height} #{client_flags}\"")
        if mobileSession == nil {
            discoveryID = send("list-sessions -F \"#{session_name} #{session_attached}\"")
        } else {
            querySessionID()
        }
    }

    /// The direct launch may not have created the app session yet when the probe
    /// answers: retry briefly, then fall back to discovery (the in-band fallback
    /// names the session after its PID, not the nonce).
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
        guard let mobileSession else { return }
        sessionIDQueryID = send("display-message -p -t =\(mobileSession): \"#{session_id}\"")
    }

    private func complete(_ done: TmuxControlCompletion) {
        let ms = sentAt.removeValue(forKey: done.id).map(Self.ms) ?? -1
        DebugLog.shared.log(.tmux, "ctl:cmd \(done.command.split(separator: " ").first ?? "") ms=\(ms) error=\(done.reply.isError)")
        if done.id == clientsID {
            clientsID = nil
            DebugLog.shared.log(.tmux, "ctl:clients \(done.reply.lines.joined(separator: " | "))")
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
                outputs: [("ms", "\(Self.ms(startedAt))"), ("ready", "\(isReady && mobileSessionID != nil)")],
                reason: nil))
        }
    }

    private func notify(_ note: TmuxNotification) {
        switch note {
        case .sessionWindowChanged(let sessionID, _):
            if sessionID == mobileSessionID, let at = lastSwitchAt {
                DebugLog.shared.log(.tmux, "ctl:switch ms=\(Self.ms(at))")
                lastSwitchAt = nil
            }
        case .exit(let reason):
            DebugLog.shared.log(.tmux, "ctl:exit reason=\(logServerText(reason ?? "none"))")
        default:
            break
        }
    }

    private func handleClosed(_ exit: ShellExit) {
        DebugLog.shared.log(.tmux, "ctl:closed status=\(exit.exitStatus.map { "\($0)" } ?? "none") error=\(exit.error.map(logServerText) ?? "none")")
        client.channelClosed()
        session = nil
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
