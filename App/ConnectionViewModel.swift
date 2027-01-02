// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import Combine
import SwiftUI
import SwiftTerm
import UIKit
import SemicolynKit
import SemicolynSSHCoreFFI

/// Byte floor that separates mosh's ~13B restore-time terminal-open sequence from the
/// real full-screen repaint our forced Ctrl-^ Ctrl-L provokes, for the state-resume
/// liveness check (see `ConnectionViewModel.onOutput`). On restore mosh emits only the
/// terminal-open sequence (a couple dozen bytes) up front; a live server's forced
/// repaint is larger even for a bare shell prompt (cursor positioning + the prompt
/// string + SGR easily exceed this). 64 bytes is comfortably above the open sequence
/// and below any real repaint. Fails SAFE: a dead/unreachable server produces no
/// repaint, so cumulative output never crosses the floor and the watchdog does a
/// harmless fresh reconnect rather than a false "alive".
private let moshStateResumeLivenessFloorBytes = 64

/// A modal the session presents in response to a hardware-keyboard Cmd-shortcut
/// (Phase 4e). The VM publishes the intent; `SessionView` shows the sheet.
enum SessionSheet: Identifiable {
    case settings, launcher, tips, hostPicker
    /// Confirm-and-connect prompt for a tapped ssh:// link (Phase-3c seam).
    case quickConnect(SSHConnectTarget)
    var id: String {
        switch self {
        case .settings: return "settings"
        case .launcher: return "launcher"
        case .tips: return "tips"
        case .hostPicker: return "hostPicker"
        case let .quickConnect(t): return "quickConnect:\(t.user ?? "")@\(t.host):\(t.port ?? 22)"
        }
    }
}

/// Drives the one MVP flow: connect → password auth → probe tmux → launch plain
/// tmux or degrade to a raw-PTY shell.
/// Retains the live `Connection`, `ShellSession`, and optionally `PlainTmuxController`.
@MainActor
final class ConnectionViewModel: ObservableObject, PredictorPurgeable {
    enum State: Equatable {
        case idle
        case connecting
        case shell
        case failed(String)
    }

    @Published var state: State = .idle {
        didSet {
            // Bump the connection epoch on every ENTRY into `.shell` (from any other
            // state), so SessionView's `.id(connectionEpoch)` forces a FRESH mount of
            // the terminal view per connection. Without this, a reattach (disconnect ->
            // .idle -> reattach -> .shell) reuses the existing TerminalScreen: SwiftUI
            // calls updateUIView, not makeUIView, so `output.onBytes` (set ONLY in
            // makeUIView) is never re-attached after teardown nil'd it, and Mosh frames
            // pile unrendered in PendingOutputBuffer = blank/frozen reconnect (device bug
            // 2026-09-06/07). A fresh mount re-attaches the sink and flushes the buffer.
            if state == .shell, oldValue != .shell {
                connectionEpoch &+= 1
                DebugLog.shared.log(.lifecycle, "connectionEpoch -> \(connectionEpoch) (fresh terminal mount)")
                startLinkMonitoring()
            }
            // A failed/ended connection must never stay hidden behind the connecting
            // overlay. (`.connecting` is NOT an end: Mosh's onFirstFrame can fire, and
            // raise the overlay, synchronously inside `sess.start()` before `.shell`.)
            switch state {
            case .idle, .failed:
                evaluateConnectReveal(sessionEnded: true)
                stopLinkMonitoring()
            case .connecting, .shell: break
            }
        }
    }
    /// Increments on every entry into `.shell` (see `state.didSet`). Drives
    /// SessionView's `.id()` so each connection/reattach remounts the terminal view,
    /// guaranteeing `makeUIView` re-attaches the render sink. Published so the `.id()`
    /// re-evaluates.
    @Published private(set) var connectionEpoch: Int = 0
    @Published var pendingPrompt: HostKeyPrompt?
    /// Plain-language detail for the latest connect or sign-in failure (the `.failed`
    /// message is its one-line summary). Nil when `.failed` came from anywhere else.
    @Published var connectFailure: ConnectFailure?
    /// True while the keyboard-interactive sign-in form is up (it stays up across rounds).
    @Published var keyboardInteractiveActive = false
    /// The round the form is asking for now; nil between rounds.
    @Published var keyboardInteractiveRound: KeyboardInteractiveRound?
    /// Changes with every round so the form resets its fields.
    @Published private(set) var keyboardInteractiveRoundID = 0
    /// Set by a Cmd-shortcut to ask `SessionView` to present a modal (Phase 4e).
    @Published var presentedSheet: SessionSheet?
    /// The Insert Photo picker is up.
    @Published var photoPickerPresented = false
    /// The fetched image the full-screen viewer shows; its file is deleted when it closes.
    @Published var openedImage: URL? {
        didSet { if openedImage == nil, oldValue != nil { OpenedImageFile.clear() } }
    }
    /// An image is being uploaded or fetched; one at a time.
    private var imageTransferRunning = false
    /// Non-nil when a cold Mosh resume reattach failed: the words for the "Couldn't resume"
    /// card (host, reason, button labels). The persisted record is already cleared;
    /// `resumeInMemory` holds the reattach info so the card's Try Again works.
    /// Set by `resumeColdReattach` on failure; cleared when the user leaves the card.
    @Published var resumeFailure: ResumeFailureCard?
    /// Non-nil when a raw-SSH resume record wants confirmation on launch: the words for the
    /// "Reconnect to <host>?" card. Cleared on either choice.
    @Published var resumeRawPrompt: ResumePromptCard?
    /// Held-in-memory reattach info for the failure banner's Retry (the persisted copy
    /// is cleared on failure per the spec; leaving the banner drops this). Retry rebuilds
    /// the transport from this record + its (in-memory) secret.
    private var resumeInMemory: (host: Host, record: ResumableSession, secret: Data)?
    /// Set while the card shows because a warm foreground re-home could not read this
    /// session's saved record or its host (`keepForegroundUnreadable`; nothing is
    /// deleted): the host this screen connected to, for the card's Start New Session.
    /// Try Again reads again; leaving the card drops it.
    private var resumeForegroundUnreadableHost: Host?
    /// The raw-SSH record awaiting the inline "Reconnect to <host>?" prompt, so Decline
    /// clears the correct record (a fresh VM's `sessionID` is unrelated to it).
    private var resumeRawRecord: ResumableSession?
    /// Last OSC 0/2 title received from the remote (sanitized). Phase-4 Esc-pill
    /// Live row reads this to display the current window title.
    @Published var terminalTitle: String?
    /// Show `text` as a brief notice over the session (e.g. a refused oversized clipboard
    /// copy): a banner that stays long enough to read (`noticeSeconds`) and is announced.
    /// A newer notice replaces it.
    func showNotice(_ text: String) {
        postBanner(noticeBanner(text))
    }

    // MARK: - Banners

    /// The banners over the session. All of them (link status, session ended, tmux and
    /// Mosh fallbacks, notices) go through this one stack so none draws over another;
    /// SessionView renders `bannerStack.visible`. The rules live in `BannerStack`.
    @Published private(set) var bannerStack = BannerStack()
    private var bannerTick: Task<Void, Never>?

    private static func bannerNow() -> TimeInterval { bannerClockNow() }

    /// Posts (or replaces) a banner, and tells VoiceOver about anything newly on screen.
    func postBanner(_ banner: SessionBanner) {
        bannerStack.post(banner)
        syncBanners()
    }

    /// Removes the banner with `id` (its condition is over, or the user dismissed it).
    func clearBanner(id: String) {
        guard bannerStack.remove(id: id) else { return }
        syncBanners()
    }

    /// The user dismissed (tap or swipe up) a banner. A dismissed connection-status banner
    /// stays away until the link state changes.
    func dismissBanner(id: String) {
        let wasStatus = id == BannerSlot.connectionStatus
        guard bannerStack.dismiss(id: id) else { return }   // refuses an undismissable banner
        if wasStatus { linkTracker.dismiss() }
        syncBanners()
    }

    /// Runs a banner button.
    func handleBannerAction(_ actionID: String) {
        DebugLog.shared.log(.lifecycle, "banner:action \(actionID)")
        switch actionID {
        case BannerActionID.retry, BannerActionID.reconnect: reconnect()
        // The connection-status banner's Disconnect asks first (it can end a session that
        // would have come back); the ended banner's Close has nothing left to protect.
        case BannerActionID.disconnect: confirmingDisconnect = true
        case BannerActionID.close: disconnect()
        default: break
        }
    }

    /// Brings the stack up to date: starts clocks, drops what timed out, announces what
    /// just appeared and schedules the next change.
    private func syncBanners() {
        let shown = bannerStack.advance(now: Self.bannerNow())
        for banner in shown {
            DebugLog.shared.log(.lifecycle, "banner:show \(banner.id) severity=\(banner.severity) text=\(logServerText(banner.announcement))")
            UIAccessibility.post(notification: .announcement, argument: banner.announcement)
        }
        scheduleBannerTick()
    }

    /// Wakes at the soonest deadline (an auto-dismiss, or the link going from reconnecting
    /// to lost).
    private func scheduleBannerTick() {
        bannerTick?.cancel()
        bannerTick = nil
        let now = Self.bannerNow()
        let deadlines = [bannerStack.nextDeadline, linkMonitoring ? linkTracker.nextDeadline : nil]
        guard let deadline = deadlines.compactMap({ $0 }).min() else { return }
        let delay = max(0.05, deadline - now)
        bannerTick = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, let self else { return }
            if self.linkMonitoring {
                self.linkTracker.tick(now: Self.bannerNow())
                self.refreshLinkBanner()
            }
            self.syncBanners()
        }
    }

    /// Removes every banner and forgets how the last session ended (a new connection starts clean).
    private func resetBanners() {
        bannerTick?.cancel(); bannerTick = nil
        bannerStack.removeAll()
        sessionEnd = nil
    }

    // MARK: - Connection status

    private var linkTracker = LinkStatusTracker(now: 0)
    /// When output last fed `heardFromServer` (it is throttled to once a second).
    private var lastHeardNoted: TimeInterval = 0
    private var linkWatcher: NetworkPathWatcher?
    private var linkMonitoring: Bool { linkWatcher != nil }

    /// Starts watching the network while a live session is up, feeding the
    /// connection-status banner. Idempotent.
    private func startLinkMonitoring() {
        guard linkWatcher == nil, sessionEnd == nil else { return }
        linkTracker = LinkStatusTracker(now: Self.bannerNow())
        tmuxControlNetworkPath = nil
        let watcher = NetworkPathWatcher()
        linkWatcher = watcher
        watcher.start { [weak self, weak watcher] path in
            guard let self, let watcher, self.linkWatcher === watcher else { return }
            DebugLog.shared.log(.lifecycle, "link:path satisfied=\(path.satisfied) interface=\(path.primaryInterface ?? "none")")
            self.linkTracker.pathChanged(satisfied: path.satisfied, now: Self.bannerNow())
            self.refreshLinkBanner()
            self.syncBanners()
            self.noteNetworkPathForTmuxControl(path)
        }
    }

    private func stopLinkMonitoring() {
        linkWatcher?.stop()
        linkWatcher = nil
        tmuxControlNetworkPath = nil
        clearBanner(id: BannerSlot.connectionStatus)
    }

    /// Posts or removes the connection-status banner for the tracker's current state.
    private func refreshLinkBanner() {
        let transport = activeSessionTransport(moshActive: isMoshActive)
        if let banner = linkTracker.banner(transport: transport) {
            bannerStack.post(banner)
        } else {
            bannerStack.remove(id: BannerSlot.connectionStatus)
        }
    }

    // MARK: - Session end

    /// Set when the session ended while its terminal was on screen. The terminal stays up
    /// with the last output, input is off and the keyboard is down; a banner that cannot
    /// be dismissed says why, with Reconnect and Close.
    @Published private(set) var sessionEnd: SessionEndKind?

    /// Ends the live session in place: keeps the screen, drops input, says what happened.
    private func endSession(_ kind: SessionEndKind) {
        guard sessionEnd == nil else { return }
        DebugLog.shared.log(.lifecycle, "session:ended \(kind)")
        clearResume()
        sessionEnd = kind
        stopLinkMonitoring()
        // Nothing can be written to a session that is over; sends are dropped.
        rawWriter?.finish()
        rawWriter = nil
        plainTmux = nil   // also turns tmuxOnScreen off: the pane menu has nothing to drive
        endTmuxControl()  // nothing left to drive: no reconnects, nothing held
        evaluateConnectReveal(sessionEnded: true)
        mountedTerminalView?.resignFirstResponder()
        clearBanner(id: BannerSlot.deprecatedAlgorithms)   // the weak link is gone with the session
        postBanner(sessionEndedBanner(kind))
    }

    /// An SSH shell closed. While connecting that is a failed connect; with the terminal up
    /// it is the end of the session, shown in place (a clean `exit` is not an error).
    private func handleShellExit(_ exit: ShellExit, entry: String) {
        DebugLog.shared.log(.connect, "\(entry): output.onExit status=\(exit.exitStatus.map(String.init) ?? "nil") signal=\(exit.signal ?? "nil") error=\(exit.error.map(logServerText) ?? "nil")")
        guard state == .shell else {
            clearResume()
            state = .failed(exit.error ?? "Session closed")
            return
        }
        endSession(classifySSHExit(exitStatus: exit.exitStatus, signal: exit.signal, error: exit.error))
    }
    /// Whether OSC 52 clipboard writes are permitted for the active session.
    /// Resolved from `resolveOsc52Allow` at connect time; read by the terminal views.
    private(set) var osc52Allowed: Bool = true
    /// Predictor-strip suggestion state, split into its own observable slice so a
    /// suggestion recompute invalidates only the predictor-strip views (Plan B §B1).
    let predictorVM = PredictorViewModel()
    /// Nil before a session starts. In private mode it is a non-learning engine
    /// (`learns: false`) that still suggests from the built-in dictionaries.
    private var predictor: PredictorActor?
    /// Whether `predictor:inactive` was already logged for this session.
    private var predictorMissingLogged = false
    /// The learning pause the latest tmux title asks for (privacy P-M6, see
    /// `noteTerminalTitle`). Reset at teardown; the next attach sends a fresh title.
    private var titleLearningPause: LearningPause?
    /// Whether that title still speaks for the screen (`TmuxTitleTrust`): only then does
    /// it decide the pause. Reset at teardown.
    private var titleTrust = TmuxTitleTrust()
    /// Whether the latest tmux title names an AI agent (`isAgentTitle`): its prompt is
    /// predicted as prose (`promptLine`) while `titleTrust` holds. Reset at teardown.
    private var titleIsAgent = false
    /// Watches all output for `plainTmuxEndedMarker` (the launch prints it once the app's
    /// tmux client ends), which revokes `titleTrust`. Reset at teardown.
    private var tmuxEndScanner = TmuxEndedMarkerScanner()
    /// The learning pause last sent to the current `predictor` (a new predictor starts
    /// unpaused, so this is reset whenever the predictor is replaced or dropped).
    private var appliedLearningPause: LearningPause?
    private var tracker = InputTokenTracker()
    /// Coalesces remote output for the screen-word harvest: capped at 8 KiB (newest
    /// bytes win) with at most one harvest in flight, so a big `cat` costs bounded
    /// work and memory instead of one queued Task per chunk. Main-actor only.
    private var harvestBuffer = HarvestBuffer()
    /// Bumped at teardown so a harvest still in flight from the old session does not
    /// clear the new session's in-flight mark or drain its buffer.
    private var harvestGeneration = 0
    /// Last-observed values of the tracker's monotonic secret-exclusion drop tallies,
    /// so `observePredictorInput` can log the PER-CHUNK delta (privacy-safe: counts of
    /// tokens the L3-paste / L4b-secret gates dropped, never the token text). Reset to 0
    /// whenever the tracker is reset (context/host switch), mirroring the tracker's own
    /// counter reset. Enables the `.predictor` `drop-gate` line the audit found missing.
    private var lastDropInPaste = 0
    private var lastDropAsSecret = 0
    /// Trailing-debounce so a typing burst recomputes suggestions once, not per
    /// keystroke (Plan B).
    // 0.035 < the 40ms settle-hop delay so the folded `isDue` check clears the window
    // with margin (the refresh runs inside the 40ms echo-settle hop; a 40ms window would
    // land exactly on the threshold). Trailing-debounce intent unchanged: a newer
    // keystroke within ~35ms still defers the recompute.
    private var refreshCoalescer = SuggestionRefreshCoalescer(quietWindow: 0.035)
    /// Monotonic tag assigned (in keystroke order, on the main actor) to each
    /// suggestion refresh so the async `suggest`→`surface` boundary can be aligned in
    /// the device log: if a lower `seq` surfaces AFTER a higher one, an older prefix's
    /// results landed out of order (stale-chip hazard). Diagnostic-only.
    private var predictorRefreshSeq = 0
    private var learnedStore: LearnedStore?
    /// Write-time gate keeping typed secrets out of the learned vocabulary
    /// (`observePredictorInput`). See `PasswordEntryDetector`. Lazily wires the
    /// L1 echo oracle to the active pane's rendered grid on first access.
    private lazy var passwordDetector: PasswordEntryDetector = {
        var d = PasswordEntryDetector()
        d.setOracle(echoOracle)
        return d
    }()
    /// The read-only view of the active pane's rendered grid, shared by the
    /// detector's per-keystroke settle and the commit-time row read at Enter.
    private lazy var echoOracle = SwiftTermEchoOracle(resolveActiveView: { [weak self] in
        self?.activePaneView()
    })
    /// Tokens committed on the current input line, buffered until the line commits
    /// so the whole line is learned or dropped as a unit per the detector verdict.
    private var pendingLineTokens: [CommittedToken] = []
    /// Commit-row checks of the current line's segments when Tabs split it.
    private var lineSegmentRows = SegmentedRowVerdict()
    /// Chip texts the user accepted on the current input line, passed to `record` so
    /// a tapped word graduates faster. Cleared at each line commit and line reset.
    private var acceptedThisLine: Set<String> = []
    /// Correction chips tapped on the current input line (D9), learned at its commit
    /// through the same gate as its words. Cleared wherever `acceptedThisLine` is.
    private var slipsThisLine: [SlipEvent] = []
    /// The auto-space a chip tap typed, pending retraction by the next key (smart
    /// punctuation, D1). Armed in `acceptSuggestion`; every typed chunk passes it in
    /// `sendTypedInput`; input that bypasses the keybar router disarms it.
    private var autoSpace = AutoSpaceRetraction()
    /// Bumped at every line commit and line reset, so a per-keystroke echo settle
    /// scheduled for an earlier line never folds into the next line's tally.
    private var predictorLineGeneration = 0
    /// True when this connection's Mosh session runs local-echo prediction `always`:
    /// mosh-client may then draw keystrokes the server never confirmed, so the
    /// commit-time grid read cannot prove an echo and every line is suppressed.
    private var moshPredictAlways = false

    /// Fn-layer state for the active pane. Published so the keybar re-renders the
    /// Fn slot and the F-key layer.
    @Published private(set) var fnState = FnState()
    /// True while the "Connecting to <host>..." overlay covers the mounted terminal: from
    /// the plain-tmux launch (Mosh fresh connect: first frame of the direct launch, or the
    /// in-band launch; Mosh fresh-relaunch reattach) until `connectRevealDecision`
    /// says tmux has painted (or the launch
    /// failed / timed out). The terminal stays mounted underneath so it keeps receiving
    /// output, sizing and first responder. Raised by `beginConnectOverlay()`, lowered
    /// only by `evaluateConnectReveal`.
    @Published private(set) var connectOverlay = false
    /// `systemUptime` when the overlay went up (in-band launch typed, or the direct
    /// launch's first frame).
    private var connectOverlayLaunchedAt: TimeInterval = 0
    /// True once the `SEMICOLYN_LAUNCH` sentinel has appeared in the launch output.
    private var connectOverlaySentinelSeen = false
    /// `systemUptime` of the latest output chunk that arrived AFTER the chunk carrying
    /// the sentinel (nil until one does; see `ConnectRevealInput.secondsSinceLastOutput`).
    private var connectOverlayLastOutputAt: TimeInterval?
    /// Terminal mouse reporting as last reported while the overlay is up
    /// (`noteTerminalMouseMode`). Reset to false at launch.
    private var connectOverlayMouseOn = false
    /// True once the reactive probe classified tmux as missing AFTER the current
    /// `beginConnectOverlay()` (set in `evaluatePlainTmuxProbe`, reset at begin). Read
    /// instead of the tmux banner, which can still hold a stale `.tmuxNotFound` from an earlier
    /// launch and would otherwise reveal a later relaunch instantly.
    private var connectOverlayTmuxMissing = false
    /// Fires the reveal check at the `connectRevealTimeoutSeconds` deadline.
    private var connectOverlayTimeout: Task<Void, Never>?
    /// Re-checks once the quiet window after the latest post-sentinel output elapses, so
    /// `sentinelQuiet` fires without needing another output chunk.
    private var connectOverlayQuietCheck: Task<Void, Never>?
    /// Bumped when the app wants the active terminal to re-claim first responder
    /// (e.g. returning from the Settings sheet, which resigned it). The raw
    /// terminal observes this and calls `becomeFirstResponder()`.
    @Published private(set) var keyboardFocusRequestToken: Int = 0

    private var promptContinuation: CheckedContinuation<Bool, Never>?
    private var promptGate = PromptGate()
    /// Resumed with the typed answers (nil = cancelled) when the sign-in form is submitted.
    private var keyboardInteractiveContinuation: CheckedContinuation<[String]?, Never>?

    private var connection: Connection?
    /// The `tmux -C` control channel every tmux gesture runs through, and the SSH
    /// connection under it (the bootstrap / SSH session's, or a fresh one on resume).
    private var tmuxControl: TmuxControlChannel?
    private var tmuxControlConnection: Connection?
    /// Receives inline pictures under Mosh, which drops them (`InlineImageClient`). Runs
    /// while the control channel does, on its connection.
    private let inlineImages = InlineImageClient()
    /// Whether the terminal shows a light theme; nil until the session view says.
    private var terminalIsLight: Bool?
    /// Reconnect backoff, attempt cap and give-up for the control channel
    /// (`tmuxControlLost`, `restartTmuxControl`).
    private var tmuxControlRestart = TmuxControlRestartPolicy()
    private var tmuxControlRestartTask: Task<Void, Never>?
    /// The fresh SSH connect + sign-in under a control channel (Mosh), so a stop can
    /// cancel it.
    private var tmuxControlConnectTask: Task<Void, Never>?
    /// Advanced by every stop or end of the control channel (Mosh suspend included), so
    /// control work started before it (a fresh connect still signing in) is stale.
    /// Separate from `sessionGeneration`, which a suspend must not advance: the sign-in
    /// prompts check it against `connectAttemptGeneration`, and a warm re-home keeps
    /// the same connection attempt.
    private var tmuxControlEpoch = SessionGeneration()
    /// The last network path seen while the session is up, to tell a path change that
    /// kills the control channel's TCP connection (`tmuxControlShouldRestart`).
    private var tmuxControlNetworkPath: NetworkPathSnapshot?
    /// `systemUptime` of the foreground edge that started a re-home, so `ctl:*`
    /// timings measure from it. Nil when the re-home is a cold launch.
    private var tmuxControlForegroundEdge: TimeInterval?
    /// Non-nil while a Mosh session is driving the terminal. Retained so teardown
    /// can shut the UDP loop down.
    private var moshSession: MoshSession?
    /// When the current Mosh session's first frame arrived (nil until then). Mosh replays
    /// its last clipboard write to each new client; `clipboardWriteIsMoshReplay` uses
    /// this to drop that replay. Reset before every `sess.start()`.
    private var moshFirstFrameAt: Date?

    /// True when an OSC 52 write arriving now is Mosh replaying an old copy.
    func clipboardWriteIsMoshReplay(now: Date = Date()) -> Bool {
        osc52IsMoshReplay(isMosh: moshSession != nil,
                          secondsSinceFirstFrame: moshFirstFrameAt.map { now.timeIntervalSince($0) })
    }
    /// True once the current Mosh session has delivered its first output frame (the
    /// UDP handshake completed). Gates `onEnd`: a pre-first-frame exit falls back to
    /// SSH on the retained connection; a post-first-frame exit is a mid-session crash.
    private var moshFirstFrameSeen = false
    /// First-frame watchdog: fires an SSH fallback if the Mosh loop signals no life
    /// (no onFirstFrame, no onEnd) within the window. Cancelled by either callback.
    private var moshWatchdog: Task<Void, Never>?
    /// Cold-reattach liveness watchdog. A direct mosh RE-HOME to the stored port only
    /// works if that mosh-server is still alive; if it died (mosh-server has no default
    /// no-client timeout so it also cannot be relied upon, and an app-kill sends no UDP
    /// disconnect), the re-homed client paints only its last-known LOCAL frame and then
    /// hangs, with NO onEnd (UDP has no teardown) -> a permanently frozen reconnect
    /// (device 2026-09-07, Blink-confirmed model). This watchdog proves liveness by
    /// requiring REAL server output AFTER our in-band relaunch; on timeout it tears the
    /// dead session down and falls back to a fresh SSH bootstrap connect (which spawns a
    /// new mosh-server and provably works). Cancelled once live output is seen; cleared
    /// in teardown().
    private var moshReattachWatchdog: Task<Void, Never>?
    /// True once a terminal Mosh handler (the watchdog fallback OR `onEnd`) has
    /// resolved this session. Guards against the watchdog and an already-enqueued
    /// `onEnd` both running their branch (main-actor-serialized, so a flag suffices):
    /// e.g. the watchdog attaches SSH, then a queued `onEnd` would otherwise clobber
    /// it with a spurious crash banner. Reset in `teardown()` with the rest of Mosh state.
    private var moshResolved = false
    /// True from app-background suspend (`suspendMoshForBackground`) until the warm
    /// foreground re-home starts (`resumeMoshOnForegroundIfNeeded`). The suspend tears
    /// the live mosh session down and flips `state` to `.idle` so the foreground guard
    /// (`guard state == .idle`) passes, BUT the SessionView cover must NOT dismiss on
    /// that `.idle` (it would drop us to the host list and the in-place re-home would
    /// never run). SessionView's `.onChange(state)` reads this and suppresses `dismiss()`
    /// while a suspend is pending, exactly as `resumeFailure != nil` does for the banner.
    var moshSuspendedForResume = false
    /// State-resume liveness plumbing. On a STATE-resume (blob replay) we do NOT re-send
    /// the plain-tmux launch (attach-or-create), so the SEMICOLYN_LAUNCH sentinel the fresh-relaunch watchdog keys
    /// off is never printed. Instead reattachMosh forces a full repaint (Ctrl-^ Ctrl-L),
    /// and the server's repaint output crossing `moshStateResumeLivenessFloorBytes` proves
    /// the re-home is live (`moshStateResumeSawServerOutput`) and cancels the watchdog. If
    /// no repaint arrives (dead/unreachable server), the watchdog does a fresh bootstrap
    /// connect instead of a frozen restored screen (Important-3 safety net). Reset in
    /// `teardown()` and on each `armMoshStateResumeWatchdog`.
    private var moshStateResumeSawServerOutput = false
    /// Cumulative onOutput bytes since the state-resume onFirstFrame, compared against the
    /// liveness floor (see the onOutput closure). Reset per reattach.
    private var moshStateResumeBytesSinceFirstFrame = 0
    /// onOutput chunks since the state-resume onFirstFrame. Past mosh-client's own (its
    /// restore output and the forced repaint, which it draws without the server), output
    /// that stays under the floor is still a sign the server answers
    /// (`moshStateResumeLivenessVerdict`). Reset with the byte count.
    private var moshStateResumeChunksSinceFirstFrame = 0
    /// Counts network paths that came back or moved to another interface while a session
    /// was watched. The state-resume liveness check compares it across its window: a
    /// network that changed under it earns the session one more window.
    private var networkPathChangeCount = 0
    /// The resume record a fresh connect is replacing, after the state-resume liveness
    /// check gave up on its server (`replaceUnansweredStateResume`). Its record, key and
    /// saved state stay until the replacement connects or the user leaves it
    /// (`settleReplacedResumeRecord`), so a replacement that fails on its own leaves the
    /// old session resumable (once more). Survives the teardowns the replacement runs.
    private var replacedResumeSessionID: UUID?
    /// Advanced by every `teardown()`. Each SSH shell's sink
    /// (`GenerationGatedShellOutput`) and each Mosh session's callbacks capture it, so
    /// a session a Reconnect replaced can't feed or fail the new one.
    private var sessionGeneration = SessionGeneration()
    /// True from the start of a fresh Mosh session until its first frame arrives (or it
    /// falls back): drives the "Waiting for Mosh" overlay, so a blocked UDP path is not a
    /// silent blank screen for up to ten seconds.
    @Published private(set) var moshWaiting = false
    /// Why Mosh could not start on a host set to Mosh (the bootstrap failed before any
    /// UDP session existed). Shown on the failure screen, which offers SSH this time.
    private var moshSetupFailureReason: String?
    /// The host the user chose to open over SSH for this one connect after Mosh could not
    /// start (the host record stays set to Mosh). Consumed by the next connect.
    private var sshOnceHostID: UUID?
    /// Last saved-host connect args, retained so `⇧⌘R` can reconnect (Phase 4e).
    private var lastSavedHost: Host?
    /// Stable per-connection id. Minted at each `connect(...)` start and used as the
    /// key for the connection-resume record (capture at the connected edge, clear at
    /// every observable end). One live connection at a time, so one id at a time.
    private var sessionID = UUID()
    /// The resolved tmux session name for the current connection, computed once at
    /// connect time and reused by attach + the reattach/start-new banner actions.
    private var tmuxSessionNameForConnection = builtInTmuxSessionName
    private var lastPassword: String?
    private(set) var session: ShellSession?
    /// Serializes raw-PTY keystroke writes (FIFO under channel back-pressure).
    /// Used by the SSH raw and plain-tmux paths (Mosh writes to its own session).
    private var rawWriter: SerialByteWriter?
    /// Non-nil while the gesture-driven plain tmux route is active, driven
    /// per-host/default by `resolveUseTmux`. The byte stream rides the same raw
    /// single-terminal path as `rawWriter` (`output.onBytes`/`terminal.feed`);
    /// this only holds the gesture-command controller.
    private(set) var plainTmux: PlainTmuxController? {
        didSet {
            let active = plainTmux != nil
            if active != plainTmuxActive { plainTmuxActive = active }
            refreshTmuxOnScreen()
        }
    }
    /// Published mirror of `plainTmux != nil`, so the keybar can show the Tab and pad
    /// long-press marker only while the pane menu is available.
    @Published private(set) var plainTmuxActive = false
    /// True while tmux is actually ON SCREEN (the same Kit rule the gestures use,
    /// `GestureScreen`): a Mosh in-band launch keeps the controller after tmux exits back to
    /// the shell, and the pane menu's sequences would then land at the prompt. Gates the
    /// keybar's pane menu and its marker. Under Mosh the client itself runs on the alternate
    /// screen, so the terminal mode cannot tell tmux from the shell there and this stays true
    /// while the controller exists (device follow-up: a tmux probe result would narrow it).
    @Published private(set) var tmuxOnScreen = false

    /// Recomputes `tmuxOnScreen` from the controller and the terminal's current mode.
    private func refreshTmuxOnScreen() {
        let mode = mountedTerminalView?.inputModes.interactionMode ?? .localScroll
        let on = GestureScreen(plainTmuxAttached: plainTmux != nil, mode: mode) == .plainTmux
        if on != tmuxOnScreen { tmuxOnScreen = on }
    }
    /// True once the plain-tmux in-band launch (attach-or-create) has
    /// been sent for the current Mosh session (idempotency guard: `onFirstFrame`
    /// is documented once-only per `MoshSession`, but this flag makes the send
    /// itself robust to any future re-fire). Reset in `teardown()`.
    private var moshPlainTmuxLaunchSent = false
    /// True when the current FRESH Mosh session's mosh-server runs the plain-tmux launch
    /// as its session command (`plainTmuxDirectLaunchCommand` after `--` in the
    /// bootstrap), so `onFirstFrame` must NOT type the in-band launch. Set at bootstrap,
    /// reset in `teardown()`. Reattach never sets it.
    private var moshDirectLaunch = false
    /// True once the direct launch's `SEMICOLYN_NOTMUX` marker triggered the one-time
    /// in-band launch fallback (tmux not on the non-interactive PATH; the user is now at
    /// their login shell, whose PATH may have it). At most once per connection. Reset at
    /// bootstrap and in `teardown()`.
    private var moshDirectLaunchFallbackSent = false
    /// Direct-launch output accumulated (bounded at 16384 bytes) to find the marker
    /// across chunk boundaries. Separate from `plainTmuxProbeBuffer`, which stops
    /// accumulating once the sentinel is seen (the marker follows the sentinel). Reset at
    /// bootstrap, on the fallback, and in `teardown()`.
    private var moshDirectLaunchOutput = ""
    /// This connection's random nonce, baked into the direct launch's marker
    /// (`SEMICOLYN_NOTMUX_<nonce>`) so a bare marker merely shown on screen (e.g. this
    /// repo's source in a restored pane) can never match. Minted at bootstrap.
    private var moshDirectLaunchNonce = ""
    /// `systemUptime` of the direct launch's first frame; the marker scan stops
    /// `moshDirectLaunchFallbackWindowSeconds` after it. Nil until then.
    private var moshDirectLaunchFirstFrameAt: TimeInterval?
    /// True once the direct launch evidently attached tmux: tmux turned mouse mode on
    /// (directly, or via the overlay's `.mouseMode` reveal, the same signal). The marker
    /// scan then stops. `sentinelQuiet` deliberately does NOT count: it does not prove
    /// tmux attached and could wrongly suppress the fallback. With mouse mode off, the
    /// nonce plus `moshDirectLaunchFallbackWindowSeconds` bound the scan instead.
    private var moshDirectLaunchAttached = false
    /// True once a plain-tmux in-band launch has actually been SENT for the
    /// current Mosh session (mirrors `moshPlainTmuxLaunchSent`, but
    /// transport-agnostic: gates whether `onOutput`
    /// accumulates into `plainTmuxProbeBuffer` at all, so a raw non-tmux session
    /// never pays the classify cost). Reset in `teardown()`.
    private var plainTmuxProbeArmed = false
    /// Accumulates decoded output bytes seen during the reactive tmux-launch
    /// probe window (Mosh only; SSH's `tmuxLaunchDecision` probes BEFORE
    /// launch and never needs this). Fed to `classifyTmuxLaunch` on every
    /// `onOutput` call until resolved or the watchdog expires. Reset in
    /// `teardown()`.
    private var plainTmuxProbeBuffer = ""
    /// True once the reactive probe has reached a verdict (`.tmuxMissing`/
    /// `.tmuxStarted`) or the watchdog window expired (`.inconclusive` ->
    /// assume started). Once-only: further `onOutput` bytes stop accumulating
    /// and `evaluatePlainTmuxProbe` becomes a no-op. Reset in `teardown()`.
    private var plainTmuxProbeResolved = false
    /// Whether Mosh `onOutput` should keep accumulating launch output into
    /// `plainTmuxProbeBuffer`: while the tmux-missing probe is unresolved, and after that
    /// until the launch sentinel has been seen (the Mosh cold-reattach liveness signal can
    /// trail the probe's 2s "assume started" timer). Bounded at 16384 bytes so a shell that
    /// never prints the sentinel cannot grow the buffer without limit, while leaving room
    /// for a large restored-frame paint that lands BEFORE the sentinel (a smaller cap could
    /// stop accumulating first and cut the reattach liveness check off early). A raw
    /// non-tmux session that never armed the probe short-circuits on `plainTmuxProbeArmed`.
    private var shouldAccumulatePlainTmuxProbe: Bool {
        guard plainTmuxProbeArmed else { return false }
        if !plainTmuxProbeResolved { return true }
        return !containsPlainTmuxLaunchSentinel(plainTmuxProbeBuffer)
            && plainTmuxProbeBuffer.utf8.count < 16384
    }
    /// Bounded watch (~2s) started when the in-band plain-tmux launch is sent;
    /// classifies the accumulated `plainTmuxProbeBuffer` on expiry if nothing
    /// resolved it sooner. Cancelled on resolution or `teardown()`.
    private var plainTmuxProbeWatchdog: Task<Void, Never>?
    /// Shared output sink; the terminal view wires `onBytes` to render into itself.
    let output = TerminalShellOutput()

    /// Routes keybar gesture events to terminal bytes. Modifier-state changes
    /// publish through the VM so the keybar's armed/locked slot visuals re-render.
    private(set) lazy var keybar: KeybarInputRouter = {
        let r = KeybarInputRouter(
            applicationCursorKeys: { [weak self] in self?.activePaneApplicationCursor() ?? false },
            send: { [weak self] bytes in self?.sendTypedInput(bytes) },
            typeText: { [weak self] text in self?.typeIntoTerminal(text) ?? false })
        r.onModifierChange = { [weak self] in self?.objectWillChange.send() }
        return r
    }()

    // MARK: - Host-key prompt

    /// Show a host-key modal and suspend until the user decides. One prompt is
    /// in flight per handshake; if a stale continuation somehow remains, resolve
    /// it as rejected (the safe direction) rather than leaking its task.
    func present(_ prompt: HostKeyPrompt) async -> Bool {
        // The attempt was closed while the handshake was in flight: reject, never park a
        // continuation (or a sheet) for a connection nobody is waiting on.
        guard sessionGeneration.isCurrent(connectAttemptGeneration) else {
            DebugLog.shared.log(.connect, "hostkey: prompt for a cancelled attempt → rejected")
            return false
        }
        DebugLog.shared.log(.connect, "hostkey: prompt shown (\(logServerText(String(String(describing: prompt).prefix(60)))))")
        return await withCheckedContinuation { cont in
            promptContinuation?.resume(returning: false)
            promptContinuation = cont
            promptGate.begin(id: prompt.id)
            pendingPrompt = prompt
        }
    }

    /// Called by the view when the user taps a modal button (or the sheet goes away).
    /// An answer counts only for the prompt it names: a dismissing earlier sheet or a
    /// second tap must not answer the prompt that replaced it (`PromptGate`).
    func resolvePrompt(id: String, accept: Bool) {
        guard promptGate.claim(id: id) else {
            DebugLog.shared.log(.connect, "hostkey: stale or repeated prompt answer ignored")
            return
        }
        DebugLog.shared.log(.connect, "hostkey: prompt resolved trusted=\(accept)")
        finishPrompt(accept)
    }

    private func finishPrompt(_ accept: Bool) {
        pendingPrompt = nil
        promptContinuation?.resume(returning: accept)
        promptContinuation = nil
    }

    /// Drops a host-key sheet that is still open when the attempt ends (a failure or a
    /// timeout), so it cannot linger over the error. Resolves as rejected, the safe side.
    private func clearHostKeyPrompt() {
        guard pendingPrompt != nil || promptContinuation != nil else { return }
        DebugLog.shared.log(.connect, "hostkey: attempt ended with a prompt still open → closing it (rejected)")
        _ = promptGate.claimCurrent()
        finishPrompt(false)
    }

    // MARK: - Keyboard-interactive sign-in

    /// Shows one round of the server's sign-in prompts and suspends until the user
    /// answers or cancels. The answers pass straight through: never logged or stored.
    func presentKeyboardInteractive(_ round: KeyboardInteractiveRound) async -> [String]? {
        guard sessionGeneration.isCurrent(connectAttemptGeneration) else { return nil }
        if !keyboardInteractiveActive {
            // The host-key sheet may still be animating out; presenting over it is dropped.
            try? await Task.sleep(nanoseconds: 450_000_000)
        }
        return await withCheckedContinuation { cont in
            keyboardInteractiveContinuation?.resume(returning: nil)
            keyboardInteractiveContinuation = cont
            keyboardInteractiveRoundID += 1
            keyboardInteractiveRound = round
            keyboardInteractiveActive = true
        }
    }

    /// Called by the form: the typed answers, or nil to cancel.
    func resolveKeyboardInteractive(_ answers: [String]?) {
        keyboardInteractiveRound = nil
        keyboardInteractiveContinuation?.resume(returning: answers)
        keyboardInteractiveContinuation = nil
    }

    /// Closes the form when the keyboard-interactive attempt is over (any outcome).
    func endKeyboardInteractive() {
        resolveKeyboardInteractive(nil)
        keyboardInteractiveActive = false
    }

    // MARK: - Input routing

    func fnTap() { fnState.tap() }
    /// Send an F-key and clear a one-shot Fn arm.
    func fnTapFKey(_ n: Int) {
        keybar.tapFKey(n)
        fnState.fireFKey()
        DebugLog.shared.log(.input, "input:fnKey n=\(n)")
    }

    /// Characters typed on the terminal keyboard (SwiftTerm delegate). Routed
    /// through the keybar router so an armed Ctrl/Alt/Shift applies to real keyboard
    /// keys (e.g. armed Ctrl + 'a' → 0x01), then flows on to `sendTerminalInput`.
    /// Unmodified input passes straight through unchanged.
    func terminalKeyboardInput(_ bytes: [UInt8]) {
        keybar.keyboardInput(bytes)
        DebugLog.shared.log(.input, "input:keyboard bytes=\(bytes.count)")
    }

    /// Pasted text (already sanitized and, when the program asked for it, bracketed). Sent
    /// straight to the transport, not through the keybar router (an armed modifier must not
    /// rewrite a one-character paste), with the predictor's L3 paste gate driven here: the
    /// tracker treats the whole chunk as pasted whether or not it carries bracketed-paste
    /// markers, so pasted text is never learned.
    func sendPaste(_ bytes: [UInt8]) {
        autoSpace.disarm()
        sendTerminalInput(bytes, source: .paste)
        DebugLog.shared.log(.input, "input:paste bytes=\(bytes.count)")
    }

    // MARK: - Images

    /// Uploads a pasted image and pastes its path on the host.
    func uploadImage(_ data: Data) { uploadPhoto { data } }

    /// Uploads the photo `load` returns to `~/.cache/semicolyn` on the host, then pastes its
    /// path at the prompt (Claude Code turns a pasted image path into an attachment).
    func uploadPhoto(_ load: @escaping @MainActor () async -> Data?) {
        transferImage(start: "Uploading photo…", failure: \.uploadNotice) { [weak self] generation in
            guard let original = await load() else { throw RemoteImageError.notAnImage }
            let photo = try await Task.detached(priority: .userInitiated) { try prepareUpload(original) }.value
            let fileName = uploadFileName(id: UUID(), type: photo.type)
            guard let self, let command = uploadImageCommand(fileName: fileName, byteCount: photo.data.count) else {
                throw RemoteImageError.tooLarge
            }
            DebugLog.shared.log(.connect, "image: upload bytes=\(photo.data.count) type=\(photo.type.rawValue)")
            let result = try await self.runImageCommand(command, input: photo.data,
                                                        outputLimit: RemoteImageLimits.uploadReplyBytes)
            guard self.sessionGeneration.isCurrent(generation), self.state == .shell else { return }
            guard result.exitStatus == 0,
                  let path = uploadedImagePath(output: result.output, fileName: fileName) else {
                DebugLog.shared.log(.connect, "image: upload refused exit=\(result.exitStatus.map(String.init) ?? "none")")
                throw result.exitStatus == 4 ? RemoteImageError.incomplete : RemoteImageError.hostRefused
            }
            guard let view = self.mountedTerminalView else { return }
            view.scrollToLiveBottom()
            self.sendPaste(bracketedPasteBytes(path, bracketed: view.bracketedPasteModeOn))
        }
    }

    /// Fetches the image at `path` on the host and shows it full screen.
    func openImage(path: String) {
        transferImage(start: "Opening image…", failure: \.openNotice) { [weak self] generation in
            guard let self, let command = fetchImageCommand(
                path: path, tmuxSession: self.plainTmux == nil ? nil : self.tmuxControl?.baseSession)
            else { throw RemoteImageError.notFound }
            let result = try await self.runImageCommand(
                command, input: Data(),
                outputLimit: RemoteImageLimits.fetchBytes + RemoteImageLimits.fetchOverheadBytes)
            let url = try await Task.detached(priority: .userInitiated) {
                let bytes = try fetchedImage(output: result.output, exitStatus: result.exitStatus).get()
                return try OpenedImageFile.store(bytes, remotePath: path)
            }.value
            guard self.sessionGeneration.isCurrent(generation), self.state == .shell else {
                OpenedImageFile.clear()
                return
            }
            self.openedImage = url
        }
    }

    /// Shows an inline picture's own pixels full screen. Nothing is fetched.
    func openPicture(_ png: Data) {
        guard state == .shell, openedImage == nil, !imageTransferRunning else { return }
        do {
            openedImage = try OpenedImageFile.store([UInt8](png), remotePath: "Picture.png")
        } catch {
            DebugLog.shared.log(.connect, "image:openPicture FAILED error=\(error)")
            showNotice(RemoteImageError.notAnImage.openNotice)
        }
    }

    /// Runs one image transfer with its notices: `start` now, and the failure's words if it
    /// fails. `work` gets the session generation it started in.
    private func transferImage(start: String, failure: KeyPath<RemoteImageError, String>,
                               work: @escaping @MainActor (UInt64) async throws -> Void) {
        guard state == .shell else { return }
        guard !imageTransferRunning else {
            showNotice("Another image is still being transferred")
            return
        }
        imageTransferRunning = true
        showNotice(start)
        let generation = sessionGeneration.value
        let began = ProcessInfo.processInfo.systemUptime
        Task { [weak self] in
            var failed: RemoteImageError?
            do {
                try await work(generation)
            } catch {
                failed = error as? RemoteImageError ?? .noConnection
            }
            let ms = Int((ProcessInfo.processInfo.systemUptime - began) * 1000)
            DebugLog.shared.log(.connect, "image: transfer ended result=\(failed.map { "\($0)" } ?? "ok") ms=\(ms)")
            guard let self else { return }
            self.imageTransferRunning = false
            if let failed, self.sessionGeneration.isCurrent(generation) {
                self.showNotice(failed[keyPath: failure])
            }
        }
    }

    /// Runs an image command on a live SSH connection: the session's own, or under Mosh the
    /// tmux control channel's. Under Mosh, when that one is missing or dead, on a fresh one.
    private func runImageCommand(_ command: String, input: Data, outputLimit: Int) async throws -> RemoteCommand.Result {
        let mosh = moshSession != nil
        let current = mosh ? (tmuxControl?.isRunning == true ? tmuxControlConnection : nil) : connection
        if let current {
            do {
                return try await RemoteCommand.run(command, on: current, input: input, outputLimit: outputLimit,
                                                   seconds: RemoteImageLimits.transferSeconds)
            } catch RemoteImageError.noConnection where mosh {
                DebugLog.shared.log(.connect, "image: control connection did not answer → fresh connection")
            }
        }
        guard mosh, let host = lastSavedHost else { throw RemoteImageError.noConnection }
        let fresh = try await openImageConnection(to: host)
        return try await RemoteCommand.run(command, on: fresh, input: input, outputLimit: outputLimit,
                                           seconds: RemoteImageLimits.transferSeconds)
    }

    /// A fresh signed-in SSH connection to `host` for one image, signing in the way a
    /// reconnect does (see `startTmuxControlFresh`). Dropped by the caller when done.
    private func openImageConnection(to host: Host) async throws -> Connection {
        let defaults = (try? AppStores.shared.hosts.defaults()) ?? Defaults()
        guard let user = try? resolveUser(host: host, defaults: defaults) else { throw RemoteImageError.noConnection }
        let generation = sessionGeneration.value
        let algorithms = resolveAlgorithmPolicy(host: host)
        let credential = reconnectCredential(lastPassword: lastPassword,
                                             storedPassword: Self.storedPassword(for: host),
                                             hasUsableKey: Self.hasUsableKey(host: host, defaults: defaults))
        let password: String
        if case .password(let p) = credential { password = p } else { password = "" }
        let verifier = TofuHostKeyVerifier(
            hostID: host.id, trust: AppStores.shared.trust,
            present: { [weak self] prompt in await self?.present(prompt) ?? false },
            notify: { [weak self] text in self?.showNotice(text) })
        let conn = try await SemicolynSSHCoreFFI.connect(
            addr: "\(host.hostName):\(resolvePort(host: host, defaults: defaults))",
            allowLegacy: algorithms.allowLegacy, allowDeprecated: algorithms.allowDeprecated,
            keepalive: keepaliveConfig(host: host, defaults: defaults), verifier: verifier)
        // No sign-in (and no Face ID prompt) for a session that ended meanwhile.
        guard sessionGeneration.isCurrent(generation) else { throw RemoteImageError.noConnection }
        guard case .success = try await authenticate(conn: conn, user: user, host: host, defaults: defaults,
                                                     password: password)
        else { throw RemoteImageError.noConnection }
        return conn
    }

    /// The keybar router's output (every typed key and keybar symbol passes here exactly
    /// once): a chip's pending auto-space moves after or is dropped before one punctuation
    /// mark (prose `word ` + `.` sends DEL `.` space), then the bytes go to `sendTerminalInput`.
    private func sendTypedInput(_ bytes: [UInt8]) {
        guard autoSpace.isArmed else { sendTerminalInput(bytes); return }
        let (out, action) = autoSpace.bytes(for: bytes)
        sendTerminalInput(out)
        switch action {
        case .retracted: DebugLog.shared.log(.predictor, "predictor:autospace action=retract")
        case .swapped: DebugLog.shared.log(.predictor, "predictor:autospace action=swap")
        case .kept: DebugLog.shared.log(.predictor, "predictor:autospace action=keep")
        case .none, .reportPassedThrough: break
        }
    }

    /// Drop a pending chip auto-space (the app leaves the foreground).
    func disarmAutoSpace() { autoSpace.disarm() }

    /// Route terminal keystrokes to the active transport: the Mosh session, else the
    /// raw-PTY channel.
    func sendTerminalInput(_ bytes: [UInt8], source: TerminalInputSource = .typed) {
        guard sessionEnd == nil else { return }   // an ended session takes no input
        // ── SACRED PATH ─────────────────────────────────────────────────────────
        // The transport write is the FIRST thing that happens, nothing (not even a
        // string interpolation) runs ahead of it. Do NOT add work above this block.
        let signpost = PerfSignposts.input.beginInterval("send")
        if let moshSession {
            moshSession.writeInput(Data(bytes))
        } else {
            rawWriter?.enqueue(bytes)
        }
        PerfSignposts.input.endInterval("send", signpost)
        // ── after the write: diagnostics (gated no-op) + forked observation ───────
        // `log` is an @autoclosure that is a no-op unless diagnostics is enabled, so
        // this string is not even built in normal use. Structure only (byte count),
        // never content: this line sees every keystroke including secrets.
        // Mirror the dispatch order above: Mosh, then raw PTY.
        let transport = moshSession != nil ? "MOSH" : "RAW"
        DebugLog.shared.log(.input, decisionLine(
            "input:dispatch",
            inputs: [("bytes", "\(bytes.count)")],
            outputs: [("transport", transport)],
            reason: nil))
        observePredictorInput(bytes, source: source)
    }

    /// Live DECCKM (application-cursor-keys) state of the mounted terminal, on every
    /// transport (raw SSH, plain tmux, Mosh): the emulator tracks `ESC [ ? 1 h/l`
    /// from the remote, so keybar arrows send `ESC O A` in vim/less and `ESC [ A` at a
    /// shell. Read per keystroke (the router calls this for every key). False before
    /// the terminal mounts.
    private func activePaneApplicationCursor() -> Bool {
        mountedTerminalView?.inputModes.applicationCursor ?? false
    }

    /// The `TerminalView` the user is currently typing into (L1 echo oracle, the
    /// commit-time row check and the alt-screen check): the mounted terminal, on
    /// every transport (raw SSH, plain tmux, Mosh). Nil before it mounts.
    private func activePaneView() -> TerminalView? {
        mountedTerminalView
    }

    // MARK: - tmux

    /// True while the plain tmux route is active (drives horizontal drag = window
    /// switch vs. scroll fall-through). The plain-tmux route (`plainTmux`) tracks
    /// no window count (blind switch, see `PlainTmuxController` doc), so it always
    /// reports true while active: the drag-switch gesture must stay live even
    /// though we cannot confirm >1 window ahead of a swipe.
    var isMultiWindowTmux: Bool { plainTmux != nil }

    /// Whether the in-progress input line looks like a password/secret entry: a secret
    /// prompt preceded it, or its checked keystrokes were mostly not echoed
    /// (`PasswordEntryDetector.currentLineRedaction`). Used ONLY to gate diagnostic
    /// key-content logging (`TerminalScreen.Coordinator.send`). Deliberately NOT the
    /// learn gate's verdict: that one fails closed, so it is false for every line it
    /// cannot confirm (all of tmux and Mosh, the first key of any line) and marked every
    /// such line as a password line. Predictor learning reads the detector directly.
    func currentLineIsPassword() -> Bool { passwordDetector.currentLineRedaction() != nil }

    // MARK: - Hardware-keyboard commands (Phase 4e)

    /// Dispatches a resolved hardware-keyboard command to its action. Window/pane
    /// commands drive plain tmux through the control channel (`keyboardTmuxAction`)
    /// and do nothing without tmux; presentation commands publish a
    /// `presentedSheet` intent for `SessionView`.
    func perform(_ command: KeyboardCommand) {
        DebugLog.shared.log(.input, "input:command \(command)")
        switch command {
        case .newWindow, .prevWindow, .nextWindow, .nextPane, .splitVertical, .splitHorizontal:
            let action = keyboardTmuxAction(for: command, plainTmuxAttached: plainTmux != nil)
            DebugLog.shared.log(.tmux, decisionLine(
                "input:shortcut",
                inputs: [("command", "\(command)"), ("plainTmux", "\(plainTmux != nil)")],
                outputs: [("action", action.map { "\($0)" } ?? "none")],
                reason: nil))
            if let action {
                plainTmux?.onKeyboardShortcut(action)
                clearTerminalSelection()   // the panes redraw; a selection would be stale
            }
        case .clearScreen:
            autoSpace.disarm()
            sendTerminalInput([0x0c])              // Ctrl-L
        case .reconnect:           reconnect()
        case .disconnect:          confirmingDisconnect = true
        case .newConnection:       presentedSheet = .hostPicker
        case .openLauncher:        presentedSheet = .launcher
        case .settings:            presentedSheet = .settings
        case .tips:                presentedSheet = .tips
        // ⌘C/⌘V are not registered (`KeyboardCommandCatalog.appRegistered`): UIKit's
        // standard copy:/paste: reach the terminal view, and a system paste skips iOS's
        // "Allow Paste" prompt.
        case .copy, .paste:        break
        }
    }

    /// Drop any terminal selection. Paste and every tmux pane/window action do this, as the
    /// edit menu's Paste does: a selection left behind points at stale text.
    func clearTerminalSelection() {
        mountedTerminalView?.selectNone()
    }

    /// Run a pane/window action from the keybar pane menu on tmux's active pane. Each one
    /// redraws the panes, so the selection is cleared.
    func windowAction(_ action: WindowMenuAction) {
        plainTmux?.onWindowAction(action)
        clearTerminalSelection()
    }

    /// Re-run the last saved-host connect (`⇧⌘R`, the Session menu, the session-ended
    /// banner). No-op if nothing connected yet. The credential is re-derived
    /// (`reconnectCredential`): a session that began as a cold reattach never had a
    /// password typed or read, so an empty one must not be sent. With nothing to sign
    /// in with, the live session is kept and SessionView asks for the password
    /// (`reconnectNeedsPassword`).
    func reconnect() {
        guard let host = lastSavedHost else {
            DebugLog.shared.log(.connect, "reconnect: ABORT no lastSavedHost")
            return
        }
        let defaults = (try? AppStores.shared.hosts.defaults()) ?? Defaults()
        let credential = reconnectCredential(lastPassword: lastPassword,
                                             storedPassword: Self.storedPassword(for: host),
                                             hasUsableKey: Self.hasUsableKey(host: host, defaults: defaults))
        switch credential {
        case .password(let password): performReconnect(host: host, password: password)
        case .keysOnly:               performReconnect(host: host, password: "")
        case .askForPassword:
            DebugLog.shared.log(.connect, "reconnect: no key or password for \(logHost(host.hostName)) → ask, session kept")
            reconnectNeedsPassword = true
        }
    }

    /// Reconnect with the password typed into SessionView's prompt.
    func reconnect(withPassword password: String) {
        reconnectNeedsPassword = false
        guard let host = lastSavedHost, !password.isEmpty else { return }
        performReconnect(host: host, password: password)
    }

    /// Set when Reconnect has nothing to sign in with; SessionView shows a password
    /// prompt and calls `reconnect(withPassword:)`.
    @Published var reconnectNeedsPassword = false

    /// A live or half-open session is torn down first: `connect` ignores calls while
    /// `.shell`/`.connecting`, which made Reconnect a silent no-op from inside a
    /// session. `state` passes through `.idle` only synchronously (`connect` flips it
    /// to `.connecting` in the same turn), so SessionView's dismiss-on-idle never sees
    /// it, the same hand-off the Mosh reattach watchdogs use.
    private func performReconnect(host: Host, password: String) {
        let wasLive = state == .shell || state == .connecting
        DebugLog.shared.log(.connect, "reconnect: triggered for \(logHost(host.hostName)) wasLive=\(wasLive)")
        if wasLive {
            teardown()
            state = .idle
        }
        connect(savedHost: host, password: password)
    }

    /// A fresh connect that no prompt ran for (resume banners, the dead-server watchdogs):
    /// uses this session's password, else the stored one, else the host's keys; with none
    /// of them the password is asked for (a `.passwordNeeded` failure SessionView turns
    /// into its password form) rather than sending an empty one.
    private func freshConnect(host: Host) {
        let defaults = (try? AppStores.shared.hosts.defaults()) ?? Defaults()
        switch reconnectCredential(lastPassword: lastPassword,
                                   storedPassword: Self.storedPassword(for: host),
                                   hasUsableKey: Self.hasUsableKey(host: host, defaults: defaults)) {
        case .password(let password): connect(savedHost: host, password: password)
        case .keysOnly:               connect(savedHost: host, password: "")
        case .askForPassword:
            // A cold launch has no password to reuse and the host has no key: sending ""
            // would only fail, so SessionView shows its password form instead.
            DebugLog.shared.log(.connect, "freshConnect: no key or password for \(logHost(host.hostName)) → ask")
            let failure = ConnectFailure(
                cause: .passwordNeeded, title: "Password needed",
                message: "Enter the password for \(host.label) to connect.")
            // Nothing is connecting, so a stale resume record must not survive a Cancel
            // of the form (it would repeat on every cold launch).
            teardown()
            connectFailure = failure
            state = .failed(failure.summary)
        }
    }

    /// The session generation of the connect attempt in progress. A Close invalidates it
    /// (`teardown` advances the generation), so late prompts from that attempt are refused.
    private var connectAttemptGeneration: UInt64 = 0

    /// Hosts whose stored password the server rejected during this launch. While a host is
    /// listed its stored password counts as absent (so it is not sent again and the
    /// password form shows instead); a typed password that then succeeds replaces the
    /// stored one. Memory only: nothing is deleted, and a relaunch tries the stored one
    /// again (the server may simply have changed back).
    private static var rejectedStoredPasswordHosts: Set<UUID> = []

    /// Counts passwords the host editor has written this launch, so a session that opened
    /// the editor can tell a password-only change (the host record itself is unchanged).
    private(set) static var passwordWriteGeneration = 0

    /// The host editor stored a new password for `hostID`: it is no longer the one the
    /// server rejected, so it may be tried again.
    static func notePasswordWritten(for hostID: UUID) {
        rejectedStoredPasswordHosts.remove(hostID)
        passwordWriteGeneration += 1
    }

    /// The host's non-empty stored password, or nil (absent, unreadable, empty, or rejected
    /// by the server earlier in this launch).
    static func storedPassword(for host: Host) -> String? {
        guard !rejectedStoredPasswordHosts.contains(host.id),
              let passwordID = host.passwordRef.value,
              let data = try? AppStores.shared.secrets.getSecret(.password(id: passwordID))
        else { return nil }
        let stored = String(decoding: data, as: UTF8.self)
        return stored.isEmpty ? nil : stored
    }

    /// True if any identity the host resolves to has its private key on this device.
    /// A Keychain read error counts as "no usable key" here (the connect path re-reads
    /// and logs a genuine failure).
    static func hasUsableKey(host: Host, defaults: Defaults) -> Bool {
        // privateKeyOpenSSH returns String? (nil = absent); `try?` collapses a read
        // error to nil too. Either nil → no usable key on this device.
        resolveIdentities(host: host, defaults: defaults).contains { identityID in
            let key = try? AppStores.shared.identities.privateKeyOpenSSH(for: identityID)
            return (key ?? nil) != nil
        }
    }

    /// Asks SessionView to show the "Disconnect from <host>?" confirmation (`⇧⌘W`).
    @Published var confirmingDisconnect = false

    /// Asks SessionView to show the tmux pane menu, and (second step) the "Close this pane?"
    /// confirmation. Presented from the session view in the app window, not from the keybar:
    /// the keybar lives in the keyboard window, which has no presenting controller, and
    /// presenting hides the keyboard, taking an iPad popover's anchor with it.
    @Published var showingPaneMenu = false
    @Published var confirmingClosePane = false

    /// The Session section of the in-session Settings sheet ("<host> · <transport>",
    /// Reconnect, Disconnect), or nil when no live shell is up.
    var sessionControls: SessionSettingsControls? {
        guard state == .shell, let host = lastSavedHost else { return nil }
        let transport = activeSessionTransport(moshActive: isMoshActive)
        return SessionSettingsControls(
            title: sessionMenuTitle(hostLabel: host.label, transport: transport,
                                    tmuxSessionName: plainTmux != nil ? tmuxSessionNameForConnection : nil,
                                    showsTmux: true),
            hostLabel: host.label,
            tmuxOnScreen: tmuxOnScreen,
            onReconnect: { [weak self] in self?.reconnect() },
            onDisconnect: { [weak self] in self?.disconnect() })
    }

    /// Whether the keybar's input accessory is in a window (the keyboard, or the
    /// hardware-keyboard bar, is showing). Drives the "≡" corner button
    /// (`sessionMenuButtonVisible`). Reported by `KeybarInputAccessory`.
    @Published private(set) var keybarAttached = false

    /// `KeybarInputAccessory.didMoveToWindow` hook.
    func noteKeybarAttached(_ attached: Bool) {
        guard attached != keybarAttached else { return }
        keybarAttached = attached
        DebugLog.shared.log(.keybar, "keybar:attached \(attached)")
    }

    /// Ask the active terminal to re-show the keyboard + keybar. Safe to call when
    /// already first responder (the container no-ops in that case).
    func requestKeyboardFocus() {
        guard sessionEnd == nil else { return }   // an ended session takes no input
        keyboardFocusRequestToken &+= 1
        DebugLog.shared.log(.input, "key:requestKeyboardFocus token=\(keyboardFocusRequestToken)")
    }

    /// Lowers the software keyboard (the keybar's Hide keyboard key). The terminal gives
    /// up first responder, which also takes the keybar with it; a tap on the terminal makes
    /// it first responder again (`keyboardRestoreAction`), so the keyboard is never lost.
    func hideKeyboard() {
        DebugLog.shared.log(.input, "key:hideKeyboard isFirstResponder=\(mountedTerminalView?.isFirstResponder ?? false)")
        mountedTerminalView?.resignFirstResponder()
    }

    // MARK: - Teardown

    /// User-initiated disconnect (the connected-state Disconnect button). Tears the
    /// session down and flips `state` to `.idle` so the view can dismiss back to the
    /// host list. Flushes the predictor first (teardown already does), so learning
    /// survives an explicit disconnect just like a backgrounded one. A session an
    /// unanswered resume was being replaced with goes too (`settleReplacedResumeRecord`).
    func disconnect() {
        DebugLog.shared.log(.lifecycle, "disconnect: user-initiated teardown → .idle")
        settleReplacedResumeRecord(after: .userLeft)
        teardown()
        state = .idle
    }

    /// Reset all connection and pane state. Call at the start of each connect
    /// attempt so no stale handles or buffered bytes carry over to the new session.
    private func teardown() {
        autoSpace.disarm()
        endTmuxControl()
        // Every observable end clears the resume record for the current session
        // (clean disconnect routes through here; so do the crash-recovery paths).
        // Idempotent + secret-clearing. Runs before a fresh
        // connect mints a new `sessionID`, so a new session is never clobbered.
        clearResume()
        moshWatchdog?.cancel(); moshWatchdog = nil
        moshReattachWatchdog?.cancel(); moshReattachWatchdog = nil
        moshResolved = false
        moshStateResumeSawServerOutput = false
        moshStateResumeBytesSinceFirstFrame = 0
        moshStateResumeChunksSinceFirstFrame = 0
        moshSuspendedForResume = false
        moshSession?.stop()
        moshSession = nil
        moshFirstFrameSeen = false
        moshWaiting = false
        resetBanners()
        stopLinkMonitoring()
        sessionGeneration.advance()   // stale SSH sink / Mosh callbacks now drop out
        plainTmux = nil
        plainTmuxSessionNamePendingInstall = nil
        moshPlainTmuxLaunchSent = false
        moshDirectLaunch = false
        moshDirectLaunchFallbackSent = false
        moshDirectLaunchOutput = ""
        moshDirectLaunchNonce = ""
        moshDirectLaunchFirstFrameAt = nil
        moshDirectLaunchAttached = false
        plainTmuxProbeArmed = false
        plainTmuxProbeBuffer = ""
        plainTmuxProbeResolved = false
        plainTmuxProbeWatchdog?.cancel(); plainTmuxProbeWatchdog = nil
        // Drop the connecting overlay (logs reason=sessionEnded once if it was up) and
        // cancel its timers. No-op when it is already down.
        evaluateConnectReveal(sessionEnded: true)
        fnState.reset()
        rawWriter?.finish()
        rawWriter = nil
        session = nil
        connection = nil
        flushPredictor()
        // Drop the render + harvest closures so late bytes from the old session
        // can't feed a torn-down terminal view or a cleared predictor. Both are
        // re-installed when the next shell opens. `onExit` goes too: a user
        // disconnect closes the PTY, whose async exit callback would otherwise
        // fire `output.onExit → .failed("Session closed")` right after `state`
        // flips to `.idle`, flashing a bogus failure banner on the way out. It
        // is re-installed at every connect entry point, so clearing it here is
        // safe.
        output.onBytes = nil
        output.onHarvestBytes = nil
        output.onExit = nil
        predictor = nil
        titleLearningPause = nil
        titleTrust = TmuxTitleTrust()
        titleIsAgent = false
        tmuxEndScanner = TmuxEndedMarkerScanner()
        appliedLearningPause = nil
        harvestBuffer.reset()
        harvestGeneration += 1
        // Deregister from the active-purge slot (the VM may be reused on reconnect
        // without deallocating, so the weak ref alone isn't enough).
        if AppStores.shared.activePredictorSession === self {
            AppStores.shared.activePredictorSession = nil
        }
        tracker.reset()
        lastDropInPaste = 0               // mirror the tracker's monotonic drop-tally reset
        lastDropAsSecret = 0
        passwordDetector.reset()          // clear echo/prompt state across sessions
        pendingLineTokens.removeAll()     // drop any un-flushed line tokens
        lineSegmentRows.reset()
        acceptedThisLine.removeAll()
        slipsThisLine.removeAll()
        predictorLineGeneration += 1      // orphan any settle still scheduled
        moshPredictAlways = false
        clearPredictorChips()
    }

    // MARK: - Connection resume

    /// The tmux session name a resume record carries, or nil without tmux.
    ///
    /// A Mosh cold reattach READS it: with a name it relaunches tmux (or, on a
    /// state-resume, reinstalls the gesture controller); without one the session comes
    /// back as a plain shell, where a sideways swipe scrolls. So it counts the controller
    /// as chosen while its install still waits for the rebuilt terminal view to mount
    /// (`resumeTmuxSessionName`): a resume's first frame can arrive before that mount,
    /// and judging by the installed controller alone dropped the name for every later
    /// resume (device 2026-12-16). A raw SSH record resumes by prompting and a fresh
    /// connect, which re-derives the same name, so there the name is informational.
    private var resumeTmuxName: String? {
        resumeTmuxSessionName(tmuxSessionNameForConnection,
                              controllerInstalled: plainTmux != nil,
                              installPending: plainTmuxSessionNamePendingInstall != nil)
    }

    /// Persist a resumable record at a transport's connected edge. Raw SSH passes
    /// `secret: nil` (it reconnects fresh after a prompt); Mosh passes its reattach
    /// credential. The tmux session name rides for a plain-tmux session
    /// (`resumeTmuxName`). `keptAfterUnansweredResume` keeps that mark on a state-resume
    /// whose server has not answered yet. SECURITY: the secret goes straight to
    /// the store; it is never logged here or in the coordinator.
    private func captureResume(host: Host, transport: Transport,
                               endpoint: (host: String, port: Int), secret: Data?,
                               keptAfterUnansweredResume: Bool = false) {
        AppStores.shared.resume.captureConnected(
            sessionID: sessionID, host: host, transport: transport,
            endpoint: endpoint, secret: secret, tmuxSessionName: resumeTmuxName,
            keptAfterUnansweredResume: keptAfterUnansweredResume)
    }

    /// Clear the resumable record for the current session. Called at every observable
    /// end (clean disconnect, teardown, mid-flight error). Idempotent.
    private func clearResume() {
        AppStores.shared.resume.clear(sessionID: sessionID)
    }

    // MARK: - Resume executor (launch)

    /// Execute a `ResumeAction` on launch. `.reforeground` is a warm no-op here (the
    /// live VM already holds the session); the App only reaches this VM cold (a fresh
    /// VM), so the meaningful cases are `.coldReattach` (Mosh) and `.promptRaw`.
    /// Returns `false` for `.none`, where the caller runs its NORMAL fresh-connect path;
    /// `true` when the action was fully handled here (Mosh reattach, raw prompt,
    /// reforeground).
    @discardableResult
    func executeResume(_ action: ResumeAction, host: Host) -> Bool {
        switch action {
        case .reforeground:
            // Warm reforeground is handled by the surviving VM; a fresh VM never gets
            // this. Log + no-op so an unexpected warm-on-cold is visible, not silent.
            DebugLog.shared.log(.connect, "resume:execute reforeground (no-op on fresh VM)")
            return true
        case .coldReattach(let record):
            resumeColdReattach(host: host, record: record)
            return true
        case .promptRaw(let record):
            DebugLog.shared.log(.connect, "resume:execute promptRaw host=\(logHost(host.label))")
            resumeRawRecord = record
            resumeRawPrompt = resumePromptCard(hostLabel: host.label, hadTmux: record.tmuxSessionName != nil)
            return true
        case .none:
            DebugLog.shared.log(.connect, "resume:execute none → normal launch")
            return false
        }
    }

    /// Cold MOSH reattach: read the stored MOSH_KEY, rebuild the transport DIRECTLY to
    /// `record.host:record.port` (no SSH bootstrap: the mosh-server session persists
    /// server-side and is reachable with the stored key). On a failure, keep an
    /// in-memory copy so the card's Try Again works; the persisted record stays too
    /// unless the failure says the session is gone (`failResume`).
    private func resumeColdReattach(host: Host, record: ResumableSession) {
        let secret: Data
        switch AppStores.shared.resume.secretRead(sessionID: record.sessionID) {
        case .found(let stored):
            secret = stored
        case .unreadable:
            // A Keychain error is not a missing key: keep everything and say so.
            DebugLog.shared.log(.connect, "resume:coldReattach ABORT secret unreadable → card (kept)")
            failResume(host: host, record: record, secret: Data(), cause: .savedStateUnreadable)
            return
        case .absent, .corrupt:
            DebugLog.shared.log(.connect, "resume:coldReattach ABORT no secret → banner")
            failResume(host: host, record: record, secret: Data(), cause: .noStoredSecret)
            return
        }
        // A Mosh reattach skips SSH auth, so the per-key Face ID check (security audit H1)
        // runs here instead, for the strictest policy among the host's keys. A refusal
        // shows the resume banner, whose Retry asks again.
        state = .connecting
        let attempt = sessionGeneration.value
        Task {
            do {
                try await KeyAccessAuthorizer.shared.authorizeSessionResume(
                    host: host, defaults: (try? AppStores.shared.hosts.defaults()) ?? Defaults())
            } catch {
                guard sessionGeneration.isCurrent(attempt) else { return }
                DebugLog.shared.log(.connect, "resume:coldReattach key access refused (\(error)) → banner")
                failResume(host: host, record: record, secret: secret, cause: .keyAccessRefused)
                return
            }
            // Closed while the key check was up: do not rebuild a session nobody wants.
            guard sessionGeneration.isCurrent(attempt) else { return }
            continueColdReattach(host: host, record: record, secret: secret)
        }
    }

    /// `resumeColdReattach` after the key-access check passed.
    private func continueColdReattach(host: Host, record: ResumableSession, secret: Data) {
        // Adopt this record's id so the connected-edge capture REFRESHES the same record
        // (and a later teardown clears the right one).
        sessionID = record.sessionID
        // Reconnect (Session menu, ⇧⌘R) and the Session section need the host; a cold
        // reattach never runs `connect(savedHost:)`, which is where it is otherwise set.
        lastSavedHost = host
        state = .connecting
        DebugLog.shared.log(.connect,
            "resume:coldReattach transport=\(record.transport.rawValue) endpoint=\(logHost(record.host)):\(record.port)")
        // A reattach never runs `connect(savedHost:)`, so apply the host's session
        // policies here too (teardown on suspend cleared the predictor).
        applySessionPolicies(host: host,
                             defaults: (try? AppStores.shared.hosts.defaults()) ?? Defaults(),
                             entry: "resume")
        switch record.transport {
        case .mosh: reattachMosh(host: host, record: record, key: secret)
        case .ssh:
            // Unreachable: raw SSH never yields .coldReattach (resumeDecision → .promptRaw).
            DebugLog.shared.log(.connect, "resume:coldReattach ssh (unexpected) → prompt")
            resumeRawPrompt = resumePromptCard(hostLabel: host.label, hadTmux: record.tmuxSessionName != nil)
        }
    }

    /// On warm foreground (app kept in memory), if we suspended a mosh session on
    /// background (a state blob was persisted) and no live shell is up, re-home from
    /// the blob via the same cold-reattach path. Closes the warm-reopen gap (the
    /// cold-launch resume sweep runs only in HostListView.onAppear). isWarm:false is
    /// intentional: we want .coldReattach (blob-aware reattachMosh), not .reforeground
    /// (no handler; suspend already tore the local session down).
    /// Returns true if it kicked off an in-place re-home (state driven back to
    /// `.shell`); false if there was nothing to resume. SessionView uses the return to
    /// decide whether to dismiss a suspended-but-not-resumed cover.
    @discardableResult
    func resumeMoshOnForegroundIfNeeded(isAwaitingPassword: Bool = false) -> Bool {
        // Clear the suspend guard unconditionally on foreground: from here on the
        // SessionView cover may dismiss on `.idle` again (a stale flag would wrongly
        // pin a genuinely-finished session's cover open). `resumeColdReattach` below
        // drives `state` back to `.shell` on a successful re-home before any dismiss
        // can observe the cleared flag against `.idle`.
        let wasSuspended = moshSuspendedForResume
        moshSuspendedForResume = false
        // The password form (or the raw-SSH "Reconnect?" prompt) is up while `.idle`: it is
        // waiting for the user, not a finished session to re-home. So is the "Couldn't
        // resume" card, whose record a failure may have kept: its Try Again re-homes, not
        // a foreground (which would raise the refused Face ID check again on its own).
        guard state == .idle, !isAwaitingPassword, resumeRawPrompt == nil, resumeFailure == nil else { return false }
        // Only this screen's own session, by id: the newest record in the store can belong
        // to another screen (a nested session) or another host.
        let foreground = AppStores.shared.resume.foregroundAction(sessionID: sessionID)
        if foreground.recordUnreadable {
            return keepForegroundUnreadable("record", hostID: nil, hadTmux: resumeTmuxName != nil)
        }
        guard case let .coldReattach(record) = foreground.action else {
            DebugLog.shared.log(.connect, "resume:foreground no coldReattach action=\(String(describing: foreground.action)) wasSuspended=\(wasSuspended)")
            return false
        }
        let host: Host
        do {
            guard let stored = try AppStores.shared.hosts.host(id: record.hostID) else {
                DebugLog.shared.log(.connect, "resume:foreground host gone → nothing to re-home")
                return false
            }
            host = stored
        } catch {
            // A host that can't be read now is not a deleted host.
            DebugLog.shared.log(.connect, "resume:foreground host read FAILED error=\(error)")
            return keepForegroundUnreadable("host", hostID: record.hostID, hadTmux: record.tmuxSessionName != nil)
        }
        DebugLog.shared.log(.connect, "resume:foreground re-home host=\(logHost(host.label))")
        tmuxControlForegroundEdge = ProcessInfo.processInfo.systemUptime
        // A new foreground: the control channel gets a full set of reconnects again,
        // and gestures that gave up before the background may come back.
        tmuxControlRestart.reset()
        resumeColdReattach(host: host, record: record)
        return true
    }

    /// A warm foreground re-home could not read what it needs (`what`: this session's
    /// record, or its host): that is not "nothing saved", so keep the screen and
    /// everything saved, and show the card (`savedStateUnreadable`), whose Try Again
    /// reads again (`retryForegroundRead`). The card names the host this screen
    /// connected to (`lastSavedHost`, which must be `hostID` when that is known). False
    /// (logged, record kept) when there is no such host: the screen then leaves, as before.
    private func keepForegroundUnreadable(_ what: String, hostID: UUID?, hadTmux: Bool) -> Bool {
        guard let host = lastSavedHost, hostID == nil || host.id == hostID else {
            DebugLog.shared.log(.connect, "resume:foreground \(what) unreadable, no host in memory → leave (kept)")
            return false
        }
        resumeForegroundUnreadableHost = host
        resumeFailure = resumeFailureCard(hostLabel: host.label, cause: .savedStateUnreadable, hadTmux: hadTmux)
        DebugLog.shared.log(.connect, "resume:foreground \(what) unreadable → card (kept) host=\(logHost(host.label))")
        return true
    }

    /// Rebuild a Mosh session directly from a stored record + MOSH_KEY. mosh-client
    /// needs a NUMERIC IP (AI_NUMERICHOST), so resolve the stored host again.
    private func reattachMosh(host: Host, record: ResumableSession, key: Data) {
        let keyStr = String(decoding: key, as: UTF8.self)
        guard let ip = MoshHostResolver.numericAddress(for: record.host) else {
            DebugLog.shared.log(.connect, "resume:reattachMosh could not resolve \(logHost(record.host)) → banner")
            failResume(host: host, record: record, secret: key, cause: .cannotResolveHost)
            return
        }
        let blobRead = AppStores.shared.moshState.load(sessionID: record.sessionID)
        if case .unreadable(let reason) = blobRead {
            // Saved state that can't be read now is not "no saved state": a fresh connect
            // would retire the session it belongs to. Keep everything and say so.
            DebugLog.shared.log(.connect, "resume:reattachMosh saved state unreadable (\(reason)) → card (kept)")
            failResume(host: host, record: record, secret: key, cause: .savedStateUnreadable)
            return
        }
        // A corrupt blob can never be replayed: the same as none.
        let blob = blobRead.value
        let isStateResume = (blob?.isEmpty == false)
        DebugLog.shared.log(.connect,
            "resume:reattachMosh mode=\(isStateResume ? "state-resume" : "fresh-relaunch") blob=\(blob?.count ?? 0)B read=\(blobRead.label)")
        guard isStateResume else {
            // No saved state (the app was killed before it could save it): a new
            // mosh-client cannot rejoin the old server without it (the server keeps
            // replying to the old client's address), so waiting for it only cost 4s
            // (device 2026-12-19). Connect fresh now (its teardown clears this record); the
            // fresh launch attaches to the same tmux session.
            DebugLog.shared.log(.connect, "resume:reattachMosh no saved state → fresh connect now")
            state = .idle
            freshConnect(host: host)
            noteLostSessionIfConnecting()
            return
        }
        let sess = MoshSession(ip: ip, port: String(record.port), key: keyStr,
                               cols: 80, rows: 24, predictMode: "adaptive",
                               encodedState: isStateResume ? blob : nil)
        moshPredictAlways = false         // reattach always runs `adaptive` (above)
        installOutputTap()
        // Mosh callbacks are dispatched to the main queue (MoshSession.h). These mirror
        // the fresh-attach closures' isolation pattern (bare `self.` access), which the
        // App target already compiles: the Obj-C block property is inferred main-actor
        // here, so no `MainActor.assumeIsolated` wrapper is needed (that guard is for
        // nonisolated SwiftTerm/@objc callbacks, not these blocks).
        // Callbacks from a session a Reconnect already replaced are dropped. So are those
        // from a session no longer on screen (`moshSession` moved on): one queued before
        // a background suspend or a replacement, which do not advance the generation,
        // must not drive this session's liveness check or capture.
        let moshGeneration = sessionGeneration.value
        sess.onOutput = { [weak self, weak sess] data in
            guard let self, let sess, self.sessionGeneration.isCurrent(moshGeneration),
                  self.moshSession === sess else { return }
            self.output.onOutput(data: data)
            // Connecting overlay: runs after the probe accumulation below (on every exit
            // path) so the sentinel check sees this chunk.
            defer { self.noteConnectOverlayOutput() }
            // STATE-resume liveness (chunk-count discriminator, NOT a time gate).
            // Wire evidence (2026-09-10 tcpdump): mosh renders the restored screen from
            // LOCAL blob state SYNCHRONOUSLY at onFirstFrame, delivered as the FIRST
            // onOutput chunk. Every SUBSEQUENT chunk is a forward diff driven by an
            // inbound server datagram (the re-homed server's replay lands in the first
            // ~0.4s, interleaved with the paint) so the 2nd chunk onward proves a live
            // re-home. The previous 0.6s "restore settled" wall-clock timer discarded
            // exactly this proof: the server's real diffs arrived BEFORE 0.6s, then mosh
            // went into its ~3s idle heartbeat, so the post-settle window landed in a
            // silent gap and the watchdog false-fired a needless fresh reconnect (the
            // ~4s reconnect lag; device-confirmed). Counting chunks is immune to mosh's
            // idle cadence. Checked BEFORE the plain-tmux-probe guard below (state-resume
            // never arms that probe). Distinct from the fresh-relaunch sentinel path.
            if isStateResume, !self.moshStateResumeSawServerOutput {
                // LIVENESS via the forced repaint. On restore mosh writes only a ~13B
                // terminal-open sequence up front (it never paints the restored screen; see
                // the Ctrl-^ Ctrl-L rationale in reattachMosh). We then send Ctrl-^ Ctrl-L,
                // which makes the server emit the FULL screen repaint. So on the state-resume
                // path there is NO large "restored paint" chunk to discount: the first
                // SUBSTANTIAL output is the forced repaint = proof the server answered. We
                // accumulate bytes and confirm once cumulative output crosses a small floor
                // that the ~13B open sequence alone cannot reach but any real repaint (even a
                // bare shell prompt's) does. Fails SAFE: a dead/unreachable server produces
                // no repaint -> floor never crossed -> the 4s watchdog does a fresh reconnect
                // (harmless), never a frozen screen.
                self.moshStateResumeBytesSinceFirstFrame += data.count
                self.moshStateResumeChunksSinceFirstFrame += 1
                if self.moshStateResumeBytesSinceFirstFrame > moshStateResumeLivenessFloorBytes {
                    self.moshStateResumeSawServerOutput = true
                    self.moshReattachWatchdog?.cancel(); self.moshReattachWatchdog = nil
                    DebugLog.shared.log(.connect, "resume:reattachMosh state-resume repaint output \(self.moshStateResumeBytesSinceFirstFrame)B > floor → alive, confirmed")
                    if record.keptAfterUnansweredResume {
                        // Answered: an ordinary record again (`unansweredResumeRecordAction`).
                        self.captureResume(host: host, transport: .mosh,
                                           endpoint: (host: record.host, port: record.port), secret: key)
                    }
                }
            }
        }
        sess.onFirstFrame = { [weak self] in
            guard let self, self.sessionGeneration.isCurrent(moshGeneration), self.moshSession === sess else {
                DebugLog.shared.log(.connect, "resume:reattachMosh onFirstFrame from a session no longer on screen → ignored")
                return
            }
            // Reattach succeeded: frames flowing. Refresh the record (new lastConnectedAt)
            // and drop the in-memory failure copy.
            DebugLog.shared.log(.connect, "resume:reattachMosh onFirstFrame → live")
            self.moshFirstFrameAt = Date()
            if let base = record.tmuxSessionName, isValidTmuxSessionName(base) {
                let edge = self.tmuxControlForegroundEdge
                self.tmuxControlForegroundEdge = nil
                self.ensureTmuxControl(base: base)
                self.startTmuxControlFresh(host: host, base: base, origin: edge == nil ? "cold" : "foreground",
                                           since: edge ?? ProcessInfo.processInfo.systemUptime)
            }
            self.resumeInMemory = nil
            if isStateResume {
                // Clear the one-shot state blob on EVERY state-resume reattach, independent
                // of whether this record has a tmux session name. If this only ran inside
                // the tmux-name branch below, a state-resume of a non-tmux mosh session
                // would never clear it; a kill before the next background-triggered
                // suspendMoshForBackground() overwrites it would then replay a now-stale
                // Restoration::Context (old crypto seq) on the FOLLOWING reattach, causing
                // the exact server-desync class ("floods stale addr, zero uplink") this
                // feature exists to fix.
                DebugLog.shared.log(.tmux, "resume:reattachMosh state-resume: clearing one-shot blob")
                do {
                    try AppStores.shared.moshState.clear(sessionID: record.sessionID)
                } catch {
                    DebugLog.shared.log(.connect, "resume:reattachMosh clearing one-shot blob FAILED error=\(error)")
                }
                // Important-3 safety net: a state-resume paints the restored screen from
                // LOCAL state and fires onFirstFrame off that paint, so "live" here does
                // NOT prove the re-homed server is reachable. If the blob is stale or the
                // server is gone, mosh sits in "Nothing received from server" and NEVER
                // pthread_exits (no onEnd) -> a permanently frozen restored screen.
                //
                // FORCE A FULL REPAINT so the restored screen actually draws AND the
                // liveness check has real output to observe. ROOT CAUSE (vendored mosh,
                // wire+source confirmed 2026-09-13): on RESTORE, mosh reconstructs the true
                // server screen but only writes the minimal DIFF against its `local_framebuffer`
                // (iosclient.cc:320, `new_frame(!repaint_requested, ...)`), which on restore is
                // still BLANK and `repaint_requested` is never set (the upstream `resume()`
                // repaint line is commented out, iosclient.cc:85). We reattach into a fresh
                // BLANK SwiftTerm, so the restored screen is never painted (only a ~13B
                // terminal-open sequence) and an idle session emits nothing further -> frozen
                // screen + the watchdog false-fires a fresh reconnect (device: "instant then
                // full reconnect").
                //
                // mosh's `Ctrl-^ Ctrl-L` (escape-key then 0x0c) sets `repaint_requested = true`
                // (iosclient.cc:377-378, gated on the escape prefix; the BARE-0x0c handler is
                // commented out at :471), forcing `new_frame` to emit the ENTIRE server screen
                // as a fresh paint. That both draws the restored screen for the user AND
                // guarantees a non-empty output chunk that trips the byte-floor liveness check.
                // escape_key defaults to 0x1e with escape_requires_lf=false, so the two-byte
                // 0x1e 0x0c needs no preceding LF (same family as our suspend 0x1e 0x1a and
                // quit 0x1e 0x2e sequences). App-side only, no vendored-mosh change.
                DebugLog.shared.log(.connect, "resume:reattachMosh state-resume: send Ctrl-^ Ctrl-L to force a full repaint")
                sess.writeInput(Data([0x1e, 0x0c]))
                // Arm the liveness watchdog: the paint is the FIRST onOutput chunk; a live
                // re-homed server's redraw output is subsequent chunks past the paint
                // ceiling, which sets moshStateResumeSawServerOutput and cancels this
                // watchdog. On timeout (no server output), fall back to a fresh bootstrap
                // connect. Armed for EVERY state-resume since the freeze afflicts both
                // tmux and non-tmux sessions.
                self.armMoshStateResumeWatchdog(host: host, record: record, session: ObjectIdentifier(sess))
            }
            // A plain-tmux record: the restored screen IS the attached tmux session, so
            // nothing is relaunched; install the gesture controller (its commands run
            // over the control channel started above).
            if let name = record.tmuxSessionName, isValidTmuxSessionName(name) {
                self.tmuxSessionNameForConnection = name
                self.plainTmuxSessionNamePendingInstall = name
                self.installPlainTmuxControllerIfMounted()
                DebugLog.shared.log(.tmux, "resume:reattachMosh state-resume: tmux already attached")
            }
            // The server has not answered yet: a record kept after an unanswered resume
            // keeps that mark (a relaunch inside the liveness window must not reset its
            // one more resume). The confirmed-alive edge in onOutput clears it.
            self.captureResume(host: host, transport: .mosh,
                               endpoint: (host: record.host, port: record.port), secret: key,
                               keptAfterUnansweredResume: record.keptAfterUnansweredResume)
        }
        sess.onEnd = { [weak self, weak sess] reason in
            guard let self, let sess, self.sessionGeneration.isCurrent(moshGeneration),
                  self.moshSession === sess else {
                DebugLog.shared.log(.connect, "resume:reattachMosh onEnd from a replaced session → ignored")
                return
            }
            // Mutual exclusion with the liveness watchdog (mirrors the fresh path's
            // moshResolved guard): if the watchdog already resolved this reattach (dead
            // server -> fresh connect), a late onEnd must NOT clobber the new connection
            // with a failure banner. `stop()` already nils onEnd, but the flag is the
            // explicit contract.
            if self.moshResolved { return }
            self.moshResolved = true
            self.moshSession?.stop(); self.moshSession = nil
            // Re-homed and confirmed live (frames flowed and the dead-server watchdog has
            // cleared): a later exit is the session ending, exactly as for a fresh session,
            // not a failed resume (typing `exit` must not unmount into a resume card).
            if self.moshFirstFrameAt != nil, self.moshReattachWatchdog == nil {
                DebugLog.shared.log(.connect, "resume:reattachMosh onEnd after live reattach reason=\(reason.map(logServerText) ?? "nil") → session ended")
                self.endSession(classifyMoshEnd(reason: reason))
                return
            }
            DebugLog.shared.log(.connect, "resume:reattachMosh onEnd reason=\(reason.map(logServerText) ?? "nil") → card")
            self.failResume(host: host, record: record, secret: key,
                            cause: .serverSessionEnded(reason: reason))
        }
        moshSession = sess
        moshFirstFrameAt = nil
        sess.start()
        state = .shell
    }

    /// Waits until the device reports a network path; true if it had to wait. A dead-server
    /// verdict is only meaningful with a network to hear from the server on.
    private func waitForNetworkPath() async -> Bool {
        var waited = false
        while linkMonitoring, !linkTracker.isPathSatisfied, !Task.isCancelled {
            waited = true
            try? await Task.sleep(for: .seconds(1))
        }
        return waited
    }

    /// Set when a dead Mosh session was replaced by a fresh connect, so the "previous
    /// session was gone" notice is posted only if that connect actually succeeds.
    private var lostSessionNoticePending = false

    /// Called right after a replacement connect starts: remember to tell the user, at its
    /// connected edge, that the previous session was gone.
    private func noteLostSessionIfConnecting() {
        lostSessionNoticePending = state == .connecting
    }

    /// Connected edge: post the pending notice, naming the tmux session only if one is
    /// really attached now.
    private func postLostSessionNoticeIfPending() {
        guard lostSessionNoticePending else { return }
        lostSessionNoticePending = false
        postBanner(lostSessionNotice(tmuxSessionName: plainTmux != nil ? tmuxSessionNameForConnection : nil))
    }

    /// Arm the STATE-resume dead-server liveness watchdog (Important-3 safety net).
    /// A state-resume prints no SEMICOLYN_LAUNCH sentinel (nothing is relaunched), so
    /// liveness uses the server's answer to a forced repaint: reattachMosh forces
    /// a full repaint with Ctrl-^ Ctrl-L, and the server's repaint OUTPUT crossing
    /// `moshStateResumeLivenessFloorBytes` (in onOutput) sets `moshStateResumeSawServerOutput`
    /// and cancels this watchdog. If no repaint arrives within the window (the server is
    /// unreachable, or the stored port is dead), fall back to a fresh bootstrap connect
    /// (spawns a new server) instead of a frozen restored screen. Reuses `moshReattachWatchdog`
    /// (only one reattach watchdog is ever live at a time) and the shared `moshResolved`
    /// mutual-exclusion with onEnd.
    ///
    /// WHY A FORCED REPAINT (device + wire evidence, 2026-09-13): on RESTORE mosh writes only
    /// a ~13B terminal-open sequence and then, for an idle screen, nothing more (it diffs
    /// against a blank local framebuffer and never repaints; see the Ctrl-^ Ctrl-L rationale
    /// in reattachMosh). So there is no server output to observe and the watchdog would
    /// false-fire on every resume. Forcing the repaint gives both the user their restored
    /// screen and this watchdog a real output signal.
    ///
    /// TRADEOFF: a genuinely-alive server that somehow produces no repaint output within the
    /// window would be misjudged dead and trigger a needless fresh reconnect. The verdict
    /// is therefore a guess, and treated as one (`replaceUnansweredStateResume`): a window
    /// that saw some sign of life (output under the floor beyond mosh-client's own, a
    /// network that changed or had to be waited for) gets one more
    /// (`moshStateResumeLivenessVerdict`), the old session is suspended rather than told
    /// to quit, and its record stays until the replacement connects or the user leaves it
    /// (`replaceUnansweredStateResume`).
    ///
    /// `session` identifies the Mosh session being checked: the verdict resolves only
    /// while that session is still the one on screen (`moshSession`), never one suspended
    /// or replaced in the meantime (neither advances `sessionGeneration`).
    private func armMoshStateResumeWatchdog(host: Host, record: ResumableSession, session: ObjectIdentifier) {
        moshStateResumeSawServerOutput = false
        moshStateResumeBytesSinceFirstFrame = 0
        moshStateResumeChunksSinceFirstFrame = 0
        moshReattachWatchdog?.cancel()
        let pathChangesAtArm = networkPathChangeCount
        // Liveness = onOutput bytes crossing moshStateResumeLivenessFloorBytes: the forced
        // Ctrl-^ Ctrl-L repaint makes the server emit the full screen, which clears the
        // floor and sets moshStateResumeSawServerOutput. If nothing crosses the floor inside
        // the window(s), the stored server is taken to be dead / unreachable -> fresh bootstrap.
        moshReattachWatchdog = Task { [weak self] in
            var extensionsUsed = 0
            while true {
                try? await Task.sleep(for: .seconds(MoshStateResumeLiveness.windowSeconds))
                guard let self, !Task.isCancelled, !self.moshStateResumeSawServerOutput else { return }
                let waitedForPath = await self.waitForNetworkPath()
                guard !Task.isCancelled, !self.moshStateResumeSawServerOutput else { return }
                // Every chunk since the first frame: the verdict discounts mosh-client's own
                // (its restore output and the repaint it draws for Ctrl-^ Ctrl-L).
                let chunks = self.moshStateResumeChunksSinceFirstFrame
                let networkChanged = waitedForPath || self.networkPathChangeCount != pathChangesAtArm
                let verdict = moshStateResumeLivenessVerdict(outputChunksSinceFirstFrame: chunks,
                                                             networkChanged: networkChanged,
                                                             extensionsUsed: extensionsUsed)
                DebugLog.shared.log(.connect, decisionLine(
                    "resume:liveness",
                    inputs: [("bytes", "\(self.moshStateResumeBytesSinceFirstFrame)"), ("chunks", "\(chunks)"),
                             ("networkChanged", "\(networkChanged)"), ("extensionsUsed", "\(extensionsUsed)")],
                    outputs: [("verdict", "\(verdict)")], reason: nil))
                guard verdict == .extend else { break }
                extensionsUsed += 1
            }
            guard let self else { return }
            // The session it watched was suspended or replaced while the window ran: that
            // path owns it now, so there is nothing here to replace.
            guard self.moshSession.map({ ObjectIdentifier($0) }) == session else {
                DebugLog.shared.log(.connect, "resume:liveness session no longer on screen → not resolved")
                return
            }
            // Mutual exclusion with onEnd (shared moshResolved flag): claim the
            // resolution so a late onEnd can't also fire a banner over the fresh connect.
            if self.moshResolved { return }
            self.moshResolved = true
            self.moshReattachWatchdog = nil
            self.replaceUnansweredStateResume(host: host, record: record)
        }
    }

    /// The state-resume liveness check gave up on the stored server: replace the session
    /// with a fresh connect WITHOUT ending the old one. A missed repaint is a guess (a VPN
    /// still coming up, a captive or weak network), not a disconnect, so:
    /// - the old client is SUSPENDED, never sent QUIT, so a server that was only slow is
    ///   not told to exit, and its state is saved again (the first frame cleared the
    ///   one-shot copy) under the old session;
    /// - the old record, key and saved state stay, marked, until the replacement settles
    ///   (`settleReplacedResumeRecord`): they go when it connects or the user leaves it,
    ///   and a replacement that fails on its own leaves the old session resumable at the
    ///   next launch. Only once: a session whose resume already went unanswered after
    ///   being kept that way goes now (`unansweredResumeRecordAction`).
    ///
    /// Only for the session on screen: with none (suspended for the background, or
    /// already replaced) nothing is replaced, since a fresh connect here would retire a
    /// session that may still be live.
    private func replaceUnansweredStateResume(host: Host, record: ResumableSession) {
        guard let sess = moshSession, !moshSuspendedForResume else {
            DebugLog.shared.log(.connect,
                "resume:replace skipped (session=\(moshSession != nil) suspended=\(moshSuspendedForResume)) → nothing replaced")
            return
        }
        let oldID = record.sessionID
        let action = unansweredResumeRecordAction(keptAfterUnansweredResume: record.keptAfterUnansweredResume)
        DebugLog.shared.log(.connect, decisionLine(
            "resume:replace",
            inputs: [("keptAfterUnansweredResume", "\(record.keptAfterUnansweredResume)")],
            outputs: [("record", "\(action)")],
            reason: "stored mosh-server unanswered, fresh connect, old session suspended"))
        switch action {
        case .keepForOneMoreResume:
            sess.onEncodedState = { [weak self] blob in
                // The user left the replacement before this landed: the session is
                // retired, so its state must not come back.
                guard let self, self.replacedResumeSessionID == oldID else {
                    DebugLog.shared.log(.connect, "resume:replace old state blob=\(blob.count)B dropped (record retired)")
                    return
                }
                do {
                    try AppStores.shared.moshState.put(blob, sessionID: oldID)
                    DebugLog.shared.log(.connect, "resume:replace saved old state blob=\(blob.count)B")
                } catch {
                    DebugLog.shared.log(.connect, "resume:replace saving old state FAILED error=\(error)")
                }
            }
        case .retire:
            sess.onEncodedState = nil   // nothing is kept, so no state to save
        }
        sess.suspendForResume()
        moshSession = nil
        switch action {
        case .keepForOneMoreResume:
            replacedResumeSessionID = oldID
            AppStores.shared.resume.markKeptAfterUnansweredResume(record)
        case .retire:
            replacedResumeSessionID = nil
            AppStores.shared.resume.clear(sessionID: oldID)
        }
        // The replacement's teardown clears the record of the current `sessionID`: move
        // off the old id first so that record survives until the replacement connects.
        sessionID = UUID()
        // Leave `.shell` first (connect() ignores the call while `.shell`), same as
        // the fresh-relaunch watchdog; connect() then tears down + flips to
        // `.connecting`, which also resets the state-resume flags via teardown().
        state = .idle
        freshConnect(host: host)
        noteLostSessionIfConnecting()
    }

    /// The connect that replaced an unanswered state-resume ended as `end`
    /// (`replacedResumeRecordRetires`): connected, or left by the user, and the old
    /// session's record, key and saved state go now; failed on its own, and they stay
    /// (marked, so the next launch resumes them at most once more) while the failure
    /// screen's Retry may still carry the replacement on. No-op when nothing was replaced.
    private func settleReplacedResumeRecord(after end: ReplacementEnd) {
        guard let old = replacedResumeSessionID else { return }
        guard replacedResumeRecordRetires(after: end) else {
            DebugLog.shared.log(.connect, "resume:replaced record kept (\(end))")
            return
        }
        replacedResumeSessionID = nil
        AppStores.shared.resume.clear(sessionID: old)
        DebugLog.shared.log(.connect, "resume:replaced record retired (\(end))")
    }

    /// Handle a failed cold reattach: keep the reattach info IN MEMORY so the card's Try
    /// Again works, then show the card. The persisted record, key and saved Mosh state
    /// are cleared only when the cause says the session is gone (the server ended it, or
    /// its key is missing); a refused or interrupted Face ID check, an address that did
    /// not resolve or a read that failed say nothing about the server, so they stay and
    /// Try Again (or a relaunch) can still state-resume (`resumeFailureKeepsSavedState`).
    /// Leaving the card drops them (`resumeStartFresh`, `resumeBackToHosts`).
    private func failResume(host: Host, record: ResumableSession, secret: Data, cause: ResumeFailureCause) {
        let keep = resumeFailureKeepsSavedState(cause)
        if !keep { AppStores.shared.resume.clear(sessionID: record.sessionID) }
        resumeInMemory = (host: host, record: record, secret: secret)
        // Set the banner label BEFORE flipping to .idle: SessionView's `.onChange(state)`
        // dismisses on .idle ONLY when `resumeFailure == nil`, so the banner must be
        // armed first or the cover would dismiss before the user can act.
        resumeFailure = resumeFailureCard(hostLabel: host.label, cause: cause,
                                          hadTmux: record.tmuxSessionName != nil)
        state = .idle   // no live shell; the card drives the next action
        DebugLog.shared.log(.connect, "resume:fail host=\(logHost(host.label)) cause=\(logServerText("\(cause)")) → card (record \(keep ? "kept" : "cleared"), in-mem kept)")
    }

    // MARK: - Resume banner + raw-prompt actions

    /// Banner Retry: re-attempt the cold reattach from the in-memory copy, or, for the
    /// card a foreground re-home showed because it couldn't read what it needs, read
    /// again (`retryForegroundRead`). False when that found nothing left to re-home:
    /// SessionView then leaves the screen.
    @discardableResult
    func resumeRetry() -> Bool {
        guard let mem = resumeInMemory else { return retryForegroundRead() }
        DebugLog.shared.log(.connect, "resume:retry host=\(logHost(mem.host.label))")
        resumeFailure = nil
        // Re-persist the record (and the in-memory secret, when there is one) so the
        // reattach path can read it, then re-run. Saved Mosh state that `failResume`
        // kept is untouched, so this can still state-resume. An empty in-memory secret
        // (none was read) is never written over the stored one. A record kept after an
        // unanswered resume keeps that mark: Try Again is not an answer from its server.
        AppStores.shared.resume.captureConnected(
            sessionID: mem.record.sessionID, host: mem.host, transport: mem.record.transport,
            endpoint: (host: mem.record.host, port: mem.record.port),
            secret: mem.secret.isEmpty ? nil : mem.secret, tmuxSessionName: mem.record.tmuxSessionName,
            keptAfterUnansweredResume: mem.record.keptAfterUnansweredResume)
        resumeColdReattach(host: mem.host, record: mem.record)
        return true
    }

    /// Try Again on the card `keepForegroundUnreadable` showed: run the foreground
    /// re-home again, which reads this session's record and host afresh (and shows the
    /// card again if they still can't be read). True with no such card (nothing to do).
    private func retryForegroundRead() -> Bool {
        guard resumeForegroundUnreadableHost != nil else { return true }
        DebugLog.shared.log(.connect, "resume:retry foreground read")
        resumeForegroundUnreadableHost = nil
        resumeFailure = nil
        return resumeMoshOnForegroundIfNeeded()
    }

    /// Banner Start fresh: a NEW connection to the same host (explicit new session). The
    /// failed session's saved record goes: leaving the card drops it.
    func resumeStartFresh() {
        if resumeInMemory == nil, let host = resumeForegroundUnreadableHost {
            // The card a foreground re-home showed (record or host unreadable): this
            // screen's own session is the one to drop.
            DebugLog.shared.log(.connect, "resume:startFresh (foreground unreadable) host=\(logHost(host.label))")
            resumeFailure = nil
            resumeForegroundUnreadableHost = nil
            AppStores.shared.resume.clear(sessionID: sessionID)
            freshConnect(host: host)
            return
        }
        guard let mem = resumeInMemory else { return }
        DebugLog.shared.log(.connect, "resume:startFresh host=\(logHost(mem.host.label))")
        resumeFailure = nil
        resumeInMemory = nil
        resumeForegroundUnreadableHost = nil
        AppStores.shared.resume.clear(sessionID: mem.record.sessionID)
        freshConnect(host: mem.host)
    }

    /// Banner Back to hosts: drop the in-memory copy and the failed session's saved
    /// record (leaving the card drops it), and dismiss to the host list.
    func resumeBackToHosts() {
        DebugLog.shared.log(.connect, "resume:backToHosts")
        resumeFailure = nil
        if let mem = resumeInMemory {
            AppStores.shared.resume.clear(sessionID: mem.record.sessionID)
        } else if resumeForegroundUnreadableHost != nil {
            AppStores.shared.resume.clear(sessionID: sessionID)
        }
        resumeInMemory = nil
        resumeForegroundUnreadableHost = nil
        state = .idle
    }

    /// Raw-SSH prompt Reconnect: a fresh SSH connect to the same host. `connect`
    /// clears the old record (teardown) and mints a fresh session id.
    func resumeRawReconnect(host: Host) {
        DebugLog.shared.log(.connect, "resume:rawReconnect host=\(logHost(host.label))")
        resumeRawPrompt = nil
        resumeRawRecord = nil
        freshConnect(host: host)
    }

    /// Raw-SSH prompt Not now: clear the resumed record and dismiss to the host list.
    func resumeRawDecline(host: Host) {
        DebugLog.shared.log(.connect, "resume:rawDecline host=\(logHost(host.label))")
        resumeRawPrompt = nil
        if let rec = resumeRawRecord {
            AppStores.shared.resume.clear(sessionID: rec.sessionID)
        }
        resumeRawRecord = nil
        state = .idle
    }

    // MARK: - Auth

    /// The result of `authenticate`: signed in, or why not in plain words.
    private enum AuthResult {
        case success
        case failed(ConnectFailure)
        /// The user dismissed the sign-in prompts: not a failure, nothing to show.
        case cancelled
    }

    /// Authenticate `conn` for `host`: each key on this device in order, then the
    /// password, then (only when the server asks for it) keyboard-interactive prompts.
    /// A failure carries the specific reason (`describeAuthFailure`).
    ///
    /// Publickey-present-but-rejected is NOT silently promoted to password auth,
    /// the outcome is returned as-is (matches the cert-auth no-fallback rule).
    ///
    /// Keyboard-interactive comes last on purpose: a server that still accepts passwords
    /// is never prompted a second time after a wrong password (`shouldTryKeyboardInteractive`).
    /// Prompt answers are secrets and never reach the log.
    private func authenticate(conn: Connection, user: String, host: Host,
                              defaults: Defaults, password: String) async throws -> AuthResult {
        // Resolve identities through Defaults inheritance, not just the host's explicit
        // value. Each key on this device is tried in order, then the password
        // (`authenticateInOrder`). A key that can't be read or used (Keychain error,
        // corrupt key) is logged and skipped, like an absent key, so it never blocks
        // the next key or the password.
        let identities = resolveIdentities(host: host, defaults: defaults)
        let responder = KeyboardInteractiveBridge(
            present: { [weak self] round in await self?.presentKeyboardInteractive(round) })
        let sequence = try await authenticateInOrder(
            identities: identities,
            password: password,
            loadKey: { identityID in
                // The key's "Require Face ID" policy (security audit H1): only a key that is
                // on this device is checked, and a refused check ends the sign-in.
                guard let key = try AppStores.shared.identities.privateKeyOpenSSH(for: identityID) else { return nil }
                try await KeyAccessAuthorizer.shared.authorizeKeyUse(identityID: identityID)
                return key
            },
            tryKey: { identityID, key in
                DebugLog.shared.log(.connect, "authenticate: publickey (identity=\(identityID))")
                let outcome = try await conn.authenticatePublickey(user: user, privateKeyOpenssh: key)
                DebugLog.shared.log(.connect, "authenticate: publickey → \(String(describing: outcome))")
                return AuthAttemptResult(outcome)
            },
            tryPassword: { pw in
                let outcome = try await conn.authenticatePassword(user: user, password: pw)
                DebugLog.shared.log(.connect, "authenticate: password → \(String(describing: outcome))")
                return AuthAttemptResult(outcome)
            },
            remainingMethods: { conn.remainingAuthMethods() },
            tryKeyboardInteractive: { [weak self] in
                DebugLog.shared.log(.connect, "authenticate: keyboard-interactive (server asked for prompts)")
                do {
                    let outcome = try await conn.authenticateKeyboardInteractiveWith(user: user, responder: responder)
                    self?.endKeyboardInteractive()
                    DebugLog.shared.log(.connect, "authenticate: keyboard-interactive → \(String(describing: outcome))")
                    return AuthAttemptResult(outcome)
                } catch {
                    self?.endKeyboardInteractive()
                    throw error
                }
            },
            onKeyError: { identityID, error in
                DebugLog.shared.log(.connect, "authenticate: key \(identityID) skipped, error \(logServerText(String(describing: error)))")
            })
        DebugLog.shared.log(.connect, decisionLine(
            "authenticate",
            inputs: [("identities", "\(identities.count)"),
                     ("hasPassword", "\(!password.isEmpty)")],
            outputs: [("attempts", "\(sequence.attempts.count)"),
                      ("skippedNoKey", "\(sequence.skippedWithoutKey.count)"),
                      ("keyErrors", "\(sequence.keyErrors.count)"),
                      ("result", "\(sequence.result)")],
            reason: nil))
        if sequence.result == .success { return .success }
        if sequence.result == .cancelled { return .cancelled }
        let triedKey = sequence.attempts.compactMap { attempt -> IdentityRef? in
            if case .publickey(let id) = attempt { return id }
            return nil
        }.first
        let keyName = triedKey.flatMap { try? AppStores.shared.hosts.identity(id: $0)?.displayName }
        return .failed(describeAuthFailure(outcome: sequence, remainingMethods: conn.remainingAuthMethods(),
                                           keyName: keyName))
    }

    /// The plain-language failure for an error thrown while connecting.
    private func failure(forError error: Error, host: String,
                                verifier: TofuHostKeyVerifier?,
                                algorithms: AlgorithmPolicy = .modern) -> ConnectFailure {
        let failure = rawFailure(forError: error, host: host, verifier: verifier, algorithms: algorithms)
        return outdatedPromptAnswered ? connectFailureAfterWarning(failure) : failure
    }

    private func rawFailure(forError error: Error, host: String,
                            verifier: TofuHostKeyVerifier?,
                            algorithms: AlgorithmPolicy) -> ConnectFailure {
        guard let connectError = error as? ConnectError else {
            return describeConnectFailure(kind: .other, rawMessage: String(describing: error), host: host,
                                          algorithms: algorithms)
        }
        switch connectError {
        case .HostKeyRejected:
            if verifier?.refusedForStoreFailure == true {
                return ConnectFailure(cause: .hostKeyRejected, title: "Couldn't check the host key",
                                      message: TofuHostKeyVerifier.storeFailureMessage)
            }
            return describeConnectFailure(kind: .hostKeyRejected, rawMessage: "", host: host)
        case .Timeout:
            return describeConnectFailure(kind: .timeout, rawMessage: "", host: host)
        case .Transport(let message):
            return describeConnectFailure(kind: .transport, rawMessage: message, host: host,
                                          algorithms: algorithms)
        case .CertificateInvalid(let message):
            return describeConnectFailure(kind: .certificateInvalid, rawMessage: message, host: host)
        case .Tier3NotAccepted(let algorithm):
            return describeConnectFailure(kind: .tier3NotAccepted,
                                          rawMessage: "outdated algorithm \(algorithm) not accepted", host: host)
        }
    }

    /// The user dismissed the sign-in prompts: drop the half-open connection and go back
    /// to where they were (the host list, or the password form), with no failure shown.
    /// A session an unanswered resume was being replaced with goes too.
    private func cancelSignIn() {
        settleReplacedResumeRecord(after: .userLeft)
        teardown()
        connectFailure = nil
        state = .idle
    }

    /// After a typed password signed in for a host whose stored password the server had
    /// rejected, stores the typed one in its place (the old value is overwritten, never
    /// deleted), so the next open uses what works.
    private func savePasswordIfReplacing(_ password: String, for host: Host) {
        guard !password.isEmpty, Self.rejectedStoredPasswordHosts.contains(host.id),
              let passwordID = host.passwordRef.value else { return }
        do {
            try AppStores.shared.secrets.setSecret(Data(password.utf8), for: .password(id: passwordID))
            Self.rejectedStoredPasswordHosts.remove(host.id)
            DebugLog.shared.log(.connect, "connect(saved): typed password worked → stored password updated")
        } catch {
            DebugLog.shared.log(.connect, "connect(saved): couldn't update stored password (\(error))")
        }
    }

    /// Ends the attempt with `failure`: closes any host-key sheet or sign-in form still
    /// open, forgets a password the server just refused, and shows the failure. `entry`
    /// names the connect path for the log.
    private func failConnect(_ failure: ConnectFailure, entry: String) {
        DebugLog.shared.log(.connect, decisionLine(
            "connect-failed",
            inputs: [("entry", entry)],
            outputs: [("cause", "\(failure.cause)")],
            reason: nil))
        clearHostKeyPrompt()
        endKeyboardInteractive()
        if failure.cause == .noCommonAlgorithm { rollBackAutoEnabledTier2() }
        autoEnabledTier2HostID = nil
        if failure.isPasswordProblem { lastPassword = nil }
        if failure.cause != .moshUnavailable { sshOnceHostID = nil }
        lostSessionNoticePending = false
        settleReplacedResumeRecord(after: .failed)   // kept: Retry carries on, Close leaves
        connectFailure = failure
        state = .failed(failure.summary)
    }

    // MARK: - Older algorithms

    /// The host the last connect attempt used, kept so the failure screen's older-algorithms
    /// actions can change that host and try again.
    private var algorithmRetryHost: Host?

    /// After the handshake and before any password or key is sent: when the negotiated
    /// algorithms (plus a SHA-1 RSA signature the key would need) include Tier 3 ones the
    /// user has not yet accepted for this host, asks first. Returns the Tier 3 algorithm
    /// names in use (empty when none), or nil when the user declined (the caller
    /// disconnects). Tells the core what is accepted, so a rekey or a SHA-1 signature
    /// naming anything else is refused there.
    private func confirmOutdatedAlgorithms(conn: Connection, host: Host) async -> [String]? {
        var inUse = conn.tier3InUse()
        if await conn.rsaSha1SignatureNeeded(), !inUse.contains("ssh-rsa") { inUse.append("ssh-rsa") }
        let acknowledged = host.semicolyn.value?.acknowledgedDeprecatedAlgorithms
        let notice = tier3Notice(inUse: inUse, acknowledged: acknowledged)
        DebugLog.shared.log(.connect, decisionLine(
            "outdated-algorithms",
            inputs: [("inUse", inUse.joined(separator: ",")), ("acknowledged", "\(acknowledged?.count ?? 0)")],
            outputs: [("notice", "\(notice)")],
            reason: nil))
        if notice == .askThenBanner {
            outdatedPromptAnswered = true
            let accepted = await present(.outdatedAlgorithms(hostLabel: host.label, algorithms: inUse))
            guard accepted else { return nil }
            rememberOutdatedAlgorithms(inUse, hostID: host.id)
        }
        conn.acceptTier3(names: Array(Set(acknowledged ?? []).union(inUse)))
        return inUse
    }

    /// True once this attempt showed the outdated-encryption warning, so a connection the
    /// server dropped while the user was reading it is worded as such.
    private var outdatedPromptAnswered = false

    /// The host with `id` as stored now, nil when it was deleted.
    func storedHost(id: UUID) -> Host? {
        (try? AppStores.shared.hosts.allHosts())?.first { $0.id == id }
    }

    /// The host whose one-tap "Allow older algorithms" is being tried, so a retry that
    /// still finds no common algorithm turns the toggle back off.
    private var autoEnabledTier2HostID: UUID?

    private func rollBackAutoEnabledTier2() {
        guard let id = autoEnabledTier2HostID else { return }
        autoEnabledTier2HostID = nil
        guard var host = storedHost(id: id) else { return }
        var cfg = host.semicolyn.value ?? SemicolynConfig()
        cfg.setAllowLegacyAlgorithms(false)
        host.semicolyn = .explicit(cfg)
        _ = try? AppStores.shared.hosts.saveHost(host)
        if lastSavedHost?.id == id { lastSavedHost = host }
        DebugLog.shared.log(.connect, "older-algorithms: Tier 2 didn't help → turned back off")
    }

    /// Persists that the user accepted the Tier 3 warning for `names` on this host.
    private func rememberOutdatedAlgorithms(_ names: [String], hostID: UUID) {
        do {
            guard var host = try AppStores.shared.hosts.allHosts().first(where: { $0.id == hostID }) else { return }
            var cfg = host.semicolyn.value ?? SemicolynConfig()
            cfg.acknowledgeDeprecatedAlgorithms(names)
            host.semicolyn = .explicit(cfg)
            try AppStores.shared.hosts.saveHost(host)
            if lastSavedHost?.id == hostID { lastSavedHost = host }
        } catch {
            DebugLog.shared.log(.connect, "outdated-algorithms: couldn't remember the accepted warning (\(error))")
        }
    }

    /// Posts the amber banner that stays up while Tier 3 algorithms carry the session.
    private func showOutdatedAlgorithmsBanner(_ inUse: [String]) {
        guard !inUse.isEmpty, sessionEnd == nil else { return }
        postBanner(tier3Banner(inUse: inUse))
    }

    /// Failure-screen action: turn on this host's older (Tier 2) algorithms and try again.
    /// Never turns on Tier 3, which is only reachable through the host editor's warning.
    func allowOlderAlgorithmsAndRetry() {
        guard let hostID = algorithmRetryHost?.id,
              var host = (try? AppStores.shared.hosts.allHosts())?.first(where: { $0.id == hostID }) else { return }
        var cfg = host.semicolyn.value ?? SemicolynConfig()
        cfg.setAllowLegacyAlgorithms(true)
        host.semicolyn = .explicit(cfg)
        autoEnabledTier2HostID = hostID
        do {
            try AppStores.shared.hosts.saveHost(host)
        } catch {
            DebugLog.shared.log(.connect, "older-algorithms: couldn't save the host (\(error))")
            autoEnabledTier2HostID = nil
            return
        }
        DebugLog.shared.log(.connect, "older-algorithms: Tier 2 allowed for \(logHost(host.hostName)) → retry")
        retryAfterHostEdit(host: host)
    }

    /// The host as stored now (after the editor saved), for the failure screen's sheet.
    func algorithmRetryHostFromStore() -> Host? {
        guard let id = algorithmRetryHost?.id else { return nil }
        return (try? AppStores.shared.hosts.allHosts())?.first { $0.id == id }
    }

    /// What closing the in-session host editor led to.
    enum HostEditRetry { case retried, unchanged, hostDeleted }

    /// After the in-session editor closed: connects again with the host as stored now when
    /// anything about it was saved (`before` is the copy the editor opened with, and
    /// `passwordChanged` says the editor stored a new password, which leaves the host record
    /// itself equal), does nothing when it was left unchanged, and closes to the host list
    /// when the host was deleted in the editor.
    @discardableResult
    func retryAfterHostEdit(hostID: UUID, before: Host, passwordChanged: Bool = false) -> HostEditRetry {
        guard let host = storedHost(id: hostID) else {
            DebugLog.shared.log(.connect, "older-algorithms: host deleted in the editor → closing")
            teardown()
            connectFailure = nil
            state = .idle
            return .hostDeleted
        }
        guard host != before || passwordChanged else { return .unchanged }
        retryAfterHostEdit(host: host)
        return .retried
    }

    private func retryAfterHostEdit(host: Host) {
        lastSavedHost = host
        freshConnect(host: host)
    }

    // MARK: - Host record

    /// Find an existing saved host matching (hostName, user) or create + persist one.
    private func findOrCreateHost(hostName: String, port: Int, user: String) throws -> Host {
        let existing = try AppStores.shared.hosts.allHosts()
            .first { $0.hostName == hostName && ($0.port.value ?? 22) == port && $0.user.value == user }
        if let existing { return existing }
        let host = Host(id: UUID(), label: hostName, hostName: hostName,
                        user: .explicit(user), port: .explicit(port))
        try AppStores.shared.hosts.saveHost(host)
        return host
    }

    /// Present the confirm-and-connect sheet for a tapped ssh:// link. Parses the
    /// URL and silently ignores anything that isn't a usable ssh:// target, a tap
    /// never connects on its own (Phase-3c ssh:// link seam).
    func presentSSHLink(_ url: URL) {
        guard let target = parseSSHURL(url.absoluteString) else { return }
        presentedSheet = .quickConnect(target)
    }

    /// Find an existing saved host matching an ssh:// target, or create + persist one.
    /// A target without a user inherits the default user (`.inherit`).
    func hostForSSHTarget(_ target: SSHConnectTarget) throws -> Host {
        try Self.savedOrNewHost(for: target)
    }

    /// Find-or-create for a quick-connect target (`savedHost(for:in:)` /
    /// `newHost(for:id:)`); a new host is saved. Shared with the Hosts list's
    /// "Connect to user@host…".
    static func savedOrNewHost(for target: SSHConnectTarget) throws -> Host {
        if let existing = savedHost(for: target, in: try AppStores.shared.hosts.allHosts()) {
            return existing
        }
        let host = newHost(for: target, id: UUID())
        try AppStores.shared.hosts.saveHost(host)
        return host
    }

    // MARK: - Shell paths

    /// Run `tmux -V` over a one-shot exec and return its stdout (nil if nothing
    /// came back or the channel failed). Resolves when the exec channel closes. The
    /// open is bounded like the Mosh bootstrap's (`openBootstrapExec`): a channel that
    /// does not open in time (logged) counts as no version. Keeps at most
    /// `tmuxVersionProbeCaptureBytes` of output.
    private func probeTmuxVersion(conn: Connection) async -> String? {
        let sink = TerminalShellOutput()
        var capture = BoundedByteCapture(limit: tmuxVersionProbeCaptureBytes)
        sink.onBytes = { capture.append($0) }
        let done = AsyncStream<Void> { cont in
            sink.onExit = { _ in cont.yield(); cont.finish() }
        }
        guard let probeSession = await openBootstrapExec(conn: conn, command: "tmux -V", sink: sink,
                                                         logLabel: "probeTmuxVersion") else {
            DebugLog.shared.log(.tmux, "probeTmuxVersion: exec FAILED to open → nil")
            return nil
        }
        defer { Task { try? await probeSession.close() } }
        // Race the exec-channel close against a 2-second guard in case onExit
        // is never fired (e.g. some server implementations don't send channel EOF
        // on exec exit).
        await withTaskGroup(of: Void.self) { group in
            group.addTask {
                for await _ in done { break }
            }
            group.addTask {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
            }
            await group.next()
            group.cancelAll()
        }
        if capture.truncated {
            DebugLog.shared.log(.tmux, "probeTmuxVersion: output over \(capture.limit)B, dropped \(capture.droppedCount)B")
        }
        let text = String(decoding: capture.bytes, as: UTF8.self)
        DebugLog.shared.log(.tmux, "probeTmuxVersion: got \(text.isEmpty ? "EMPTY (nil)" : logServerText(text.trimmingCharacters(in: .whitespacesAndNewlines)))")
        return text.isEmpty ? nil : text
    }

    /// The sink for one SSH shell: forwards to `output` only while this session's
    /// generation is current (see `GenerationGatedShellOutput`).
    private func gatedShellOutput() -> GenerationGatedShellOutput {
        GenerationGatedShellOutput(target: output, generation: sessionGeneration.value,
                                   isCurrent: { [weak self] g in self?.sessionGeneration.isCurrent(g) ?? false })
    }

    /// Open a raw PTY shell: the original pre-tmux path. Sets `connection`,
    /// `session`, and `state = .shell`.
    private func openRawShell(conn: Connection) async throws {
        DebugLog.shared.log(.lifecycle, "openRawShell: opening PTY shell")
        let attempt = sessionGeneration.value
        let sess = try await conn.openShell(
            term: "xterm-256color", cols: 80, rows: 24, output: gatedShellOutput())
        guard sessionGeneration.isCurrent(attempt) else {
            try? await sess.close()
            throw CancellationError()
        }
        connection = conn
        session = sess
        rawWriter = SerialByteWriter(sink: ShellSessionSink(session: sess))
        installOutputTap()
        DebugLog.shared.log(.lifecycle, "openRawShell: shell opened, state=.shell")
        state = .shell
    }

    /// Tells the user tmux is not in use, unless they turned it off on purpose (then only
    /// the log hears about it).
    private func noteDegraded(_ reason: DegradeReason) {
        guard let banner = degradeBanner(reason) else {
            DebugLog.shared.log(.lifecycle, "banner:skipped tmux off on purpose (\(reason))")
            return
        }
        postBanner(banner)
    }

    /// Probe tmux on the authenticated connection and launch plain tmux or fall
    /// back to a degraded raw shell. This is the shared SSH tail of
    /// both `connect` methods, factored out so the Mosh pre-frame fallback can re-run
    /// it on the SAME retained connection (see `attachMoshIfPossible`).
    private func attachSSHShell(conn: Connection, host: Host, defaults: Defaults) async throws {
        // Gesture-driven plain tmux is the only tmux route: whether to attempt it
        // at all is a per-host/default choice (`resolveUseTmux`), not a debug gate.
        let useTmux = resolveUseTmux(host: host, defaults: defaults)
        let attempt = sessionGeneration.value
        let probe = useTmux ? await probeTmuxVersion(conn: conn) : nil
        // The user closed the screen while tmux was being probed: nothing to attach.
        guard sessionGeneration.isCurrent(attempt) else { throw CancellationError() }
        DebugLog.shared.log(.lifecycle, "attachSSHShell: useTmux=\(useTmux) probe=\(probe ?? "nil")")
        switch tmuxLaunchDecision(useTmux: useTmux, versionProbe: probe) {
        case .attach:
            self.tmuxSessionNameForConnection = resolveTmuxSessionName(host: host, defaults: defaults)
            try await attachPlainTmux(conn: conn)
        case .degrade(let reason):
            DebugLog.shared.log(.lifecycle, "attachSSHShell: decision=DEGRADE(\(String(describing: reason))) -> raw shell")
            noteDegraded(reason)
            try await openRawShell(conn: conn)
        }
        // Connected edge (raw SSH / gesture-tmux over SSH): a raw SSH session is
        // client-side, so it resumes by PROMPTING (transport = .ssh, no secret). The
        // tmux session name always rides so a confirmed fresh reconnect lands back
        // in the same session via the plain-tmux launch (attach-or-create).
        // Runs on the main actor (async method on a @MainActor class), no wrap needed.
        captureResume(host: host, transport: .ssh,
                      endpoint: (host: host.hostName, port: resolvePort(host: host, defaults: defaults)),
                      secret: nil)
        settleReplacedResumeRecord(after: .connected)
        postLostSessionNoticeIfPending()
    }

    // MARK: - tmux control channel

    /// The control channel for the tmux session on screen, created on first use and
    /// kept for the session (its SSH channel comes and goes).
    @discardableResult
    private func ensureTmuxControl(base: String) -> TmuxControlChannel {
        if let control = tmuxControl, control.baseSession == base { return control }
        tmuxControl?.end()
        let control = TmuxControlChannel(baseSession: base)
        control.onDropped = { [weak self] _ in
            self?.showNotice("Reconnecting to tmux. Try that again in a moment.")
        }
        control.onClosed = { [weak self] loss in self?.tmuxControlLost(loss) }
        control.onReady = { [weak self] in
            self?.tmuxControlRestart.noteReady()
            self?.syncTmuxLightMode()
            self?.startInlineImages()
        }
        tmuxControl = control
        return control
    }

    /// Starts the hidden client that brings inline pictures in under Mosh. Over SSH they
    /// arrive with the rest of the screen.
    private func startInlineImages() {
        guard moshSession != nil, let conn = tmuxControlConnection, let control = tmuxControl else { return }
        inlineImages.onPicture = { [weak self] picture in self?.output.onBytes?(picture) }
        inlineImages.onAttached = { [weak self, weak control] in
            guard let self, let control else { return }
            self.requestPictures(from: control)
        }
        inlineImages.start(conn: conn, baseSession: control.baseSession)
    }

    /// Pictures drawn before the hidden client attached never reached it: asks the panes that
    /// show picture boxes to send them again. Looks again a little later when nothing came,
    /// since the screen itself may still be on its way.
    private func requestPictures(from control: TmuxControlChannel, attempt: Int = 1) {
        Task { [weak self, weak control] in
            try? await Task.sleep(nanoseconds: UInt64(attempt) * 700_000_000)
            guard let self, let control, control === self.tmuxControl, control.isReady,
                  !self.inlineImages.receivedPicture, let view = self.mountedTerminalView else { return }
            let cells = view.viewportCellTexts()
            if cells.contains(where: { $0.contains(where: isPictureCell) }) {
                var request = TmuxControlRequest(label: "pictureLayout") { session in
                    tmuxPaneLayoutQuery(session: session).map { [$0] } ?? []
                }
                request.reply = { [weak control] reply in
                    guard let control, !reply.isError, let layout = parseTmuxPaneLayout(reply.lines) else { return }
                    let commands = tmuxPanesShowingPictures(cells, layout: layout)
                        .compactMap { tmuxResendPicturesCommand(paneID: $0) }
                    DebugLog.shared.log(.tmux, "img:resend attempt=\(attempt) panes=\(commands.count)")
                    guard !commands.isEmpty else { return }
                    control.perform(TmuxControlRequest(label: "resendPictures") { _ in commands })
                }
                control.perform(request)
            }
            if attempt < 3 { self.requestPictures(from: control, attempt: attempt + 1) }
        }
    }

    /// The terminal's theme turned light or dark (or the session came on screen).
    func setTerminalIsLight(_ isLight: Bool) {
        terminalIsLight = isLight
        syncTmuxLightMode()
    }

    /// Tells tmux whether this device shows a light theme (`TmuxLightMode.swift`), for
    /// tmux configs that color their status line by it. Only over a ready control channel:
    /// it never opens one, and `onReady` runs it again, as does every title while light
    /// (`noteTerminalTitle`). Asks again a few times while no client of this device is known.
    private func syncTmuxLightMode(attempt: Int = 1) {
        queryTmuxClients(label: "lightMode") { [weak self] control, clients in
            guard let self, let isLight = self.terminalIsLight else { return }
            let update = tmuxLightModeUpdate(clients, isLight: isLight)
            DebugLog.shared.log(.tmux, decisionLine(
                "ctl:lightMode", inputs: [("light", "\(isLight)"), ("attempt", "\(attempt)")],
                outputs: [("update", "\(update)")], reason: nil))
            switch update {
            case .unchanged: break
            case .send(let command):
                control.perform(TmuxControlRequest(label: "lightModeSet") { _ in [command] })
            case .clientUnknown:
                guard attempt < 4 else { return }
                Task { [weak self] in
                    try? await Task.sleep(nanoseconds: 1_000_000_000)
                    self?.syncTmuxLightMode(attempt: attempt + 1)
                }
            }
        }
    }

    /// Lists the tmux server's clients over the control channel. False, with `done` never
    /// called, when the channel is not ready.
    @discardableResult
    private func queryTmuxClients(label: String,
                                  done: @escaping @MainActor (TmuxControlChannel, TmuxClients) -> Void) -> Bool {
        guard let control = tmuxControl, control.isReady,
              let query = tmuxClientListQuery(token: TmuxClientToken.current) else { return false }
        var request = TmuxControlRequest(label: label) { _ in [query] }
        request.reply = { [weak control] reply in
            guard let control, !reply.isError else { return }
            done(control, parseTmuxClients(reply.lines, session: control.baseSession))
        }
        control.perform(request)
        return true
    }

    /// The terminal shrank and went back to the size the server knows, which blanks the
    /// rows below the cursor (`ResizeDebounce.takeShrankAndReturned`): ask for a full
    /// redraw. A raw SSH shell has no way to ask for one.
    func redrawAfterTransientResize() {
        if let moshSession {
            DebugLog.shared.log(.tmux, "sizing:transient shrink → redraw via mosh")
            moshSession.writeInput(Data([0x1e, 0x0c]))   // as in `reattachMosh`
            return
        }
        let asked = queryTmuxClients(label: "redraw") { control, clients in
            // With the session open twice, which client is this screen's is not known:
            // redraw both.
            let commands = clients.own.compactMap { tmuxRedrawCommand(clientName: $0.name) }
            guard !commands.isEmpty else {
                DebugLog.shared.log(.tmux, "sizing:transient shrink → no redraw, tmux client unknown")
                return
            }
            control.perform(TmuxControlRequest(label: "redrawClient") { _ in commands })
        }
        DebugLog.shared.log(.tmux, "sizing:transient shrink → redraw via tmux asked=\(asked)")
    }

    /// Starts the control channel on an authenticated `conn`, unless the channel is
    /// stopped or ended (`tmuxControlEpoch`) before the start runs.
    private func startTmuxControl(conn: Connection, base: String, origin: String, since: TimeInterval) {
        tmuxControlConnection = conn
        let control = ensureTmuxControl(base: base)
        control.noteStarting()
        let epoch = tmuxControlEpoch.value
        Task { [weak self] in
            guard let self, self.tmuxControlEpoch.isCurrent(epoch) else { return }
            await control.start(conn: conn, origin: origin, since: since)
        }
    }

    /// Every tmux gesture: run (or hold) it on the control channel, starting the
    /// channel when none is running and no reconnect is already scheduled (it closed
    /// on its own, or never started). That forced start counts against the reconnect
    /// cap like any other. Once gestures are unavailable (`tmuxControlRestart` gave up,
    /// and said so once) a gesture is dropped at once: holding it would only end in a
    /// "reconnecting" notice that is not true. The exception: after the reconnects ran
    /// out, a gesture may still force one attempt at most once per
    /// `TmuxControlRestartPolicy.gestureRetrySeconds` (`beginGestureAttempt`); only that
    /// gesture waits for it, and gestures made while it opens are dropped. The give-up
    /// notice is not repeated.
    private func performTmux(_ request: TmuxControlRequest) {
        autoSpace.disarm()   // a gesture may move to another pane: a later `.` must not DEL there
        let base = tmuxSessionNameForConnection
        guard isValidTmuxSessionName(base) else { return }
        if let reason = tmuxControlRestart.unavailable {
            if reason == .retriesExhausted, let control = tmuxControl, control.baseSession == base,
               control.isRunning {
                // The attempt a gesture forced is still opening: only that gesture waits,
                // so a slow attempt cannot keep posting the "reconnecting" notice.
                DebugLog.shared.log(.tmux, "ctl:gesture \(request.label) dropped forced-attempt-opening")
                return
            }
            guard state == .shell, tmuxControlRestartTask == nil,
                  let control = tmuxControl, control.baseSession == base,
                  tmuxControlRestart.beginGestureAttempt(now: ProcessInfo.processInfo.systemUptime) else {
                DebugLog.shared.log(.tmux, "ctl:gesture \(request.label) dropped unavailable=\(reason)")
                return
            }
            DebugLog.shared.log(.tmux, "ctl:gesture \(request.label) forces an attempt unavailable=\(reason)")
            control.perform(request)
            openTmuxControl(control, origin: "gesture-retry")
            return
        }
        let control = ensureTmuxControl(base: base)
        control.perform(request)
        if !control.isRunning, tmuxControlRestartTask == nil { restartTmuxControl(origin: "gesture") }
    }

    /// The control channel was lost (`TmuxControlLoss`): reconnect after the policy's
    /// backoff, or give up once with one notice and drop what is held. Nothing happens
    /// while no tmux is on screen or Mosh is suspended.
    private func tmuxControlLost(_ loss: TmuxControlLoss) {
        // No tmux on screen (missing, detached, degraded): nothing to reconnect for.
        guard state == .shell, !moshSuspendedForResume, plainTmux != nil else { return }
        let decision = tmuxControlRestart.noteLoss(loss)
        DebugLog.shared.log(.tmux, decisionLine(
            "ctl:lost", inputs: [("loss", Self.tmuxControlLossLabel(loss)),
                                 ("attempts", "\(tmuxControlRestart.attempts)")],
            outputs: [("decision", "\(decision)")], reason: nil))
        switch decision {
        case .retry(let seconds):
            tmuxControlRestartTask?.cancel()
            let delay = UInt64(seconds) * 1_000_000_000
            tmuxControlRestartTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: delay)
                guard let self, !Task.isCancelled else { return }
                self.tmuxControlRestartTask = nil
                self.restartTmuxControl(origin: "reconnect")
            }
        case .giveUp(let reason):
            tmuxControlRestartTask?.cancel(); tmuxControlRestartTask = nil
            tmuxControl?.dropHeld()
            showNotice(tmuxGesturesUnavailableNotice(reason))
        case .ignore:
            // Gestures were already unavailable: an attempt a gesture forced after the
            // give-up failed, so what it held has nothing left to wait for. Dropped
            // without a notice (the give-up already said so once).
            tmuxControl?.dropHeld()
        }
    }

    /// The scene became `.active`. A live SSH session's control channel rides the
    /// session's own connection, so no Mosh re-home or path change ever starts its
    /// reconnect policy over: once it gave up, gestures stayed off for good. Start over
    /// here, only after a give-up (`TmuxControlRestartPolicy.noteForeground`). Mosh is
    /// left to its re-home, which starts over itself, so a Face ID prompt the control
    /// sign-in raised (and the user cancelled) is not asked again at its own `.active`.
    /// No reconnect starts here; the next gesture forces one.
    func noteForegroundForTmuxControl() {
        guard state == .shell, moshSession == nil else { return }
        guard tmuxControlRestart.noteForeground() else { return }
        DebugLog.shared.log(.tmux, "ctl:foreground restart policy started over (gestures may reconnect)")
    }

    /// A loss for the logs: the kind, and for a close its exit status (server text, such
    /// as the stderr tail, is logged by the channel through `logServerText`).
    private static func tmuxControlLossLabel(_ loss: TmuxControlLoss) -> String {
        switch loss {
        case .closed(let status, _, _): return "closed(\(status.map { "\($0)" } ?? "none"))"
        case .openFailed: return "openFailed"
        case .signInFailed(let cancelled): return "signInFailed(cancelled=\(cancelled))"
        case .readyTimeout: return "readyTimeout"
        case .replyTimeout: return "replyTimeout"
        }
    }

    /// Reopens the control channel: over a fresh SSH connection under Mosh (the
    /// bootstrap connection does not survive a network change), else on the SSH
    /// session's own connection. Counts as an attempt (`TmuxControlRestartPolicy`);
    /// refused once the cap is reached or gestures are unavailable.
    private func restartTmuxControl(origin: String) {
        guard state == .shell, let control = tmuxControl, !control.isRunning else { return }
        guard tmuxControlRestart.beginAttempt() else {
            DebugLog.shared.log(.tmux, "ctl:reconnect refused origin=\(origin) attempts=\(tmuxControlRestart.attempts) unavailable=\(tmuxControlRestart.unavailable.map { "\($0)" } ?? "none")")
            return
        }
        openTmuxControl(control, origin: origin)
    }

    /// Opens `control` (not running) for an attempt the restart policy already allowed:
    /// over a fresh SSH connection under Mosh, else on the SSH session's own connection.
    private func openTmuxControl(_ control: TmuxControlChannel, origin: String) {
        let now = ProcessInfo.processInfo.systemUptime
        DebugLog.shared.log(.tmux, "ctl:reconnect origin=\(origin) attempt=\(tmuxControlRestart.attempts) mosh=\(moshSession != nil)")
        if moshSession != nil, let host = lastSavedHost {
            startTmuxControlFresh(host: host, base: control.baseSession, origin: origin, since: now)
        } else if moshSession == nil, let conn = connection {
            startTmuxControl(conn: conn, base: control.baseSession, origin: origin, since: now)
        } else {
            // Nothing to open it on: counts like a failed open, so this ends in the
            // give-up notice rather than in silence.
            DebugLog.shared.log(.tmux, "ctl:reconnect origin=\(origin) no connection to open on")
            tmuxControlLost(.openFailed)
        }
    }

    /// Opens a fresh SSH connection to `host` and starts the control channel on it. For
    /// Mosh, where the bootstrap connection is gone after a resume or a network change.
    /// Signs in the way a reconnect does (`reconnectCredential`): the password this
    /// session signed in with, else the stored one, else the keys (with the key's Face ID
    /// policy); prompts only if the normal sign-in would. Supersedes an earlier fresh
    /// connect still in flight; a stop or end (`tmuxControlEpoch`) makes it stale, and a
    /// stale one drops its connection without touching the channel.
    private func startTmuxControlFresh(host: Host, base: String, origin: String, since: TimeInterval) {
        let defaults = (try? AppStores.shared.hosts.defaults()) ?? Defaults()
        guard let user = try? resolveUser(host: host, defaults: defaults) else {
            DebugLog.shared.log(.tmux, "ctl:ssh skipped origin=\(origin) reason=userUnset")
            tmuxControlLost(.openFailed)
            return
        }
        let control = ensureTmuxControl(base: base)
        control.noteStarting()
        tmuxControlConnectTask?.cancel()
        tmuxControlEpoch.advance()
        let epoch = tmuxControlEpoch.value
        let port = resolvePort(host: host, defaults: defaults)
        let algorithms = resolveAlgorithmPolicy(host: host)
        let generation = sessionGeneration.value
        let credential = reconnectCredential(lastPassword: lastPassword,
                                             storedPassword: Self.storedPassword(for: host),
                                             hasUsableKey: Self.hasUsableKey(host: host, defaults: defaults))
        // No password to offer (keys only, or nothing): send none, as a reconnect does;
        // the server may still ask through keyboard-interactive.
        let password: String
        if case .password(let p) = credential { password = p } else { password = "" }
        tmuxControlConnectTask = Task {
            let verifier = TofuHostKeyVerifier(
                hostID: host.id, trust: AppStores.shared.trust,
                present: { [weak self] prompt in await self?.present(prompt) ?? false },
                notify: { [weak self] text in self?.showNotice(text) })
            do {
                let conn = try await SemicolynSSHCoreFFI.connect(
                    addr: "\(host.hostName):\(port)", allowLegacy: algorithms.allowLegacy,
                    allowDeprecated: algorithms.allowDeprecated,
                    keepalive: keepaliveConfig(host: host, defaults: defaults), verifier: verifier)
                // Suspended, stopped or superseded during the connect: no sign-in (and no
                // Face ID prompt) for a channel nobody wants now.
                guard tmuxControlConnectIsCurrent(epoch: epoch, generation: generation, control: control),
                      !Task.isCancelled else {
                    DebugLog.shared.log(.tmux, "ctl:ssh stale after connect origin=\(origin), dropped")
                    return
                }
                DebugLog.shared.log(.tmux, "ctl:ssh connected origin=\(origin) ms=\(Int((ProcessInfo.processInfo.systemUptime - since) * 1000))")
                let auth = try await authenticate(conn: conn, user: user, host: host, defaults: defaults,
                                                  password: password)
                let authMs = Int((ProcessInfo.processInfo.systemUptime - since) * 1000)
                guard tmuxControlConnectIsCurrent(epoch: epoch, generation: generation, control: control),
                      !Task.isCancelled else {
                    DebugLog.shared.log(.tmux, "ctl:ssh stale after sign-in origin=\(origin), dropped")
                    return
                }
                guard case .success = auth else {
                    let cancelled: Bool
                    if case .cancelled = auth { cancelled = true } else { cancelled = false }
                    DebugLog.shared.log(.tmux, "ctl:auth FAILED origin=\(origin) ms=\(authMs) cancelled=\(cancelled)")
                    control.failedToStart()
                    tmuxControlLost(.signInFailed(cancelled: cancelled))
                    return
                }
                DebugLog.shared.log(.tmux, "ctl:auth ok origin=\(origin) ms=\(authMs)")
                tmuxControlConnectTask = nil
                startTmuxControl(conn: conn, base: base, origin: origin, since: since)
            } catch let refusal as KeyAccessError {
                // The key's Face ID / passcode check was cancelled, failed or can't run: a
                // sign-in failure, not a network one. Retrying would only raise the prompt
                // again (and again), so gestures give up at once (`.signInFailed`).
                guard tmuxControlConnectIsCurrent(epoch: epoch, generation: generation, control: control) else {
                    DebugLog.shared.log(.tmux, "ctl:auth stale key access refused origin=\(origin), ignored")
                    return
                }
                let cancelled: Bool
                if case .cancelled = refusal { cancelled = true } else { cancelled = false }
                DebugLog.shared.log(.tmux, "ctl:auth key access refused origin=\(origin) cancelled=\(cancelled)")
                tmuxControlConnectTask = nil
                control.failedToStart()
                tmuxControlLost(.signInFailed(cancelled: cancelled))
            } catch {
                guard tmuxControlConnectIsCurrent(epoch: epoch, generation: generation, control: control) else {
                    DebugLog.shared.log(.tmux, "ctl:ssh stale FAILED origin=\(origin), ignored")
                    return
                }
                DebugLog.shared.log(.tmux, "ctl:ssh FAILED origin=\(origin) error=\(logServerText(String(describing: error)))")
                tmuxControlConnectTask = nil
                control.failedToStart()
                tmuxControlLost(.openFailed)
            }
        }
    }

    /// Whether a fresh control connect is still wanted: not stopped, ended or superseded
    /// (`tmuxControlEpoch`), not from a torn-down session, and for the channel on screen.
    private func tmuxControlConnectIsCurrent(epoch: UInt64, generation: UInt64,
                                             control: TmuxControlChannel) -> Bool {
        tmuxControlEpoch.isCurrent(epoch) && sessionGeneration.isCurrent(generation) && tmuxControl === control
    }

    /// The network path changed. Under Mosh the control channel rides its own SSH (TCP)
    /// connection, which does not survive the network coming back or traffic moving to
    /// another interface (Mosh itself roams): restart it now, with a full set of
    /// attempts, instead of waiting for a reply to time out. Held gestures stay held.
    private func noteNetworkPathForTmuxControl(_ path: NetworkPathSnapshot) {
        let previous = tmuxControlNetworkPath
        tmuxControlNetworkPath = path
        // The network came back or moved: also evidence for the state-resume liveness check.
        if tmuxControlShouldRestart(afterPathChangeFrom: previous, to: path) { networkPathChangeCount += 1 }
        guard tmuxControlShouldRestart(afterPathChangeFrom: previous, to: path),
              moshSession != nil, moshFirstFrameAt != nil, state == .shell, !moshSuspendedForResume,
              plainTmux != nil, tmuxControl != nil else { return }
        DebugLog.shared.log(.tmux, decisionLine(
            "ctl:pathChange",
            inputs: [("from", previous.map { "\($0.satisfied)/\($0.primaryInterface ?? "none")" } ?? "none"),
                     ("to", "\(path.satisfied)/\(path.primaryInterface ?? "none")")],
            outputs: [("restart", "true")], reason: "control TCP connection does not roam"))
        stopTmuxControl(reason: "pathChange")
        tmuxControlRestart.reset()
        restartTmuxControl(origin: "path")
    }

    /// Closes the control channel's SSH channel (backgrounding, a network change); the
    /// channel object and any held gestures stay for the re-home. Control work in
    /// flight (a scheduled reconnect, a fresh connect still signing in) is cancelled and
    /// made stale (`tmuxControlEpoch`).
    private func stopTmuxControl(reason: String) {
        tmuxControlRestartTask?.cancel(); tmuxControlRestartTask = nil
        tmuxControlConnectTask?.cancel(); tmuxControlConnectTask = nil
        tmuxControlEpoch.advance()
        tmuxControl?.stop(reason: reason)
        inlineImages.stop()
        tmuxControlConnection = nil
    }

    /// Ends the control channel for good (teardown, the session ended).
    private func endTmuxControl() {
        tmuxControlRestartTask?.cancel(); tmuxControlRestartTask = nil
        tmuxControlConnectTask?.cancel(); tmuxControlConnectTask = nil
        tmuxControlEpoch.advance()
        tmuxControlRestart = TmuxControlRestartPolicy()
        tmuxControl?.end()
        inlineImages.stop()
        tmuxControl = nil
        tmuxControlConnection = nil
    }

    // MARK: - Mosh path

    /// Run the `mosh-server` bootstrap over a one-shot exec and return its stdout
    /// (empty if nothing came back), or nil when the exec channel did not open: the open
    /// failed (its error is logged) or took longer than `MoshBootstrapLimits.openSeconds`
    /// (a half-dead link). Once open, resolves when the exec channel closes or
    /// `MoshBootstrapLimits.exitSeconds` pass, same race as `probeTmuxVersion`. Keeps
    /// at most `MoshBootstrapLimits.captureBytes` of output.
    private func captureMoshBootstrap(conn: Connection, command: String) async -> String? {
        let sink = TerminalShellOutput()
        var capture = BoundedByteCapture(limit: MoshBootstrapLimits.captureBytes)
        sink.onBytes = { capture.append($0) }
        let done = AsyncStream<Void> { cont in
            sink.onExit = { _ in cont.yield(); cont.finish() }
        }
        guard let sess = await openBootstrapExec(conn: conn, command: command, sink: sink) else { return nil }
        defer { Task { try? await sess.close() } }
        await withTaskGroup(of: Void.self) { group in
            group.addTask { for await _ in done { break } }
            group.addTask { try? await Task.sleep(for: .seconds(MoshBootstrapLimits.exitSeconds)) }
            await group.next(); group.cancelAll()
        }
        if capture.truncated {
            DebugLog.shared.log(.connect, "mosh: bootstrap output over \(capture.limit)B, dropped \(capture.droppedCount)B")
        }
        return String(decoding: capture.bytes, as: UTF8.self)
    }

    /// Opens the bootstrap's exec channel, giving up after
    /// `MoshBootstrapLimits.openSeconds`: the SSH channel open has no deadline of its
    /// own, so a link that stopped answering would otherwise hold the connect on
    /// "Connecting" indefinitely. Nil (logged) when the open throws or the deadline
    /// passes first; a channel that opens after the deadline is closed at once.
    /// `logLabel` names the exec in those log lines (the `tmux -V` probe uses it too).
    private func openBootstrapExec(conn: Connection, command: String, sink: TerminalShellOutput,
                                   logLabel: String = "mosh: bootstrap") async -> ShellSession? {
        let started = ProcessInfo.processInfo.systemUptime
        let box = BootstrapExecBox()
        let (results, deliver) = AsyncStream.makeStream(of: BootstrapExecOpen.self)
        let deadline = Task { @MainActor in
            try? await Task.sleep(for: .seconds(MoshBootstrapLimits.openSeconds))
            guard !Task.isCancelled else { return }
            deliver.yield(.timedOut)
        }
        Task { @MainActor in
            do {
                let opened = try await conn.openExec(command: command, term: "xterm-256color",
                                                     cols: 80, rows: 24, output: sink)
                guard !box.abandoned else {
                    DebugLog.shared.log(.connect, "\(logLabel) exec opened after the deadline → closed")
                    try? await opened.close()
                    return
                }
                box.session = opened
                deliver.yield(.opened)
            } catch {
                deliver.yield(.failed(String(describing: error)))
            }
        }
        var first = BootstrapExecOpen.timedOut
        for await result in results {
            first = result
            break
        }
        // Main-actor serialized with the opener: from here a late open closes its channel.
        box.abandoned = true
        deliver.finish()
        deadline.cancel()
        let ms = Int((ProcessInfo.processInfo.systemUptime - started) * 1000)
        if let session = box.session {
            return session   // opened (even if the deadline fired in the same instant)
        }
        switch first {
        case .failed(let error):
            DebugLog.shared.log(.connect, "\(logLabel) exec FAILED to open ms=\(ms) error=\(logServerText(error))")
        case .timedOut, .opened:
            DebugLog.shared.log(.connect, "\(logLabel) exec did not open within \(Int(MoshBootstrapLimits.openSeconds))s → gave up")
        }
        return nil
    }

    /// Attach a Mosh session on the authenticated connection: bootstrap mosh-server,
    /// decide, and either create a `MoshSession` or fall back to the SSH/tmux path
    /// with a banner. Returns true if a Mosh session was attached; false if it fell
    /// back (the caller then runs the existing tmux/raw branch).
    private func attachMoshIfPossible(conn: Connection, host: Host, defaults: Defaults) async -> Bool {
        // Both call sites are already inside `case .mosh:` of a `switch
        // resolveTransport(host:defaults:)`, so the transport picker (or its
        // legacy mosh.enabled migration) already decided Mosh is the transport
        // for this connection. No separate `resolveMoshEnabled` gate here.
        DebugLog.shared.log(.connect, "connect:mosh chosen by transport picker (resolveTransport==.mosh)")
        // DIRECT launch: with plain tmux on, mosh-server runs the tmux launch as its
        // SESSION COMMAND (`mosh-server new ... -- <plainTmuxDirectLaunchCommand>`)
        // instead of a login shell, so the user's interactive shell startup and the
        // typed/echoed launch line never appear. Before it, `tmux -V` runs on its own
        // exec over the same SSH connection (`probeTmuxVersion`, as SSH does; the
        // bootstrap's own output is untouched): a tmux below `minimumTmuxVersion` cannot
        // carry the gesture channel, so the session is a plain terminal, as over SSH
        // (`moshTmuxLaunchDecision`). No version in the probe (tmux not on the
        // non-interactive PATH) keeps the launch: the direct script then prints
        // `SEMICOLYN_NOTMUX` and execs the user's login shell; `onOutput` below falls
        // back ONCE to today's in-band launch typed into that shell (whose rc files may
        // add tmux to PATH). If that also fails, the reactive probe
        // (`evaluatePlainTmuxProbe`) degrades gracefully. Detaching/exiting tmux leaves
        // the user at their login shell.
        let wantsTmux = resolveUseTmux(host: host, defaults: defaults)
        var launchesTmux = wantsTmux
        var directLaunchCommand: String?
        moshDirectLaunchNonce = makeMoshLaunchNonce()
        let attempt = sessionGeneration.value
        if wantsTmux {
            self.tmuxSessionNameForConnection = resolveTmuxSessionName(host: host, defaults: defaults)
            DebugLog.shared.log(.lifecycle, "mosh: useTmux=ON session=\(tmuxSessionNameForConnection)")
            if isValidTmuxSessionName(tmuxSessionNameForConnection) {
                let probe = await probeTmuxVersion(conn: conn)
                // Closed while tmux was probed: leave quietly (the caller treats this as handled).
                guard sessionGeneration.isCurrent(attempt) else { return true }
                switch moshTmuxLaunchDecision(useTmux: true, versionProbe: probe) {
                case .attach:
                    directLaunchCommand = plainTmuxDirectLaunchCommand(sessionName: tmuxSessionNameForConnection,
                                                                       nonce: moshDirectLaunchNonce,
                                                                       clientToken: TmuxClientToken.current)
                    DebugLog.shared.log(.tmux, "mosh: direct launch session=\(tmuxSessionNameForConnection)")
                case .degrade(let reason):
                    DebugLog.shared.log(.tmux, "mosh: decision=DEGRADE(\(String(describing: reason))) → plain shell")
                    noteDegraded(reason)
                    launchesTmux = false
                }
            } else {
                DebugLog.shared.log(.tmux, "mosh: invalid tmux session name → plain shell")
                noteDegraded(.couldNotStart)
            }
        }
        let useTmux = launchesTmux
        moshDirectLaunch = directLaunchCommand != nil
        moshDirectLaunchFallbackSent = false
        moshDirectLaunchOutput = ""
        moshDirectLaunchFirstFrameAt = nil
        moshDirectLaunchAttached = false
        // Effective config for the argv (port range, server path, prediction mode).
        // resolveOptional honors Inherited three-state (NOT host.mosh.value).
        let cfg = resolveOptional(host.mosh, defaults.mosh) ?? MoshConfig(enabled: true)
        // Offer the user's own locale first (privacy audit P-L3). mosh-server only uses it
        // when its login locale isn't UTF-8, and then refuses one that isn't installed, so
        // fall back to the next candidate while it says so.
        let locales = moshLocaleCandidates(languageCode: Locale.current.language.languageCode?.identifier,
                                           regionCode: Locale.current.region?.identifier)
        moshSetupFailureReason = nil
        var stdout = ""
        var execOpened = true
        for locale in locales {
            let command = moshServerCommand(cfg, locale: locale, sessionCommand: directLaunchCommand)
                .joined(separator: " ")
            guard let out = await captureMoshBootstrap(conn: conn, command: command) else {
                execOpened = false
                break
            }
            stdout = out
            guard moshNeedsLocaleRetry(stdout) else { break }
            DebugLog.shared.log(.connect, "mosh: server refused locale \(locale), trying the next one")
        }
        // Closed while the bootstrap ran: leave quietly (the caller treats this as handled).
        guard sessionGeneration.isCurrent(attempt) else { return true }
        // The exec never opened, so mosh-server never ran: say that, not "not installed".
        guard execOpened else {
            DebugLog.shared.log(.connect, "mosh: bootstrap exec did not open → Mosh setup failure")
            moshSetupFailureReason = moshBootstrapNotRunReason
            return false
        }
        DebugLog.shared.log(.connect, "mosh: bootstrap captured \(stdout.count)B")
        switch moshBranchOutcome(stdout: stdout, enabled: true) {
        case let .mosh(port, key):
            DebugLog.shared.log(.connect, "mosh: bootstrap OK port=\(port) keyLen=\(key.count) → starting UDP session")
            // mosh-client's getaddrinfo uses AI_NUMERICHOST (numeric IP only, NO DNS),
            // so it needs a numeric IP. Use the address the SSH socket reached (the
            // verified server, security audit L2); only without one (jump host) resolve
            // host.hostName. If neither works, fall back to SSH with a clear reason.
            let peerIP = conn.peerIp()
            guard let moshIP = moshTargetAddress(peerIP: peerIP, hostName: host.hostName,
                                                 resolve: MoshHostResolver.numericAddress) else {
                DebugLog.shared.log(.connect, "mosh: could not resolve \(logHost(host.hostName)) to an IP → SSH fallback")
                moshSetupFailureReason = moshUnresolvedReason(hostName: host.hostName)
                return false
            }
            DebugLog.shared.log(.connect, decisionLine(
                "mosh:target",
                inputs: [("host", logHost(host.hostName)), ("peer", peerIP.map(logHost) ?? "none")],
                outputs: [("ip", logHost(moshIP))],
                reason: moshIP == peerIP ? "ssh peer IP" : "DNS (no usable peer IP)"))
            let predict = cfg.predictionMode?.rawValue ?? "adaptive"
            // Seeded at 80×24: the terminal view hasn't laid out yet at connect time,
            // so the real grid isn't known here. The first debounced resize from
            // TerminalScreen (via setMoshClientSize) corrects it once layout happens,
            // and mosh reflows. FUTURE (item #5 Q2(b)): to skip the brief 80×24 first
            // frame, track the last-known terminal grid on the VM and pass it here.
            let sess = MoshSession(ip: moshIP, port: String(port), key: key,
                                   cols: 80, rows: 24, predictMode: predict)
            // Predictor learning gate: with `always` prediction mosh-client draws
            // unconfirmed keystrokes, so a grid read at Enter proves nothing.
            moshPredictAlways = (cfg.predictionMode == .always)
            installOutputTap()
            // Reset the handshake gate: onEnd before the first frame means the UDP
            // handshake never completed → fall back to SSH on the retained connection;
            // onEnd after a frame is a genuine mid-session exit → crash banner.
            moshFirstFrameSeen = false
            // Route Mosh output through the SAME buffered entry point as the Rust
            // SSH path (`output.onOutput`) rather than calling the stored `onBytes`
            // sink directly. Mosh's first framebuffer diff is emitted synchronously
            // during `sess.start()`, before `state = .shell` triggers SwiftUI's
            // `makeUIView`, which is what installs the render sink, so a direct
            // `onBytes?` call would silently drop that frame (nil sink → no-op) and
            // leave the terminal permanently blank. `onOutput` appends to the
            // `PendingOutputBuffer`, which replays on sink-install, and feeds the
            // predictor output tap (`installOutputTap` above).
            // Callbacks from a session a Reconnect already replaced are dropped.
            let moshGeneration = sessionGeneration.value
            sess.onOutput = { [weak self] data in
                guard let self, self.sessionGeneration.isCurrent(moshGeneration) else { return }
                self.output.onOutput(data: data)
                // Connecting overlay: runs after the probe accumulation below (on every
                // exit path) so the sentinel check sees this chunk.
                defer { self.noteConnectOverlayOutput() }
                // Direct launch: tmux was not on mosh-server's non-interactive PATH, so the
                // script printed `SEMICOLYN_NOTMUX_<nonce>` and exec'd the user's login
                // shell. Fall back ONCE to the in-band launch typed into that shell. The
                // pure `shouldFireMoshDirectLaunchFallback` requires this connection's
                // exact nonce'd marker, no attach evidence yet, and the first frame under
                // `moshDirectLaunchFallbackWindowSeconds` old, so screen content inside a
                // working tmux session can never type a launch line into the foreground
                // program. Checked BEFORE the probe accumulation, which stops once the
                // sentinel (printed before the marker) is seen. Returns without adding
                // this chunk to the re-armed probe buffer: it carries the DIRECT launch's
                // sentinel, which must not count as the in-band launch's.
                if self.moshDirectLaunch, !self.moshDirectLaunchFallbackSent,
                   !self.moshDirectLaunchAttached,
                   self.moshDirectLaunchOutput.utf8.count < 16384 {
                    self.moshDirectLaunchOutput += String(decoding: data, as: UTF8.self)
                    let now = ProcessInfo.processInfo.systemUptime
                    let input = MoshDirectLaunchFallbackInput(
                        output: self.moshDirectLaunchOutput,
                        nonce: self.moshDirectLaunchNonce,
                        alreadyFired: self.moshDirectLaunchFallbackSent,
                        attached: self.moshDirectLaunchAttached,
                        secondsSinceFirstFrame: now - (self.moshDirectLaunchFirstFrameAt ?? now))
                    if shouldFireMoshDirectLaunchFallback(input) {
                        DebugLog.shared.log(.tmux, moshDirectLaunchFallbackLogLine(input, fire: true))
                        self.moshDirectLaunchFallbackSent = true
                        self.moshDirectLaunchOutput = ""
                        DebugLog.shared.log(.tmux, "mosh: direct launch printed SEMICOLYN_NOTMUX (tmux not on non-interactive PATH) → in-band launch fallback in login shell session=\(self.tmuxSessionNameForConnection)")
                        self.startMoshPlainTmuxLaunch(sess: sess, typeInBandLaunch: true)
                        return
                    }
                }
                // Reactive tmux-missing detector (see `evaluatePlainTmuxProbe`): accumulate
                // per `shouldAccumulatePlainTmuxProbe`.
                guard self.shouldAccumulatePlainTmuxProbe else { return }
                self.plainTmuxProbeBuffer += String(decoding: data, as: UTF8.self)
                self.evaluatePlainTmuxProbe()
            }
            sess.onFirstFrame = { [weak self] in
                guard let self, self.sessionGeneration.isCurrent(moshGeneration) else { return }
                // Frames are flowing: the UDP path is up. `moshFirstFrameSeen` is no
                // longer the exit discriminator (that's reason+elapsed now), but it
                // still records that a frame arrived; cancelling the watchdog here is
                // the important effect, the loop signalled life, so don't SSH-fall-back.
                DebugLog.shared.log(.connect, "mosh: onFirstFrame, UDP handshake up, frames flowing")
                self.moshFirstFrameSeen = true
                self.moshFirstFrameAt = Date()
                self.moshWaiting = false
                self.moshWatchdog?.cancel(); self.moshWatchdog = nil
                DebugLog.shared.log(.connect, "mosh: watchdog cancelled (onFirstFrame)")
                // Start the plain-tmux launch (attach-or-create) now that frames are
                // flowing. DIRECT launch: mosh-server is already running it as the session
                // command, so only the app side runs (controller, probe, overlay) and
                // nothing is typed. Otherwise type it IN-BAND into the login shell.
                // Guarded by `moshPlainTmuxLaunchSent` (idempotency; `onFirstFrame` is
                // documented once-only, but this makes the launch robust either way).
                // Use the captured `sess` (not `self.moshSession`): `onFirstFrame` can
                // fire SYNCHRONOUSLY during `sess.start()` below (see the `onOutput`
                // comment above), before `moshSession = sess` runs, so `self.moshSession`
                // may still be nil at this instant.
                if useTmux, !self.moshPlainTmuxLaunchSent,
                   isValidTmuxSessionName(self.tmuxSessionNameForConnection) {
                    self.moshPlainTmuxLaunchSent = true
                    self.startMoshPlainTmuxLaunch(sess: sess, typeInBandLaunch: !self.moshDirectLaunch)
                }
                if useTmux, isValidTmuxSessionName(self.tmuxSessionNameForConnection) {
                    self.startTmuxControl(conn: conn, base: self.tmuxSessionNameForConnection,
                                          origin: "connect", since: ProcessInfo.processInfo.systemUptime)
                }
                // Connected edge: persist the resume record. Reattach endpoint is the
                // Mosh server (the IP this session used + UDP port, so a cold reattach
                // skips DNS too); secret is the MOSH_KEY. Runs AFTER the
                // plain-tmux install above so `resumeTmuxName` (the installed or pending
                // controller) carries the name for a plain-tmux Mosh session, and the tmux session name RIDES
                // the record so a cold reattach lands back in the tmux session rather
                // than a raw shell (device bug 2026-09-04: Mosh resume captured tmux=false).
                self.captureResume(host: host, transport: .mosh,
                                   endpoint: (host: moshIP, port: port),
                                   secret: Data(key.utf8))
                self.settleReplacedResumeRecord(after: .connected)
                self.postLostSessionNoticeIfPending()
            }
            // Stamp the start time BEFORE the onEnd closure literal so the closure can
            // capture it (Swift resolves captures at declaration order, not runtime).
            // The session can't fire onEnd before sess.start() below, so this is the
            // true session-start instant. Monotonic clock (systemUptime).
            let moshStartedAt = ProcessInfo.processInfo.systemUptime
            sess.onEnd = { [weak self] reason in
                guard let self, self.sessionGeneration.isCurrent(moshGeneration) else {
                    DebugLog.shared.log(.connect, "mosh: onEnd from a replaced session → ignored")
                    return
                }
                self.moshWatchdog?.cancel(); self.moshWatchdog = nil
                self.moshWaiting = false
                // The watchdog may have already resolved this session (attached SSH)
                // via an onEnd dispatch that was enqueued before the watchdog niled it.
                // Bail so we don't clobber the watchdog's SSH shell with a stale banner.
                if self.moshResolved {
                    DebugLog.shared.log(.connect, "mosh: onEnd after watchdog already resolved → ignored")
                    return
                }
                self.moshResolved = true
                DebugLog.shared.log(.connect, "mosh: onEnd firstFrameSeen=\(self.moshFirstFrameSeen) reason=\(reason.map(logServerText) ?? "nil")")
                let elapsed = ProcessInfo.processInfo.systemUptime - moshStartedAt
                switch moshExitDecision(reason: reason, elapsed: elapsed) {
                case .crashBanner:
                    self.moshSession?.stop()
                    self.moshSession = nil
                    self.moshFirstFrameSeen = false
                    // Mid-flight error: the session broke, the MOSH_KEY is likely stale.
                    // Clear the resume record (this path does NOT call teardown).
                    self.clearResume()
                    DebugLog.shared.log(.connect, "mosh: exit crashBanner (elapsed=\(String(format: "%.2f", elapsed))s) → session ended (crashed)")
                    self.endSession(classifyMoshEnd(reason: reason))
                    return
                case .ended:
                    // Clean exit (rc == 0). v1: surface via the same session-ended state
                    // as a clean tmux exit (no alarming "crashed" copy needed).
                    self.moshSession?.stop()
                    self.moshSession = nil
                    self.moshFirstFrameSeen = false
                    // Session over (clean exit): clear the resume record (no teardown here).
                    self.clearResume()
                    DebugLog.shared.log(.connect, "mosh: exit ended (clean, elapsed=\(String(format: "%.2f", elapsed))s) → session ended")
                    self.endSession(.cleanExit)
                    return
                case .fallbackSSH:
                    self.moshSession?.stop()
                    self.moshSession = nil
                    // Surface the REAL reason captured from mosh's stderr (e.g.
                    // "Mosh failed: Crypto: …, using SSH") when we have it; the bridge
                    // falls back to a generic string only when nothing was captured.
                    self.postBanner(moshFallbackBanner(text: moshFellBackToSSHText(detail: reason)))
                    DebugLog.shared.log(.connect, "mosh: exit fallbackSSH (elapsed=\(String(format: "%.2f", elapsed))s) → SSH fallback")
                    // The Mosh session the overlay was covering is gone.
                    self.evaluateConnectReveal(sessionEnded: true)
                    Task { [weak self] in
                        guard let self else { return }
                        do {
                            try await self.attachSSHShell(conn: conn, host: host, defaults: defaults)
                        } catch {
                            DebugLog.shared.log(.connect, "mosh: SSH fallback THREW \(logServerText(String(describing: error))) → .failed")
                            guard self.sessionGeneration.isCurrent(moshGeneration) else { return }
                            self.state = .failed(String(describing: error))
                        }
                    }
                }
            }
            DebugLog.shared.log(.connect, "mosh: sess.start(), UDP session launching, state=.shell")
            moshFirstFrameAt = nil
            // Until the first frame (or the watchdog) the terminal is blank: say so.
            moshWaiting = true
            sess.start()
            moshSession = sess
            connection = conn
            moshWatchdog = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 10_000_000_000)   // 10s watchdog window
                guard !Task.isCancelled, let self else { return }
                // No onFirstFrame/onEnd cancelled us → the loop signalled no life.
                guard case .fallbackSSH = moshWatchdogAction(sawAnyCallback: false) else { return }
                // Claim the resolution before the attachSSHShell suspension point so a
                // late onEnd (enqueued before we niled the callback) bails instead of
                // clobbering this SSH shell.
                if self.moshResolved { return }
                self.moshResolved = true
                DebugLog.shared.log(.connect, "mosh: watchdog fired (no frame/exit in 10s) → SSH fallback")
                self.moshSession?.stop()
                self.moshSession = nil
                self.moshWaiting = false
                self.postBanner(moshFallbackBanner(text: moshFellBackToSSHText(detail: nil)))
                do {
                    try await self.attachSSHShell(conn: conn, host: host, defaults: defaults)
                } catch {
                    DebugLog.shared.log(.connect, "mosh: watchdog SSH fallback THREW \(logServerText(String(describing: error))) → .failed")
                    guard self.sessionGeneration.isCurrent(moshGeneration) else { return }
                    self.state = .failed(String(describing: error))
                }
            }
            state = .shell
            return true
        case let .fallback(reason):
            DebugLog.shared.log(.connect, "mosh: bootstrap FALLBACK (\(reason)) → caller runs SSH/tmux")
            moshSetupFailureReason = reason   // the callers show it on the failure screen
            return false
        }
    }

    /// The app side of a fresh Mosh plain-tmux launch: install the gesture controller,
    /// arm the reactive tmux-missing probe, raise the connecting overlay and, when
    /// `typeInBandLaunch`, type the in-band launch (attach-or-create) into the login
    /// shell. Called from `onFirstFrame` (`typeInBandLaunch` false under the direct
    /// launch, where mosh-server already runs it) and once from `onOutput` when the
    /// direct launch reports tmux missing from its PATH (the in-band fallback). Takes the
    /// captured `sess`, since `moshSession` may still be nil during `sess.start()`.
    private func startMoshPlainTmuxLaunch(sess: MoshSession, typeInBandLaunch: Bool) {
        let name = tmuxSessionNameForConnection
        if typeInBandLaunch {
            DebugLog.shared.log(.tmux, "mosh: plainTmux in-band launch \(PlainTmuxController.launchCommand(sessionName: name).prefix(60))")
        } else {
            DebugLog.shared.log(.tmux, "mosh: plainTmux direct launch running as the session command, nothing typed")
        }
        // Install the gesture controller NOW against the already-mounted view.
        // The raw `TerminalView` mounted before this UDP first-frame (it mounts
        // to receive Mosh output), so `TerminalScreen.makeUIView` already ran its
        // one-time `installPlainTmuxControllerIfNeeded` while the pending name was
        // still nil (a no-op) and never runs again. Setting the pending name here
        // and immediately calling `installPlainTmuxControllerIfMounted()` builds
        // the controller against the stashed view, so `vm.plainTmux != nil` and
        // the swipe/zoom/tap gestures route through it (device bug 2026-09-04:
        // Mosh gestures never installed -> swipe fell through to alt-screen
        // scroll). Idempotent on the fallback (controller already installed).
        plainTmuxSessionNamePendingInstall = name
        installPlainTmuxControllerIfMounted()
        // Arm the reactive tmux-missing probe: Mosh can't pre-probe
        // `tmux -V` (no pre-frame exec channel), so watch the first
        // ~2s of output and classify it (see `evaluatePlainTmuxProbe`).
        plainTmuxProbeArmed = true
        plainTmuxProbeBuffer = ""
        plainTmuxProbeResolved = false
        plainTmuxProbeWatchdog?.cancel()
        plainTmuxProbeWatchdog = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_000_000_000)   // 2s probe window
            // Cancelled (resolved, replaced by the in-band fallback's own watchdog, torn
            // down): this window is over and must not resolve the probe it no longer owns.
            guard let self, !Task.isCancelled, !self.plainTmuxProbeResolved else { return }
            // Window expired inconclusive: bias toward NOT tearing down a
            // working session (a false `.tmuxMissing` would be disruptive;
            // a missed one just leaves inert-but-harmless gestures).
            self.plainTmuxProbeResolved = true
            DebugLog.shared.log(.tmux, "mosh: plainTmux probe window expired inconclusive → assume started")
        }
        // The direct launch's marker scan is bounded from its first frame (now).
        if !typeInBandLaunch { moshDirectLaunchFirstFrameAt = ProcessInfo.processInfo.systemUptime }
        // Cover the login shell / typed launch until tmux paints (launch time = now).
        beginConnectOverlay(directLaunch: !typeInBandLaunch)
        guard typeInBandLaunch else { return }
        sess.writeInput(Data((PlainTmuxController.launchCommand(sessionName: name) + "\n").utf8))
    }

    /// Whether a Mosh session is currently driving the terminal. The view uses
    /// this to route its debounced resize to `setMoshClientSize` (Mosh has no
    /// `ShellSession`, so `TerminalScreen`'s default `session?.resize` is a no-op).
    /// Keeps the `MoshSession` object itself private.
    var isMoshActive: Bool { moshSession != nil }

    /// Push a new terminal size to the running Mosh session. No-op outside Mosh mode.
    func setMoshClientSize(cols: Int, rows: Int) { moshSession?.resizeCols(Int32(cols), rows: Int32(rows)) }

    /// Launch PLAIN tmux (driven per-host/default by `resolveUseTmux`)
    /// and feed its byte stream through the SAME raw single-terminal path
    /// `openRawShell` uses (`output`/`rawWriter`), so `TerminalScreen`/
    /// `RawTerminalContainer` need no structural change, only a gesture-callback
    /// wiring choice made at `makeUIView` time (see `TerminalScreen`). The
    /// `PlainTmuxController` itself is built lazily by `TerminalScreen.makeUIView`
    /// once the `TerminalView` mounts (`installPlainTmuxControllerIfNeeded`), which
    /// is only a mount signal now (no discovery, no view access); this method only
    /// launches the session and wires bytes.
    private func attachPlainTmux(conn: Connection) async throws {
        DebugLog.shared.log(.lifecycle, "attachPlainTmux: ENTER session=\(tmuxSessionNameForConnection)")
        guard isValidTmuxSessionName(tmuxSessionNameForConnection) else {
            DebugLog.shared.log(.lifecycle, "attachPlainTmux: invalid session name → degraded raw shell")
            noteDegraded(.couldNotStart)
            try await openRawShell(conn: conn)
            return
        }
        let startCmd = PlainTmuxController.launchCommand(sessionName: tmuxSessionNameForConnection)
        DebugLog.shared.log(.tmux, "attachPlainTmux: openExec startCmd=\(startCmd.prefix(60))")
        let attempt = sessionGeneration.value
        let sess = try await conn.openExec(command: startCmd, term: "xterm-256color",
                                           cols: 80, rows: 24, output: gatedShellOutput())
        guard sessionGeneration.isCurrent(attempt) else {
            try? await sess.close()
            throw CancellationError()
        }
        connection = conn
        session = sess
        rawWriter = SerialByteWriter(sink: ShellSessionSink(session: sess))
        plainTmuxSessionNamePendingInstall = tmuxSessionNameForConnection
        installOutputTap()
        state = .shell
        DebugLog.shared.log(.lifecycle, "attachPlainTmux: exec opened, state=.shell, awaiting tmux output")
        startTmuxControl(conn: conn, base: tmuxSessionNameForConnection,
                         origin: "connect", since: ProcessInfo.processInfo.systemUptime)
    }

    /// Set by `attachPlainTmux` to the launched session name, consumed once by
    /// `TerminalScreen.makeUIView` to construct `PlainTmuxController` against the
    /// freshly created `TerminalView` (nil = no plain-tmux install pending, either
    /// the gate is off or the controller is already installed).
    private(set) var plainTmuxSessionNamePendingInstall: String?

    /// The live raw `TerminalView`, stashed by `TerminalScreen.makeUIView` when it
    /// mounts. Lets a transport whose plain-tmux launch happens AFTER the view has
    /// mounted (Mosh launches in-band on `onFirstFrame`, unlike SSH which sets the
    /// pending name synchronously before `state = .shell`) install the controller
    /// against the already-mounted view via `installPlainTmuxControllerIfMounted()`,
    /// rather than relying on a second `makeUIView` that never comes. Weak: the view
    /// is owned by SwiftUI; we only borrow it to build the controller.
    private weak var mountedTerminalView: TerminalView?

    /// Record the mounted raw `TerminalView` (called from `TerminalScreen.makeUIView`).
    func setMountedTerminalView(_ view: TerminalView) { mountedTerminalView = view }

    /// Install `PlainTmuxController` against the already-mounted `TerminalView`, if any.
    /// Used by the Mosh `onFirstFrame` launch path, where the pending-install name is
    /// set AFTER `makeUIView` already ran its own (then-no-op) install. Idempotent via
    /// `installPlainTmuxControllerIfNeeded`'s `plainTmux == nil` guard; a no-op when the
    /// view hasn't mounted yet (then `makeUIView` will install once it does).
    func installPlainTmuxControllerIfMounted() {
        guard let view = mountedTerminalView else { return }
        installPlainTmuxControllerIfNeeded(screen: view)
    }

    /// Build and retain `PlainTmuxController` once the raw `TerminalView` has mounted,
    /// consuming `plainTmuxSessionNamePendingInstall`. Idempotent: a second call (e.g. a
    /// SwiftUI `makeUIView` re-invocation) is a no-op once `plainTmux` is set. `screen` is
    /// only the mount signal; the controller needs no view access.
    func installPlainTmuxControllerIfNeeded(screen: TerminalView) {
        guard plainTmux == nil, let name = plainTmuxSessionNamePendingInstall else { return }
        plainTmuxSessionNamePendingInstall = nil
        plainTmux = PlainTmuxController(
            sessionName: name,
            perform: { [weak self] request in self?.performTmux(request) })
        DebugLog.shared.log(.tmux, "plainTmux: controller installed session=\(name)")
        updateLearningPause()   // tmux now decides the pause from its title
    }

    /// Reactive tmux-missing detector for Mosh (see `attachMoshIfPossible`): it
    /// attaches a login shell with no pre-frame exec
    /// channel, so tmux viability can only be checked by watching the first
    /// output after the in-band plain-tmux launch (attach-or-create). Classifies the
    /// accumulated `plainTmuxProbeBuffer` via the pure Kit detector
    /// (`classifyTmuxLaunch`) and resolves at most once per session.
    /// `.tmuxMissing` tears down the gesture layer only, the raw shell underneath
    /// is already live (fed by the same `output.onOutput` this buffer reads from),
    /// so no separate raw-shell attach is needed here.
    private func evaluatePlainTmuxProbe() {
        guard !plainTmuxProbeResolved else { return }
        switch classifyTmuxLaunch(output: plainTmuxProbeBuffer) {
        case .tmuxMissing:
            plainTmuxProbeResolved = true
            plainTmuxProbeWatchdog?.cancel(); plainTmuxProbeWatchdog = nil
            DebugLog.shared.log(.tmux, "plainTmux probe: tmuxMissing → degrade to raw shell, drop gesture layer")
            noteDegraded(.tmuxNotFound)
            connectOverlayTmuxMissing = true   // this launch's verdict (see the overlay)
            plainTmuxSessionNamePendingInstall = nil
            plainTmux = nil
            updateLearningPause()   // raw shell: back to the alternate-screen rule
            // No tmux to drive: no control channel retrying against it, and a resume
            // must come back as the plain shell it is, not reinstall gestures.
            endTmuxControl()
            AppStores.shared.resume.dropTmux(sessionID: sessionID)
        case .tmuxStarted:
            plainTmuxProbeResolved = true
            plainTmuxProbeWatchdog?.cancel(); plainTmuxProbeWatchdog = nil
            DebugLog.shared.log(.tmux, "plainTmux probe: tmuxStarted → keep gesture layer")
        case .inconclusive:
            break   // keep accumulating until the watchdog window expires
        }
    }

    // MARK: - Connecting overlay

    /// Raise the "Connecting to <host>..." overlay at the plain-tmux launch: right before
    /// the in-band launch is written, or at the Mosh direct launch's first frame
    /// (`directLaunch`, which only changes the log line). Resets the reveal inputs, stamps
    /// the launch time and arms the `connectRevealTimeoutSeconds` backstop.
    private func beginConnectOverlay(directLaunch: Bool = false) {
        connectOverlayTimeout?.cancel()
        connectOverlayQuietCheck?.cancel(); connectOverlayQuietCheck = nil
        connectOverlayLaunchedAt = ProcessInfo.processInfo.systemUptime
        connectOverlaySentinelSeen = false
        connectOverlayLastOutputAt = nil
        connectOverlayMouseOn = false
        connectOverlayTmuxMissing = false
        connectOverlay = true
        DebugLog.shared.log(.connect, "connect:overlay up (\(directLaunch ? "direct" : "in-band") tmux launch)")
        connectOverlayTimeout = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(connectRevealTimeoutSeconds * 1_000_000_000))
            guard !Task.isCancelled, let self else { return }
            // The backstop must fire even if uptime reads a hair under the deadline
            // (clock granularity, device sleep): force the timeout reveal.
            self.evaluateConnectReveal(deadlineReached: true)
        }
    }

    /// Feed one output chunk to the overlay (Mosh `onOutput`, after the probe buffer
    /// was updated). The chunk that first carries the sentinel only marks it seen; every
    /// LATER chunk is post-sentinel output that restarts the quiet window.
    private func noteConnectOverlayOutput() {
        guard connectOverlay else { return }
        if !connectOverlaySentinelSeen {
            connectOverlaySentinelSeen = containsPlainTmuxLaunchSentinel(plainTmuxProbeBuffer)
        } else {
            connectOverlayLastOutputAt = ProcessInfo.processInfo.systemUptime
            connectOverlayQuietCheck?.cancel()
            connectOverlayQuietCheck = Task { [weak self] in
                // A hair past the window so the re-check lands on the reveal side of it.
                try? await Task.sleep(nanoseconds: UInt64((connectRevealQuietSeconds + 0.01) * 1_000_000_000))
                guard !Task.isCancelled, let self else { return }
                self.evaluateConnectReveal()
            }
        }
        evaluateConnectReveal()
    }

    // MARK: - Learning pause (privacy P-M6)

    /// A terminal title arrived. Under plain tmux, in `tmuxTitlesFormat`, it decides the
    /// learning pause (`learningPause(forTitle:)`, only while `titleTrust` holds). Every
    /// title counts, even one too malformed to display.
    func noteTerminalTitle(_ title: String) {
        titleLearningPause = learningPause(forTitle: title)
        let agent = isAgentTitle(title, agents: AppStores.shared.agentCommands())
        if agent != titleIsAgent {
            DebugLog.shared.log(.predictor, "predictor:agentPrompt \(agent) command=\(displayTitle(fromTmuxTitle: title))")
        }
        titleIsAgent = agent
        titleTrust.noteTitle(title)
        updateLearningPause()
        // tmux sends its title after the launch recorded this client (`plainTmuxAttach`), so
        // this catches a client the sync at `onReady` was too early for, also when another
        // client of this device was already known then. A dark client needs no entry.
        if terminalIsLight == true { syncTmuxLightMode() }
    }

    /// The launch's tmux client ended (`plainTmuxEndedMarker` in the output). Under Mosh
    /// the alternate screen stays on after tmux, so this is what stops the last tmux
    /// title from deciding the pause: learning then pauses on the alternate screen until
    /// a tmux title arrives again (privacy P-M6).
    private func noteTmuxEnded() {
        titleTrust.noteTmuxEnded()
        DebugLog.shared.log(.tmux, "tmux:ended marker seen, title trust revoked")
        updateLearningPause()
    }

    /// The mounted terminal entered or left its alternate screen (checked after each
    /// output feed). Counts without tmux, or when the tmux title is no longer trusted:
    /// leaving it means tmux detached or exited (see `TmuxTitleTrust`).
    func noteTerminalAlternateScreenChanged() {
        titleTrust.noteAlternateScreen(mountedTerminalView?.inputModes.isAlternateBuffer ?? false)
        refreshTmuxOnScreen()
        updateLearningPause()
    }

    /// The line the predictor sees: under trusted tmux with an AI agent in front, its
    /// prompt is prose (`promptLine`); otherwise the tracker's line as typed.
    private var predictorLine: PromptLine {
        promptLine(tracker.line, inAgent: titleIsAgent && plainTmux != nil && titleTrust.trusted)
    }

    /// The pause in effect right now (suggestions off, tmux title, or the terminal's own
    /// alternate screen).
    private func currentLearningPause() -> LearningPause? {
        let alternate = mountedTerminalView?.inputModes.isAlternateBuffer ?? false
        return resolvedLearningPause(tmuxAttached: plainTmux != nil && titleTrust.trusted,
                                     titlePause: titleLearningPause,
                                     alternateScreen: alternate,
                                     suggestionsShown: suggestionsShown)
    }

    /// Resolve the pause for this session (tmux title, or the terminal's own alternate
    /// screen without tmux) and send it to the predictor when it changed.
    private func updateLearningPause() {
        let pause = currentLearningPause()
        guard let predictor, pause != appliedLearningPause else { return }
        appliedLearningPause = pause
        Task { await predictor.setLearningPause(pause) }
    }

    /// "Show suggestions" (Settings > Keyboard & Shortcuts). Off hides the strip and, through the
    /// `.suggestionsOff` learning pause, stops all learning.
    private var suggestionsShown: Bool {
        AppStores.shared.keybarSettings.settings.showSuggestions
    }

    /// Watches the "Show suggestions" setting for the life of this view model. Driven by the
    /// store itself, not by a view, so turning suggestions off in Settings stops learning at
    /// once even while the keyboard (and so the keybar's views) is hidden.
    private var suggestionsObserver: AnyCancellable?

    private func observeSuggestionsSetting() {
        guard suggestionsObserver == nil else { return }
        suggestionsObserver = AppStores.shared.keybarSettings.$settings
            .map(\.showSuggestions)
            .removeDuplicates()
            .dropFirst()
            // `@Published` emits before the value is stored; hop to the next main-queue turn
            // so `suggestionsShown` reads the new value.
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                MainActor.assumeIsolated { self?.suggestionsSettingChanged() }
            }
    }

    /// The "Show suggestions" setting changed. Applies the learning pause at once and,
    /// when turned off, drops any chips on screen.
    private func suggestionsSettingChanged() {
        DebugLog.shared.log(.predictor, "predictor:suggestions shown=\(suggestionsShown)")
        // A toggle is a context break: words typed on either side of it must not join into
        // one learned line (words typed while off must never be recorded after turning on).
        pendingLineTokens.removeAll(keepingCapacity: true)
        acceptedThisLine.removeAll()
        slipsThisLine.removeAll()
        lineSegmentRows.reset()
        passwordDetector.resetLine()
        predictorLineGeneration += 1
        updateLearningPause()
        if suggestionsShown {
            refreshPredictorSuggestions()
        } else {
            clearPredictorChips()
        }
    }

    /// The mounted terminal's mouse reporting changed (`TerminalScreen`'s mode hook). Only
    /// meaningful while the overlay is up: tmux turning mouse mode on means it attached.
    func noteTerminalMouseMode(on: Bool) {
        refreshTmuxOnScreen()
        // tmux turned mouse mode on: the Mosh direct launch attached, so stop its marker
        // scan (checked before the overlay guard; the overlay may already be down).
        if on, moshDirectLaunch { moshDirectLaunchAttached = true }
        guard connectOverlay else { return }
        connectOverlayMouseOn = on
        evaluateConnectReveal()
    }

    /// Ask the pure `connectRevealDecision` whether to lower the overlay; on a reveal,
    /// lower it, cancel its timers and log the decision line once. `sessionEnded` is
    /// passed by the end paths (teardown, `.idle`/`.failed`, crash banner).
    /// `deadlineReached` is passed only by the timeout Task: when the decider would keep
    /// covering, it reveals with `.timeout` anyway. No-op while the overlay is down.
    private func evaluateConnectReveal(sessionEnded: Bool = false, deadlineReached: Bool = false) {
        guard connectOverlay else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let input = ConnectRevealInput(
            sentinelSeen: connectOverlaySentinelSeen,
            secondsSinceLastOutput: connectOverlayLastOutputAt.map { now - $0 },
            mouseModeOn: connectOverlayMouseOn,
            tmuxMissing: connectOverlayTmuxMissing,
            sessionEnded: sessionEnded,
            secondsSinceLaunch: now - connectOverlayLaunchedAt)
        guard let reason = connectRevealDecision(input) ?? (deadlineReached ? ConnectRevealReason.timeout : nil) else { return }
        // A mouse-mode reveal is attach evidence: stop the direct launch's marker scan.
        // Not `sentinelQuiet` (no proof tmux attached; it could suppress the fallback).
        if moshDirectLaunch, reason == .mouseMode {
            moshDirectLaunchAttached = true
        }
        connectOverlay = false
        connectOverlayTimeout?.cancel(); connectOverlayTimeout = nil
        connectOverlayQuietCheck?.cancel(); connectOverlayQuietCheck = nil
        DebugLog.shared.log(.connect, connectRevealLogLine(input, reason: reason))
    }

    // MARK: - Predictor

    /// Persist the session's learned predictor vocabulary to disk. Idempotent and
    /// safe to call repeatedly; a no-op in private mode (no learned store attached)
    /// or no learned store is attached. Called from `teardown()` and on
    /// app-background (`scenePhase`) so learning survives a backgrounded or killed
    /// app, previously only a clean teardown flushed. The snapshot+save now runs on
    /// a detached `Task` (the engine lives behind `PredictorActor`); the actor
    /// reference is captured before any subsequent `predictor = nil`, so the flush
    /// completes against the correct engine even as teardown proceeds.
    func flushPredictor() {
        guard let predictor, let learnedStore else { return }
        let generation = AppStores.shared.predictorPurgeGeneration
        Task {
            let s = await predictor.snapshotState()
            // A purge since the snapshot was requested: the snapshot may hold cleared words.
            guard generation == AppStores.shared.predictorPurgeGeneration else { return }
            try? learnedStore.save(s)
        }
    }

    /// On leaving the foreground (`old` to `new`), suspend the live mosh session
    /// (Ctrl-^ Ctrl-Z), capture the serialized transport-state blob, and persist it so a
    /// reopen can re-home to the still-alive server at the correct sequence. Wrapped in a
    /// background task so iOS's ~5s suspension budget can't cut the capture/write short.
    /// `moshPhaseAction` keeps the session running instead for an `.inactive` caused by
    /// a Face ID prompt the app raised itself (`KeyAccessAuthorizer.isPromptActive`:
    /// suspending would tear down the session that prompt signs in for), and for a
    /// session with no resume record yet (a first connect before its first frame, where a
    /// suspend could only abandon the connect). A re-home of a saved session has its
    /// record before its own first frame, so it still suspends.
    func suspendMoshForBackground(from old: AppScenePhase, to new: AppScenePhase) {
        guard let sess = moshSession else { return }
        let promptActive = KeyAccessAuthorizer.shared.isPromptActive
        let firstFrame = moshFirstFrameAt != nil
        // The record is saved at the first frame; before it, only a re-home has one (read
        // only then, so the usual suspend adds no store read).
        let recordSaved = firstFrame || AppStores.shared.resume.savedRecord(sessionID: sessionID).mayExist
        let action = moshPhaseAction(from: old, to: new, appRaisedPromptActive: promptActive,
                                     resumeRecordSaved: recordSaved)
        DebugLog.shared.log(.lifecycle, decisionLine(
            "mosh:phase",
            inputs: [("from", old.rawValue), ("to", new.rawValue), ("appPrompt", "\(promptActive)"),
                     ("firstFrame", "\(firstFrame)"), ("record", "\(recordSaved)")],
            outputs: [("action", "\(action)")], reason: nil))
        guard action == .suspend else { return }
        // Diagnostic: mosh's SUSPEND pthread_exits inside its loop, which may leave the
        // client's UDP socket open. This count's trend across suspends shows whether it does.
        DebugLog.shared.log(.lifecycle, "mosh:suspend fds=\(openFileDescriptorCount())")
        let sid = sessionID
        var bgTask: UIBackgroundTaskIdentifier = .invalid
        bgTask = UIApplication.shared.beginBackgroundTask(withName: "mosh-suspend") {
            UIApplication.shared.endBackgroundTask(bgTask)
            bgTask = .invalid
        }
        // The blob capture must NOT depend on `moshSession` staying non-nil: this
        // block captures `sid` (not `self.moshSession`) and calls the store directly,
        // so niling moshSession below is safe for the persist.
        sess.onEncodedState = { blob in
            do {
                try AppStores.shared.moshState.put(blob, sessionID: sid)
                DebugLog.shared.log(.connect, "mosh:suspend captured+persisted blob=\(blob.count)B sid=\(sid)")
            } catch {
                DebugLog.shared.log(.connect, "mosh:suspend persist FAILED error=\(error)")
            }
            if bgTask != .invalid {
                UIApplication.shared.endBackgroundTask(bgTask)
                bgTask = .invalid
            }
        }
        // suspendForResume sends Ctrl-^ Ctrl-Z, and mosh SUSPEND makes the vendored
        // client pthread_exit SYNCHRONOUSLY inside mosh_main, so runMoshLoop's own
        // teardown (fclose + fireEnd) NEVER runs. suspendForResume therefore drives
        // the session's teardown itself (via -stop, which nils onEnd), so onEnd will
        // NOT fire here to flip us off `.shell`. We must do the VM-side transition
        // ourselves, or warm-foreground's `guard state == .idle` in
        // resumeMoshOnForegroundIfNeeded() fails and no re-home happens (frozen
        // terminal on reopen, the feature's primary case).
        sess.suspendForResume()
        DebugLog.shared.log(.connect, "mosh:suspend sent Ctrl-^ Ctrl-Z sid=\(sid)")
        // Cancel any in-flight mosh watchdogs/probes for this now-suspended session so
        // they can't fire against the torn-down session (mirrors teardown()'s subset).
        moshWatchdog?.cancel(); moshWatchdog = nil
        moshReattachWatchdog?.cancel(); moshReattachWatchdog = nil
        moshResolved = false
        plainTmuxProbeWatchdog?.cancel(); plainTmuxProbeWatchdog = nil
        // Drop the live session handle + leave `.shell`. onEncodedState above (already
        // captured `sid`) still fires on the main queue independently of this, so the
        // blob is persisted regardless of niling moshSession. On `.active`,
        // resumeMoshOnForegroundIfNeeded() now finds `state == .idle` and re-homes.
        // Set moshSuspendedForResume BEFORE flipping to `.idle` so SessionView's
        // `.onChange(state)` sees it and suppresses the dismiss-on-idle (otherwise the
        // cover drops to the host list and the in-place foreground re-home never runs).
        stopTmuxControl(reason: "background")
        moshSuspendedForResume = true
        moshSession = nil
        state = .idle
        DebugLog.shared.log(.connect, "mosh:suspend torn down → .idle (warm-foreground will re-home)")
    }

    /// Forget the most-recently-typed line's un-graduated tokens (surgical L7 tool).
    /// Surfaced by the predictor strip's eraser. No-op when the predictor is off.
    func forgetLastLine() {
        DebugLog.shared.log(.predictor, "predictor:forgetLastLine")
        Task { [predictor] in await predictor?.forgetLastLine() }
        // Ephemeral drop, nothing to persist; suggestions refresh on next input.
    }

    /// `PredictorPurgeable`: reset the running engine to empty (seed preserved).
    /// Called by `AppStores.purgePredictorLearned()` when THIS session is the active
    /// one, so a panic-purge triggered from Settings, even mid-session, clears the
    /// in-memory learned state before the on-disk store is deleted. Not registered
    /// in private mode (nothing learned to reset).
    func purgeLearnedEngine() async {
        DebugLog.shared.log(.predictor, "predictor:purge")
        await predictor?.purgeLearned()
    }

    /// `PredictorPurgeable`: the running engine's learned word count, for the
    /// Settings "Learned words" row. 0 when the predictor is off.
    func learnedWordCount() async -> Int {
        guard let predictor else { return 0 }
        return await predictor.learnedWordCount()
    }

    /// Panic-purge: wipe all user-derived predictor state now (live engine + disk).
    /// Delegates to the store, which resets this session's engine (via the
    /// `activePredictorSession` registration) before deleting the file, so there is
    /// no stale-write-back window.
    ///
    /// Reserved as an in-session call site (e.g. a session-UI purge button); today
    /// `PrivacySettingsView` drives the purge through `AppStores` directly and the
    /// registration handles the live engine, so this convenience wrapper has no
    /// caller yet.
    func panicPurge() {
        Task { try? await AppStores.shared.purgePredictorLearned() }
    }

    /// Per-host session policy every entry point must apply before input flows: the
    /// OSC 52 clipboard gate and the predictor engine. Fresh connects AND Mosh
    /// cold/warm reattach call this; a resume that skips it would run with no
    /// suggestions and the default (allow) clipboard policy whatever the host says.
    private func applySessionPolicies(host: Host, defaults: Defaults, entry: String) {
        osc52Allowed = resolveOsc52Allow(host: host, defaults: defaults)
        // resolveOsc52Allow reads the leaf-independent `semicolyn.osc52.allow`
        // (host container's leaf, else Defaults container's leaf, else true).
        // Log both containers' explicit-vs-inherit state alongside the result.
        let hostSemicolynExplicit: Bool
        if case .explicit = host.semicolyn { hostSemicolynExplicit = true } else { hostSemicolynExplicit = false }
        let defaultsSemicolynExplicit: Bool
        if case .explicit = defaults.semicolyn { defaultsSemicolynExplicit = true } else { defaultsSemicolynExplicit = false }
        DebugLog.shared.log(.connect, decisionLine(
            "connect:osc52",
            inputs: [("entry", entry),
                     ("hostSemicolynExplicit", "\(hostSemicolynExplicit)"),
                     ("defaultsSemicolynExplicit", "\(defaultsSemicolynExplicit)")],
            outputs: [("osc52Allowed", "\(osc52Allowed)")],
            reason: nil))
        startPredictor(host: host, defaults: defaults, entry: entry)
    }

    /// Build the session predictor: a learning engine, or a non-learning one when
    /// private mode ("Don't learn from my typing") is on for this host.
    private func startPredictor(host: Host, defaults: Defaults, entry: String) {
        predictorMissingLogged = false
        observeSuggestionsSetting()
        // Whichever predictor this builds starts unpaused: bring it to the current pause
        // (e.g. a resume that lands inside a full-screen program).
        defer {
            appliedLearningPause = nil
            updateLearningPause()
        }
        let incognito = resolvePredictorIncognito(host: host, defaults: defaults)
        DebugLog.shared.log(.predictor, decisionLine(
            "predictor:start",
            inputs: [("entry", entry)],
            outputs: [("learns", incognito ? "0" : "1")],
            reason: incognito ? "private" : "learning"))
        guard !incognito else {
            // Private mode ("Don't learn from my typing"): the on-disk vocabulary is
            // never read or written.
            startNonLearningPredictor()
            return
        }
        let store = AppStores.shared.predictorLearnedStore()
        let learned: LearnedState
        switch store.load() {
        case let .found(state):
            learned = state
        case .absent:
            learned = .empty
        case .unreadable:
            // The sealed file exists but can't be read (device locked). Run this
            // session like private mode, so `flushPredictor` can't overwrite the real
            // file with an empty one, and Settings reads the file (and shows it as
            // unavailable) rather than this empty engine.
            DebugLog.shared.log(.predictor, "predictor:learned load=unreadable → learning off this session")
            startNonLearningPredictor()
            return
        }
        learnedStore = store
        let pause = currentLearningPause()   // built already paused if suggestions are off
        predictor = PredictorActor(engine: PredictorEngine(
            learned: learned,
            english: AppStores.shared.englishDictionary(),
            commands: AppStores.shared.commandTree(),
            filter: AppStores.shared.predictorTokenFilter(),
            englishTrigrams: AppStores.shared.englishTrigrams(),
            learningPause: pause), learningPause: pause)
        // Register as the session a Settings-triggered panic-purge should reset.
        AppStores.shared.activePredictorSession = self
    }

    /// Build a non-learning predictor (private mode, or a learned store that can't be
    /// read): suggestions still come from the built-in dictionaries, but the engine
    /// starts with nothing learned, records and harvests nothing (`learns: false`), and
    /// has no learned store to flush. Nothing learned to reset, so it doesn't claim the
    /// active-purge slot.
    private func startNonLearningPredictor() {
        learnedStore = nil
        predictor = PredictorActor(engine: PredictorEngine(
            learned: .empty,
            english: AppStores.shared.englishDictionary(),
            commands: AppStores.shared.commandTree(),
            filter: AppStores.shared.predictorTokenFilter(),
            learns: false,
            englishTrigrams: AppStores.shared.englishTrigrams()))
        if AppStores.shared.activePredictorSession === self {
            AppStores.shared.activePredictorSession = nil
        }
    }

    /// The one remote-output tap, installed on every attach path (raw SSH, plain
    /// tmux, Mosh): each chunk feeds the password-prompt gate and the engine's
    /// screen-word harvest (escape, secret-flag and partial-token context carry
    /// across chunks inside the engine). Harvest chunks coalesce in `harvestBuffer`
    /// with at most one in flight. Harvest is a no-op in private mode (the engine
    /// does not learn). `teardown` clears the slot.
    private func installOutputTap() {
        output.onHarvestBytes = { [weak self] bytes in
            guard let self else { return }
            let heardAt = Self.bannerNow()
            if self.linkMonitoring, heardAt - self.lastHeardNoted >= 1 {
                self.lastHeardNoted = heardAt
                self.linkTracker.heardFromServer(now: heardAt)
            }
            self.passwordDetector.noteOutput(bytes)
            if self.tmuxEndScanner.scan(bytes) { self.noteTmuxEnded() }
            guard self.predictor != nil else { return }
            self.harvestBuffer.append(bytes)
            self.drainHarvestBuffer()
        }
    }

    /// Start one harvest of the coalesced output unless one is already in flight;
    /// when it finishes, drain whatever accumulated meanwhile.
    private func drainHarvestBuffer() {
        guard let predictor, let chunk = harvestBuffer.takeIfIdle() else { return }
        let generation = harvestGeneration
        Task { [weak self] in
            await predictor.harvest(chunk)
            guard let self, generation == self.harvestGeneration else { return }
            self.harvestBuffer.finish()
            self.drainHarvestBuffer()
        }
    }

    /// Fold outgoing bytes into the token tracker, learn committed tokens (unless
    /// the line is a password entry), and refresh the suggestion chips.
    ///
    /// Learning is gated by `passwordDetector`: tokens committed on a line are
    /// buffered and only recorded once the line commits (Enter) AND the detector
    /// confirms the line was echoed and not preceded by a password prompt. A
    /// space-committed token mid-line is held until its line's verdict is known,
    /// so a multi-word line is learned or dropped as a unit. This keeps typed
    /// passwords (sudo / ssh / passphrase prompts) out of the synced vocabulary;
    /// the token filter alone can't catch a short low-entropy password.
    ///
    /// Commit-time echo check (every transport): this runs after the bytes were
    /// handed to the transport, but their echo renders later on main, so a grid read
    /// here still shows the line as it stood BEFORE this chunk's Enter. The verdict
    /// is decided right here at the Enter (so input typed on the next line can never
    /// change it) and the detector is reset for the next line.
    private func observePredictorInput(_ bytes: [UInt8], source: TerminalInputSource) {
        guard predictor != nil else {
            // Log once per session, not per keystroke: typing with no engine means no
            // suggestions, which was invisible in the log before.
            if !predictorMissingLogged {
                predictorMissingLogged = true
                DebugLog.shared.log(.predictor, "predictor:inactive reason=noEngine")
            }
            return
        }
        // L1: snapshot the pre-delivery cursor as THIS call's echo anchor, then
        // after a bounded window classify this call's keystrokes against the grid.
        // The anchor is captured per-call (not shared state), so concurrent
        // per-keystroke settles never clobber each other.
        let scalars = predictorScalars(bytes)
        let anchor = scalars.isEmpty ? nil : passwordDetector.currentCursor()
        passwordDetector.noteInput(bytes)
        let hasEnter = bytes.contains { $0 == 0x0d || $0 == 0x0a }
        // Read the row BEFORE the tracker folds the Enter (which empties `line`).
        let moshUnconfirmed = moshPredictAlways && moshSession != nil
        var rowVerdict: Bool?
        var rowRead = false
        var typedLine = ""
        var editedLine = false
        func readRow(for typed: String) -> String? {
            moshUnconfirmed ? nil : renderedTextBeforeCursor(oracle: echoOracle, maxChars: typed.count + 1)
        }
        if hasEnter, let edited = tracker.editedLine {
            // A line edited in place is learned from the tracker's edit buffer, so the
            // whole of it must be on screen as the buffer holds it, on both sides of
            // the cursor. Only an Enter sent on its own can be checked (any text in
            // the same chunk has not echoed yet); an unreadable screen fails the line.
            editedLine = true
            let enterOnly = bytes.allSatisfy { $0 == 0x0d || $0 == 0x0a }
            let before = enterOnly && !moshUnconfirmed
                ? renderedTextBeforeCursor(oracle: echoOracle, maxChars: edited.beforeCursor.count + 1) : nil
            let after = enterOnly && !moshUnconfirmed
                ? renderedTextFromCursor(oracle: echoOracle, maxChars: edited.afterCursor.count + 1) : nil
            rowRead = before != nil && after != nil
            if let before, let after {
                rowVerdict = editedLineConfirmed(typedBefore: edited.beforeCursor, typedAfter: edited.afterCursor,
                                                 renderedBeforeCursor: before, renderedFromCursor: after)
            } else {
                rowVerdict = false
            }
        } else if hasEnter {
            typedLine = tracker.line
            let row = readRow(for: typedLine)
            rowRead = row != nil
            if tracker.completedThisLine {
                // After a Tab, `line` holds only the post-Tab text: the row can confirm
                // that last segment; the earlier ones were checked at their Tabs.
                lineSegmentRows.noteSegment(typed: typedLine, renderedBeforeCursor: row)
                rowVerdict = moshUnconfirmed ? nil : lineSegmentRows.verdict
            } else {
                rowVerdict = row.map { rowConfirmsEcho(typedLine: typedLine, renderedBeforeCursor: $0) }
            }
        } else if bytes.contains(0x09) {
            // A Tab ends a segment: check the text typed since the last one against the
            // row now, before the remote's completion lands. A chunk carrying text with
            // the Tab cannot be checked (that text is not on the row yet).
            if bytes.allSatisfy({ $0 == 0x09 }) {
                lineSegmentRows.noteSegment(typed: tracker.line, renderedBeforeCursor: readRow(for: tracker.line))
            } else {
                lineSegmentRows.noteUnverifiable()
            }
        }
        let resetsBefore = tracker.lineResets
        let completionsBefore = tracker.droppedAfterCompletion
        let reopenedBefore = tracker.reopenedTokens
        let committedTokens = tracker.observe(bytes, source: source)
        // Nothing is gathered for learning while suggestions are off.
        if suggestionsShown {
            // A DEL re-joined a token an earlier chunk committed (a retracted auto-space):
            // it is being typed again, so its buffered copy goes.
            for _ in 0..<max(0, tracker.reopenedTokens - reopenedBefore) where !pendingLineTokens.isEmpty {
                pendingLineTokens.removeLast()
            }
            for committed in committedTokens {
                pendingLineTokens.append(committed)
            }
        }
        // Secret-exclusion drop-gate trace (audit 2026-07-19: these gates were previously
        // invisible). Log ONLY when this chunk actually dropped something, and the DELTA
        // (tallies are monotonic until reset). PRIVACY: counts only, never token text.
        let dPaste = tracker.droppedInPaste - lastDropInPaste
        let dSecret = tracker.droppedAsSecret - lastDropAsSecret
        if dPaste > 0 || dSecret > 0 {
            lastDropInPaste = tracker.droppedInPaste
            lastDropAsSecret = tracker.droppedAsSecret
            DebugLog.shared.log(.predictor, decisionLine(
                "predictor:drop-gate",
                inputs: [("bytes", "\(bytes.count)")],
                outputs: [("paste", "\(dPaste)"), ("secret", "\(dSecret)")],
                reason: dSecret > 0 ? "L4b-secret" : "L3-paste"))
        }
        // A Tab-completed word is never learned (only the remote saw it whole); the
        // tokens before it stay buffered. Counts only, never token text.
        let dCompleted = tracker.droppedAfterCompletion - completionsBefore
        if dCompleted > 0 {
            DebugLog.shared.log(.predictor, decisionLine(
                "predictor:drop-gate",
                inputs: [("bytes", "\(bytes.count)")],
                outputs: [("completed", "\(dCompleted)"), ("kept", "\(pendingLineTokens.count)")],
                reason: "tab-completed"))
        }
        // An edit key or other line break sent in the same chunk as the Enter (a keybar
        // macro can do this) changed the line after the row was read, and the words
        // buffered from earlier chunks no longer match it: the line cannot be checked.
        if hasEnter && tracker.lineResets != resetsBefore { rowVerdict = false }
        if hasEnter {
            commitPredictorLine(rowVerdict: rowVerdict, rowRead: rowRead, edited: editedLine,
                                moshUnconfirmed: moshUnconfirmed)
        } else if tracker.lineResets != resetsBefore {
            // Context break (ESC, Ctrl-C/U/W, cursor keys, other controls): the words
            // buffered so far no longer match the line, so they and the per-line echo
            // state go. A line edited in place is re-emitted whole by the tracker at
            // Enter (see `editedLine`); any other break abandons the earlier words.
            pendingLineTokens.removeAll(keepingCapacity: true)
            acceptedThisLine.removeAll()
            slipsThisLine.removeAll()
            lineSegmentRows.reset()
            passwordDetector.resetLine()
            predictorLineGeneration += 1
            clearPredictorChips()
        } else if tracker.line.isEmpty {
            // Backspaced to an empty line, or a Tab restarted it: nothing to suggest for.
            // A Tab keeps the line's buffered tokens and echo state (it is not a reset).
            clearPredictorChips()
        }
        let deadline = DispatchTime.now() + .milliseconds(40)
        let generation = predictorLineGeneration
        // `observePredictorInput` and the coalescer are both @MainActor (this VM is
        // @MainActor; the only caller is `sendTerminalInput`), so no lock is needed.
        // Settle and refresh run in the same hop in program order: no fragile
        // wall-clock offsets between them (findings C/D).
        if !scalars.isEmpty || containsEditingKey(bytes) {
            refreshCoalescer.requestRefresh(at: Date().timeIntervalSinceReferenceDate)
            DispatchQueue.main.asyncAfter(deadline: deadline) { [weak self] in
                guard let self else { return }
                // 1) settle echo against the grid (L1), unless the line it belongs
                //    to has already committed or reset, THEN
                if generation == self.predictorLineGeneration {
                    self.passwordDetector.settleLine(scalars: scalars, from: anchor)
                }
                // 2) recompute suggestions in the same main-actor hop, in program order,
                //    so the refresh always reflects post-settle state (findings C/D, no
                //    fragile inter-hop wall-clock offsets). Trailing-debounce preserved:
                //    only recompute if no newer keystroke arrived.
                if self.refreshCoalescer.isDue(at: Date().timeIntervalSinceReferenceDate) {
                    self.refreshPredictorSuggestions()
                }
            }
        }
    }

    /// The Enter half of `observePredictorInput`: record the commit-time row reading,
    /// take the learn decision NOW, hand the line's tokens to the engine (or drop
    /// them), and reset the per-line state for the next line.
    private func commitPredictorLine(rowVerdict: Bool?, rowRead: Bool, edited: Bool, moshUnconfirmed: Bool) {
        clearPredictorChips()   // line committed: clear stale chips immediately
        // After the Enter chunk's `noteInput` (which keeps a verdict on control-only
        // input) and before the verdict is read.
        passwordDetector.noteCommitRow(verdict: rowVerdict)
        lineSegmentRows.reset()
        let verdict = passwordDetector.committedLineVerdict()
        let learn = verdict.learn && !moshUnconfirmed
        let reason = moshUnconfirmed ? "mosh-predict-always" : verdict.reason.rawValue
        DebugLog.shared.log(.predictor, decisionLine(
            "predictor:echo",
            inputs: [("row", rowRead ? "read" : "nil"), ("edited", edited ? "1" : "0")],
            outputs: [("learn", learn ? "1" : "0")],
            reason: reason))
        // L4a: the tracker latches the just-committed line's opt-out at its Enter,
        // so this is correct even when a leading-space line and its Enter arrive in
        // ONE chunk (paste).
        let optedOut = tracker.lastCommittedLineOptedOut
        let toLearn = pendingLineTokens
        let accepted = acceptedThisLine
        // A tap undone before Enter (its correction is no longer on the line) teaches nothing.
        let slips = survivingSlipEvents(slipsThisLine, committedTokens: toLearn.map(\.token))
        pendingLineTokens.removeAll(keepingCapacity: true)
        acceptedThisLine.removeAll()
        slipsThisLine.removeAll()
        passwordDetector.resetLine()
        predictorLineGeneration += 1
        guard suggestionsShown else {
            // No hand-off at all while suggestions are off (and no token count logged).
            DebugLog.shared.log(.predictor, "predictor:record paused=suggestionsOff")
            return
        }
        // Learn only if the echo check confirms AND the line was not opted out (L4a);
        // the engine still folds echo/opt-out/L5 into the L7 confidence tier.
        guard !optedOut, learn else {
            DebugLog.shared.log(.predictor,
                "predictor:recordSuppressed echo=\(learn) optedOut=\(optedOut)")
            return
        }
        DebugLog.shared.log(.predictor,
            "predictor:record tokens=\(toLearn.count) echo=\(learn) optedOut=\(optedOut)")
        Task { [predictor] in
            await predictor?.beginLine()
            await predictor?.record(toLearn, echoConfirmed: learn, optedOut: optedOut,
                                    accepted: accepted)
            await predictor?.recordSlips(slips)
        }
    }

    /// Hide the chips and supersede any refresh still in flight (its line is gone):
    /// the bumped seq makes `PredictorViewModel.apply` drop the older result.
    private func clearPredictorChips() {
        predictorRefreshSeq += 1
        predictorVM.apply([], seq: predictorRefreshSeq)
    }

    private func refreshPredictorSuggestions() {
        guard let predictor, suggestionsShown else { clearPredictorChips(); return }
        let prompt = predictorLine
        let line = prompt.text
        let prefix = tracker.current
        let optedOut = tracker.lineOptedOut
        predictorRefreshSeq += 1
        let seq = predictorRefreshSeq
        // Empty line: nothing to ask the engine (it returns no chips there).
        guard !line.isEmpty else {
            DebugLog.shared.log(.predictor, "predictor:suggest seq=\(seq) reason=none")
            predictorVM.apply([], seq: seq)
            return
        }
        let tree = AppStores.shared.commandTree()
        let kind = lineContext(line: line, isKnownTool: { tree?.isKnownTool($0) ?? false },
                               forceProse: prompt.forceProse).kind
        Task { [weak self] in
            guard let self else { return }
            let (chips, ms) = await predictor.suggestions(line: line, lineOptedOut: optedOut,
                                                          forceProse: prompt.forceProse)
            await MainActor.run {
                // The prefix is typed text: only with keystroke content logging on (Face ID,
                // indicator), and then private / TLS-only. Security audit M3.
                let head = "predictor:suggest seq=\(seq)"
                let tail = "kind=\(kind) count=\(chips.count) ms=\(String(format: "%.1f", ms))"
                if UserDefaults.standard.bool(forKey: RemoteLogConfig.keystrokeContentKey) {
                    DebugLog.shared.logSensitive(.predictor,
                        content: "\(head) prefix='\(prefix)' \(tail)",
                        redacted: "\(head) prefixLen=\(prefix.count) \(tail)")
                } else {
                    DebugLog.shared.log(.predictor, "\(head) prefixLen=\(prefix.count) \(tail)")
                }
                self.predictorVM.apply(chips, seq: seq)
            }
        }
    }

    /// Accept the chip at `index`. The edit is computed against the CURRENT line (the
    /// chip may be from a slightly older refresh); nil means the chip no longer
    /// applies and nothing is sent. Otherwise DEL x `backspaces` then `text` go out
    /// through `sendTerminalInput`, so tracker + suggestions update from the bytes.
    func acceptSuggestion(index: Int) {
        let chips = predictorVM.suggestions
        guard chips.indices.contains(index) else { return }
        let chip = chips[index]
        guard let edit = acceptanceEdit(for: chip, line: predictorLine.text) else { return }
        acceptedThisLine.insert(chip.text)
        // Read before the edit: the typed token and its secret standing (D9).
        if let slip = slipEvent(accepting: chip, tracker: tracker) { slipsThisLine.append(slip) }
        DebugLog.shared.log(.predictor,
            "predictor:accept slot=\(index) kind=\(chip.kind) saved=\(keystrokesSaved(edit))")
        clearPredictorChips()   // clear immediately; the echo round-trip repopulates
        // Typed through the terminal's keyboard path so the iOS keyboard's record of
        // the line matches it and a held Backspace keeps repeating (device TF 213).
        // With a keybar modifier armed, a one-letter word would pick it up there, so
        // that case (and no mounted terminal) sends the bytes directly.
        if !keybar.modifiers.hasArmedModifier, let tv = mountedTerminalView {
            for _ in 0..<max(0, edit.backspaces) { tv.deleteBackward() }
            if !edit.text.isEmpty { tv.insertText(edit.text) }
            armAutoSpace(after: edit)
            return
        }
        sendTerminalInput(Array(repeating: 0x7f, count: edit.backspaces) + Array(edit.text.utf8))
        armAutoSpace(after: edit)
    }

    /// Arms the smart-punctuation retraction after a chip edit that typed the auto-space.
    /// The edit's bytes have already folded into the tracker, so `tracker.line` is the
    /// line after it.
    private func armAutoSpace(after edit: AcceptanceEdit) {
        guard edit.endsWithAutoSpace else { autoSpace.disarm(); return }
        let tree = AppStores.shared.commandTree()
        let prompt = predictorLine
        autoSpace.arm(lineKind: lineContext(line: prompt.text, isKnownTool: { tree?.isKnownTool($0) ?? false },
                                            forceProse: prompt.forceProse).kind)
    }

    /// Types `text` through the mounted terminal's keyboard path (as if typed on the
    /// iOS keyboard), keeping the keyboard's record of the line in step. False when no
    /// terminal is mounted; the caller then sends the bytes itself.
    private func typeIntoTerminal(_ text: String) -> Bool {
        guard let tv = mountedTerminalView else { return false }
        tv.insertText(text)
        return true
    }

    // MARK: - Connect (saved host)

    /// Connect from a saved `Host` record, using its resolved config and a
    /// caller-supplied password. Does NOT create or modify any host record
    /// (contrast with `connect(host:port:user:password:)` which calls
    /// `findOrCreateHost`). Throws a user-facing `.failed` state if the user
    /// field cannot be resolved.
    func connect(savedHost givenHost: Host, password: String) {
        if state == .connecting || state == .shell {
            DebugLog.shared.log(.connect, "connect(saved): IGNORED, already \(state == .connecting ? "connecting" : "in shell")")
            return
        }
        // The caller's copy may be older than the store (an editor saved since): the
        // algorithm toggles and accepted warnings must come from what is stored now.
        let savedHost = storedHost(id: givenHost.id) ?? givenHost
        lastSavedHost = savedHost
        lastPassword = password
        teardown()
        sessionID = UUID()   // fresh resume key for this connection (teardown cleared the old)
        connectFailure = nil
        outdatedPromptAnswered = false
        state = .connecting
        let attempt = sessionGeneration.value   // this attempt's identity (see `cancelConnectAttempt`)
        connectAttemptGeneration = attempt
        let defaults = (try? AppStores.shared.hosts.defaults()) ?? Defaults()
        let user: String
        do {
            user = try resolveUser(host: savedHost, defaults: defaults)
        } catch ResolutionError.userUnset {
            DebugLog.shared.log(.connect, "connect(saved): user unset → .failed (pre-connect)")
            algorithmRetryHost = savedHost   // so "Edit Host" can open this host's editor
            connectFailure = .userUnset
            state = .failed(ConnectFailure.userUnset.summary)
            return
        } catch {
            DebugLog.shared.log(.connect, "connect(saved): resolveUser THREW \(String(describing: error)) → .failed")
            state = .failed(String(describing: error))
            return
        }
        let port = resolvePort(host: savedHost, defaults: defaults)
        let addr = "\(savedHost.hostName):\(port)"
        let algorithms = resolveAlgorithmPolicy(host: savedHost)
        algorithmRetryHost = savedHost
        output.onExit = { [weak self] exit in self?.handleShellExit(exit, entry: "connect(saved)") }
        DebugLog.shared.log(.connect, "connect(saved): START addr=\(logHost(savedHost.hostName)):\(port) user=\(logUser(user))")
        Task {
            let verifier = TofuHostKeyVerifier(
                hostID: savedHost.id, trust: AppStores.shared.trust,
                present: { [weak self] prompt in await self?.present(prompt) ?? false },
                notify: { [weak self] text in self?.showNotice(text) })
            do {
                let conn = try await SemicolynSSHCoreFFI.connect(
                    addr: addr, allowLegacy: algorithms.allowLegacy, allowDeprecated: algorithms.allowDeprecated,
                    keepalive: keepaliveConfig(host: savedHost, defaults: defaults),
                    verifier: verifier)
                guard sessionGeneration.isCurrent(attempt) else { return }
                DebugLog.shared.log(.connect, "connect(saved): TCP+handshake OK, authenticating")
                // Weak algorithms are confirmed before any password or key is sent.
                let decision = await confirmOutdatedAlgorithms(conn: conn, host: savedHost)
                switch signInGate(decision: decision, isCurrent: sessionGeneration.isCurrent(attempt)) {
                case .abort:
                    return
                case .cancel:
                    DebugLog.shared.log(.connect, "connect(saved): outdated algorithms declined → back")
                    cancelSignIn()
                    return
                case .authenticate:
                    break
                }
                let authResult = try await authenticate(conn: conn, user: user, host: savedHost, defaults: defaults, password: password)
                guard sessionGeneration.isCurrent(attempt) else { return }
                switch authResult {
                case .success:
                    DebugLog.shared.log(.connect, "connect(saved): auth SUCCESS")
                    autoEnabledTier2HostID = nil
                case .failed(let failure):
                    DebugLog.shared.log(.connect, "connect(saved): auth FAILED (\(failure.cause)) → .failed")
                    if failure.isPasswordProblem, !password.isEmpty,
                       password == Self.storedPassword(for: savedHost) {
                        Self.rejectedStoredPasswordHosts.insert(savedHost.id)
                        DebugLog.shared.log(.connect, "connect(saved): stored password rejected → not resent this launch")
                    }
                    failConnect(failure, entry: "connect(saved)")
                    return
                case .cancelled:
                    DebugLog.shared.log(.connect, "connect(saved): sign-in prompts cancelled → back")
                    cancelSignIn()
                    return
                }
                savePasswordIfReplacing(password, for: savedHost)
                // Probe + branch on tmux availability.
                let defaults2 = (try? AppStores.shared.hosts.defaults()) ?? Defaults()
                applySessionPolicies(host: savedHost, defaults: defaults2, entry: "connect")
                switch transportForAttempt(host: savedHost, defaults: defaults2) {
                case .mosh:
                    if await attachMoshIfPossible(conn: conn, host: savedHost, defaults: defaults2) {
                        DebugLog.shared.log(.connect, "connect(saved): went MOSH path")
                        showOutdatedAlgorithmsBanner(conn.tier3InUse())
                        return
                    }
                    DebugLog.shared.log(.connect, "connect(saved): MOSH explicit but bootstrap failed → .failed")
                    failConnect(moshSetupFailure(reason: moshSetupFailureReason ?? "Mosh couldn't start on this host."),
                                entry: "connect(saved)")
                    return
                case .ssh:
                    DebugLog.shared.log(.lifecycle, "connect(saved): → attachSSHShell (tmux/raw)")
                    try await attachSSHShell(conn: conn, host: savedHost, defaults: defaults2)
                    showOutdatedAlgorithmsBanner(conn.tier3InUse())
                }
            } catch let refusal as KeyAccessError {
                guard sessionGeneration.isCurrent(attempt) else { return }
                DebugLog.shared.log(.connect, "connect: key access refused (\(refusal)) → .failed")
                state = .failed(refusal.errorDescription ?? "Authentication cancelled")
            } catch {
                guard sessionGeneration.isCurrent(attempt) else { return }
                DebugLog.shared.log(.connect, "connect(saved): THREW \(logServerText(String(describing: error))) → .failed")
                failConnect(failure(forError: error, host: savedHost.hostName, verifier: verifier,
                                    algorithms: algorithms),
                            entry: "connect(saved)")
            }
        }
    }

    /// The transport for this connect: the host's own, except that "Connect with SSH this
    /// time" (after Mosh could not start) uses SSH once without changing the host.
    private func transportForAttempt(host: Host, defaults: Defaults) -> Transport {
        if sshOnceHostID == host.id {
            sshOnceHostID = nil
            return .ssh
        }
        return resolveTransport(host: host, defaults: defaults)
    }

    /// Failure-screen action after Mosh could not start: connect this one time over SSH.
    func connectWithSSHThisTime() {
        guard let host = lastSavedHost else { return }
        DebugLog.shared.log(.connect, "connect: SSH this time (Mosh could not start) host=\(logHost(host.hostName))")
        sshOnceHostID = host.id
        freshConnect(host: host)
    }

    /// The user left the screen (Close, Cancel) before the session was up: stop the attempt
    /// so it does not finish in the background and leave a resume record for a host they
    /// walked away from. Does nothing for a live (or ended) shell, which only Disconnect
    /// closes; a view merely going off screen must never end a session. When the attempt
    /// was replacing a session whose resume went unanswered, that session goes too
    /// (`settleReplacedResumeRecord`): the user chose not to carry on with it.
    func cancelConnectAttempt() {
        guard state != .shell else { return }
        DebugLog.shared.log(.connect, "connect: cancelled by the user (state=\(state))")
        clearHostKeyPrompt()
        endKeyboardInteractive()
        sshOnceHostID = nil
        lostSessionNoticePending = false
        settleReplacedResumeRecord(after: .userLeft)
        teardown()   // also invalidates the attempt's generation and clears its resume record
    }

    // MARK: - Connect (ad-hoc)

    func connect(host: String, port: String, user: String, password: String) {
        if state == .connecting || state == .shell {
            DebugLog.shared.log(.connect, "connect(adhoc): IGNORED, already \(state == .connecting ? "connecting" : "in shell")")
            return
        }
        teardown()
        sessionID = UUID()   // fresh resume key for this connection (teardown cleared the old)
        connectFailure = nil
        outdatedPromptAnswered = false
        state = .connecting
        let attempt = sessionGeneration.value   // this attempt's identity (see `cancelConnectAttempt`)
        connectAttemptGeneration = attempt
        let addr = "\(host):\(port.isEmpty ? "22" : port)"
        output.onExit = { [weak self] exit in self?.handleShellExit(exit, entry: "connect(adhoc)") }
        DebugLog.shared.log(.connect, "connect(adhoc): START addr=\(logHost(host)):\(port.isEmpty ? "22" : port) user=\(logUser(user))")
        Task {
            var adhocVerifier: TofuHostKeyVerifier?
            var algorithms = AlgorithmPolicy.modern
            do {
                let portNum = Int(port) ?? 22
                let hostRecord = try findOrCreateHost(hostName: host, port: portNum, user: user)
                let defaults = (try? AppStores.shared.hosts.defaults()) ?? Defaults()
                let verifier = TofuHostKeyVerifier(
                    hostID: hostRecord.id, trust: AppStores.shared.trust,
                    present: { [weak self] prompt in await self?.present(prompt) ?? false },
                    notify: { [weak self] text in self?.showNotice(text) })
                adhocVerifier = verifier
                algorithms = resolveAlgorithmPolicy(host: hostRecord)
                algorithmRetryHost = hostRecord
                let conn = try await SemicolynSSHCoreFFI.connect(
                    addr: addr, allowLegacy: algorithms.allowLegacy, allowDeprecated: algorithms.allowDeprecated,
                    keepalive: keepaliveConfig(host: hostRecord, defaults: defaults),
                    verifier: verifier)
                guard sessionGeneration.isCurrent(attempt) else { return }
                DebugLog.shared.log(.connect, "connect(adhoc): TCP+handshake OK, authenticating")
                let decision = await confirmOutdatedAlgorithms(conn: conn, host: hostRecord)
                switch signInGate(decision: decision, isCurrent: sessionGeneration.isCurrent(attempt)) {
                case .abort:
                    return
                case .cancel:
                    DebugLog.shared.log(.connect, "connect(adhoc): outdated algorithms declined → back")
                    cancelSignIn()
                    return
                case .authenticate:
                    break
                }
                let authResult = try await authenticate(conn: conn, user: user, host: hostRecord, defaults: defaults, password: password)
                guard sessionGeneration.isCurrent(attempt) else { return }
                switch authResult {
                case .success:
                    DebugLog.shared.log(.connect, "connect(adhoc): auth SUCCESS")
                    autoEnabledTier2HostID = nil
                case .failed(let failure):
                    DebugLog.shared.log(.connect, "connect(adhoc): auth FAILED (\(failure.cause)) → .failed")
                    failConnect(failure, entry: "connect(adhoc)")
                    return
                case .cancelled:
                    DebugLog.shared.log(.connect, "connect(adhoc): sign-in prompts cancelled → back")
                    cancelSignIn()
                    return
                }
                // Probe + branch on tmux availability.
                let defaults2 = (try? AppStores.shared.hosts.defaults()) ?? Defaults()
                applySessionPolicies(host: hostRecord, defaults: defaults2, entry: "connect")
                switch transportForAttempt(host: hostRecord, defaults: defaults2) {
                case .mosh:
                    if await attachMoshIfPossible(conn: conn, host: hostRecord, defaults: defaults2) {
                        DebugLog.shared.log(.connect, "connect(adhoc): went MOSH path")
                        showOutdatedAlgorithmsBanner(conn.tier3InUse())
                        return
                    }
                    DebugLog.shared.log(.connect, "connect(adhoc): MOSH explicit but bootstrap failed → .failed")
                    failConnect(moshSetupFailure(reason: moshSetupFailureReason ?? "Mosh couldn't start on this host."),
                                entry: "connect(adhoc)")
                    return
                case .ssh:
                    DebugLog.shared.log(.lifecycle, "connect(adhoc): → attachSSHShell (tmux/raw)")
                    try await attachSSHShell(conn: conn, host: hostRecord, defaults: defaults2)
                    showOutdatedAlgorithmsBanner(conn.tier3InUse())
                }
            } catch let refusal as KeyAccessError {
                guard sessionGeneration.isCurrent(attempt) else { return }
                DebugLog.shared.log(.connect, "connect: key access refused (\(refusal)) → .failed")
                state = .failed(refusal.errorDescription ?? "Authentication cancelled")
            } catch {
                guard sessionGeneration.isCurrent(attempt) else { return }
                DebugLog.shared.log(.connect, "connect(adhoc): THREW \(logServerText(String(describing: error))) → .failed")
                failConnect(failure(forError: error, host: host, verifier: adhocVerifier,
                                    algorithms: algorithms),
                            entry: "connect(adhoc)")
            }
        }
    }

    /// Resolves the host's keepalive policy (OpenSSH `ServerAliveInterval` /
    /// `ServerAliveCountMax`) into the Rust core's `KeepaliveConfig`, so an idle
    /// interactive session stays alive. `interval == 0` disables keepalives
    /// (the resolve fallbacks are 30 / 3).
    private func keepaliveConfig(host: Host, defaults: Defaults) -> KeepaliveConfig {
        KeepaliveConfig(
            intervalSecs: UInt32(max(0, resolveServerAliveInterval(host: host, defaults: defaults))),
            countMax: UInt32(max(0, resolveServerAliveCountMax(host: host, defaults: defaults))))
    }
}

// MARK: - Auth outcome bridging

private extension AuthAttemptResult {
    /// Map the Rust core's outcome onto the Kit's ordering-logic result.
    init(_ outcome: AuthOutcome) {
        switch outcome {
        case .success: self = .success
        case .partialSuccess: self = .partialSuccess
        case .failure: self = .failure
        case .cancelled: self = .cancelled
        case .disconnected: self = .disconnected
        }
    }
}

// MARK: - Bounded bootstrap exec open

/// How the race between the bootstrap exec's open and its deadline ended
/// (`openBootstrapExec`). The opened channel itself rides in `BootstrapExecBox`.
private enum BootstrapExecOpen: Sendable {
    case opened
    case failed(String)
    case timedOut
}

/// The bootstrap exec channel an open produced, and whether its waiter already gave up
/// (a late channel then closes itself). Main-actor confined, so the opener and the
/// waiter never interleave between checking and setting.
@MainActor
private final class BootstrapExecBox {
    var session: ShellSession?
    var abandoned = false
}
