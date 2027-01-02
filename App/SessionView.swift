// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import PhotosUI
import QuickLook
import SwiftUI
import SemicolynKit

/// `Host` isn't `Identifiable`; this thin wrapper lets `.fullScreenCover(item:)`
/// present a nested session for an ssh:// quick-connect target (mirrors the wrapper
/// `HostListView` uses to open a saved host).
private struct IdentifiableHost: Identifiable {
    let id: UUID
    let host: Host
    /// The editor opens at its older-algorithms section (the algorithm failure) rather
    /// than plain (Edit Host). Carried in the item so the sheet reads it on first present.
    var expandOlderAlgorithms = false
    init(_ host: Host, expandOlderAlgorithms: Bool = false) {
        self.id = host.id
        self.host = host
        self.expandOlderAlgorithms = expandOlderAlgorithms
    }
}

/// Presents a live SSH session for a saved `Host`. Resolves credentials in the
/// same precedence the connect path uses (`ConnectionViewModel.authenticate`):
/// a host with a usable publickey identity connects via that key with no prompt;
/// otherwise a stored password auto-connects; only a host with neither prompts
/// the user for a password.
struct SessionView: View {
    let host: Host
    /// A resume action to execute on appear instead of a fresh connect. Nil = the
    /// normal path (tap-to-connect / quick-connect). Set only by the launch-resume
    /// flow in `HostListView`: `.coldReattach` rebuilds the transport, `.promptRaw`
    /// shows the inline reconnect prompt. `.reforeground`/`.none` fall through to the
    /// normal path (a fresh cold VM has nothing warm to reforeground).
    var resume: ResumeAction?

    @StateObject private var vm = ConnectionViewModel()
    /// The host being edited from the older-algorithms failure (nil = no editor sheet).
    @State private var algorithmEditorHost: IdentifiableHost?
    @State private var algorithmEditorHostID: UUID?
    @State private var algorithmEditorBefore: SemicolynKit.Host?
    /// `ConnectionViewModel.passwordWriteGeneration` when the editor opened.
    @State private var algorithmEditorPasswordGeneration = 0
    @StateObject private var hardwareKeyboard = HardwareKeyboardMonitor()
    /// Observed so a font-face/size change in the Terminal settings picker
    /// invalidates `body` and re-applies live to the active terminal (via
    /// each representable's `updateUIView`), not just on the next session.
    @ObservedObject private var terminalSettings = AppStores.shared.terminalSettings
    @Environment(\.dismiss) private var dismiss
    @Environment(\.theme) private var theme
    @Environment(\.scenePhase) private var scenePhase

    /// Password loaded from the Keychain-backed secret store, or entered by the
    /// user when no stored secret exists.
    @State private var password: String = ""
    /// True once we have looked up the stored secret (so we don't connect twice).
    @State private var credentialsResolved = false
    /// Set to true when the stored secret lookup failed to find a password,
    /// indicating the user must provide one manually.
    @State private var needsPasswordEntry = false
    /// Keeps the password field focused: on appear, and again after a rejected password
    /// clears it.
    @FocusState private var passwordFocused: Bool
    /// The password typed into the Reconnect prompt (`vm.reconnectNeedsPassword`).
    @State private var reconnectPassword = ""
    /// True while `resolveCredentials()` has not yet run (first `onAppear` not
    /// yet fired). Guards against showing a misleading "Connecting to …" spinner
    /// before we know whether a stored credential exists.
    @State private var resolving = true
    /// Set when the user confirms an ssh:// link tap; drives a nested session cover.
    @State private var quickConnectHost: IdentifiableHost?
    /// A tapped web link waiting for the user to confirm it (privacy audit P-L5).
    @State private var pendingWebLink: URL?
    /// Whether this view is counted as an open session (app-switcher cover label, Erase
    /// All Data gate). Guards the pairing: SwiftUI can call `onAppear` again without an
    /// `onDisappear` in between (a cover on top being dismissed).
    @State private var registeredOpen = false
    /// What this session pushed onto the privacy cover, so the pop matches it exactly.
    @State private var coverSession: CoverSession?
    /// Master logging switch and the panel destination (Settings → Diagnostics; both off
    /// by default). The 🐞 panel needs BOTH: logging on (so there's anything to show) and
    /// the panel destination chosen.
    @AppStorage(DiagnosticsContent.loggingEnabledKey) private var loggingEnabled = false
    @AppStorage(DiagnosticsContent.showDebugPanelKey) private var diagnosticsPanelEnabled = false
    /// Keystroke-content logging inputs, for the "Logging keys" indicator.
    @AppStorage(LogCategory.input.storageKey) private var inputCategoryOn = LogCategory.input.defaultOn
    @AppStorage(RemoteLogConfig.keystrokeContentKey) private var keystrokeContent = false
    /// Transient: whether the panel is currently expanded (only meaningful when enabled).
    @State private var showDebugPanel = false
    /// The photo chosen in the Insert Photo picker, until it is handed to the upload.
    @State private var pickedPhoto: PhotosPickerItem?

    var body: some View {
        Group {
            if case .shell = vm.state {
                // `.id(connectionEpoch)`: force a FRESH mount of the terminal view on
                // every connection/reattach. The render sink (`output.onBytes`) is
                // attached only in TerminalScreen.makeUIView; without a new identity per
                // connection SwiftUI reuses the prior view (updateUIView, not makeUIView)
                // on reattach, so the sink stays nil after teardown and Mosh frames never
                // render = blank reconnect (device bug 2026-09-06/07). Wraps the single
                // TerminalScreen (raw SSH, plain tmux, Mosh).
                Group {
                    TerminalScreen(send: { [weak vm] bytes in vm?.terminalKeyboardInput(bytes) },
                                   output: vm.output,
                                   session: vm.session,
                                   // Mosh has no ShellSession, so its debounced resize routes
                                   // through an explicit sink → setMoshClientSize → the bridge's
                                   // shared winsize + SIGWINCH. Raw SSH leaves this nil and uses
                                   // session?.resize. (Note: MoshSession is currently seeded at
                                   // 80×24 and corrected by the first resize event here; to avoid
                                   // that brief initial reflow we could plumb the real grid size
                                   // into attachMoshIfPossible before creating the session, a
                                   // future refinement, see item #5 Q2(b).)
                                   onResize: vm.isMoshActive
                                       ? { [weak vm] cols, rows in vm?.setMoshClientSize(cols: cols, rows: rows) }
                                       : nil,
                                   settings: terminalSettings.settings,
                                   theme: theme,
                                   osc52Allowed: vm.osc52Allowed,
                                   onTitle: { [weak vm] t in vm?.terminalTitle = t },
                                   onSSHLink: { [weak vm] url in vm?.presentSSHLink(url) },
                                   onWebLink: { url in pendingWebLink = url },
                                   vm: vm,
                                   keybarSettings: AppStores.shared.keybarSettings,
                                   hardwareKeyboard: hardwareKeyboard,
                                   keyboardFocusRequestToken: vm.keyboardFocusRequestToken)
                        // Connecting overlay (in-band tmux launch over Mosh): hides the
                        // login shell, the typed launch and the tmux spawn stall until tmux
                        // paints. Drawn ABOVE the still-mounted terminal (which keeps
                        // receiving output, sizing and first responder) and BELOW the
                        // banners, so a tmux-missing degrade banner shows over it. Opaque and
                        // hit-testable so no touch reaches tmux mid-launch. Before that, while
                        // a fresh Mosh session waits for its first frame (up to ten seconds
                        // when UDP is blocked), a "Waiting for Mosh" variant says so.
                        .overlay {
                            if vm.connectOverlay {
                                connectingOverlay(label: "Connecting to \(currentHost.label)…")
                            } else if vm.moshWaiting {
                                connectingOverlay(label: "Waiting for Mosh…", showsDisconnect: true)
                            }
                        }
                        // An ended session keeps its last screen but looks finished.
                        .opacity(vm.sessionEnd == nil ? 1 : 0.6)
                        // Diagnostic-only (2026-08-08): a zero-size background GeometryReader probes
                        // what SwiftUI believes the available height + safe-area is at the terminal's
                        // mount point, WITHOUT changing layout. Logged alongside the UIView-side
                        // geo:raw-container line so an app-switch capture shows BOTH what SwiftUI hands
                        // down and what the UIView receives, disambiguating the unstable-bounds regimes
                        // (keybar-included ~499 vs keybar-excluded ~431). No behavior change.
                        .background(
                            GeometryReader { proxy in
                                Color.clear
                                    .onAppear { logSwiftUIGeometry(proxy, phase: "appear") }
                                    .onChange(of: proxy.size.height) { _, h in
                                        logSwiftUIGeometry(proxy, phase: "change h=\(Int(h))")
                                    }
                            }
                        )
                        // Keybar + predictor now mount as the terminal's inputAccessoryView
                        // (see TerminalScreen); no .safeAreaInset keybar here anymore.
                }
                .id(vm.connectionEpoch)   // fresh mount per connection/reattach (see above)
            } else if needsPasswordEntry {
                // Before the `.idle` branch: a fresh view is `.idle` until the first connect,
                // and the form must show then (it is also what a rejected password returns to).
                passwordPrompt
            } else if case .idle = vm.state {
                // Teardown in progress: a clean disconnect/exit sets `.idle`, and the
                // `.onChange` below fires `dismiss()`. Render a BARE `Color.clear` (NOT
                // `statusView`, which wraps a NavigationStack + toolbar) so no second
                // "screen" paints for the frame(s) between `.idle` and the cover
                // finishing its dismiss animation. Device build 118: users saw a blank
                // nav-bar screen flash on raw exit; `statusView`'s own `.idle` ->
                // `Color.clear` case still painted the surrounding NavigationStack chrome.
                Color.clear
            } else if resolving {
                // Resolution not yet run, show a neutral spinner with no label
                // so the "Connecting to <host>…" text never flashes before we
                // know which path to take.
                ProgressView()
            } else {
                statusView
            }
        }
        // Resume cards, centered over an otherwise empty screen: the cold Mosh reattach
        // failed ("Couldn't resume <host>", with the reason), or a saved SSH session asks
        // whether to reconnect. Shown regardless of session state (they appear with .idle).
        .overlay {
            if let card = vm.resumeFailure {
                ResumeCardView(
                    icon: "exclamationmark.triangle", title: card.title, message: card.message,
                    buttons: [
                        ResumeCardButton(label: card.retryLabel, isPrimary: true) {
                            // A foreground card's Try Again that found nothing left to
                            // re-home leaves, as the foreground itself would have.
                            if !vm.resumeRetry(), case .idle = vm.state, vm.resumeFailure == nil { dismiss() }
                        },
                        ResumeCardButton(label: card.startFreshLabel) { vm.resumeStartFresh() },
                        ResumeCardButton(label: card.backLabel) { vm.resumeBackToHosts(); dismiss() },
                    ])
                    .transition(.opacity)
            } else if let card = vm.resumeRawPrompt {
                ResumeCardView(
                    icon: "arrow.clockwise.circle", title: card.title, message: card.message,
                    buttons: [
                        ResumeCardButton(label: card.reconnectLabel, isPrimary: true) { vm.resumeRawReconnect(host: host) },
                        ResumeCardButton(label: card.notNowLabel) { vm.resumeRawDecline(host: host); dismiss() },
                    ])
                    .transition(.opacity)
            }
        }
        .animation(.easeInOut, value: vm.resumeFailure)
        .animation(.easeInOut, value: vm.resumeRawPrompt)
        // The way into the session menu when the keybar is NOT on screen (keyboard down
        // or failed, or the keybar hidden with a hardware keyboard): tap opens the
        // in-session Settings sheet (Session section: Reconnect / Disconnect), long-press
        // raises the keyboard. With the keybar showing, long-press Esc (or ⌘,) instead.
        .overlay(alignment: .topTrailing) {
            SessionMenuButton(vm: vm, hardwareKeyboard: hardwareKeyboard)
        }
        // ⇧⌘W asks here (the Session section's Disconnect confirms inside Settings).
        .confirmationDialog("Disconnect from \(host.label)?",
                            isPresented: $vm.confirmingDisconnect, titleVisibility: .visible) {
            Button("Disconnect", role: .destructive) { InputClickFeedback.play(); vm.disconnect() }
            Button("Cancel", role: .cancel) {}
        }
        // The keybar's pane menu (Tab / pad long-press) raises `vm.showingPaneMenu`; it is
        // presented here, in the app window, so an iPad popover keeps a stable anchor.
        .paneMenu(vm: vm)
        // DIAGNOSTIC: a 🐞 toggle (top-leading) opens a scrollable debug log panel
        // with Copy/Clear, capturing the connection/tmux/input-routing trace. Gated
        // behind Settings → Diagnostics → "Show debug log panel" (off by default).
        .overlay(alignment: .topLeading) {
            if case .shell = vm.state {
                HStack(spacing: 6) {
                    if loggingEnabled, diagnosticsPanelEnabled {
                        Button { InputClickFeedback.play(); showDebugPanel.toggle() } label: {
                            Image(systemName: "ladybug.fill")
                                .font(.system(size: 15))
                                .foregroundStyle(.green)
                                .padding(6)
                                .background(Color.black.opacity(0.6), in: Circle())
                        }
                    }
                    // Always visible while typed content is being recorded (security
                    // audit M3), so it can't be left on, or switched on, unnoticed.
                    if keystrokeContentActive(loggingEnabled: loggingEnabled,
                                              inputCategoryOn: inputCategoryOn,
                                              contentOn: keystrokeContent) {
                        Label("Logging keys", systemImage: "record.circle")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 8).padding(.vertical, 4)
                            .background(Color.red.opacity(0.85), in: Capsule())
                            .accessibilityLabel("Keystroke logging is on")
                    }
                }
                .padding(.leading, 6).padding(.top, 2)
            }
        }
        // Every banner (connection status, session ended, tmux and Mosh fallbacks, notices)
        // in one column, so none draws over another. Announced to VoiceOver as they appear.
        .overlay(alignment: .top) {
            SessionBannerStackView(vm: vm)
        }
        .overlay(alignment: .top) {
            if showDebugPanel {
                DebugLogPanel(onClose: { showDebugPanel = false })
                    .padding(.top, 40)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        // When a disconnect (or a terminal failure the user acknowledges) flips the
        // session out of the shell, leave the session screen back to the host list.
        .onChange(of: vm.state) { _, newState in
            // A resume failure sets `.idle` while keeping the failure banner up (the
            // record is cleared but the in-memory copy powers Retry). Do NOT dismiss
            // while the banner is showing, or the user could never act on it; the
            // banner's own actions (Start fresh / Back to hosts) drive the next step.
            // A mosh background-suspend ALSO sets `.idle` (to pass the warm-foreground
            // re-home guard) but must keep the cover up so the in-place re-home has a
            // SessionView to run in; `moshSuspendedForResume` suppresses dismiss until
            // the `.active` handler below either re-homes (→ `.shell`) or dismisses.
            if case .idle = newState, vm.resumeFailure == nil, !vm.moshSuspendedForResume,
               !needsPasswordEntry { dismiss() }
            // A live session ends the password form; a later drop shows the failure screen.
            if case .shell = newState { needsPasswordEntry = false }
            // A failure about the password: ask again with a blank, focused field and the
            // failure shown inline, never resending the rejected one. A cold launch with
            // nothing to sign in with arrives the same way.
            if case .failed = newState, let failure = vm.connectFailure, failure.isPasswordProblem {
                password = ""
                needsPasswordEntry = true
                focusPasswordSoon()
            }
            // Dump the effective logging config once a session goes live, so a device
            // trace shows whether logging/categories were actually on (build 44: the
            // stream was empty because the master gate was off, this makes that explicit
            // instead of leaving us to guess). Ungated: records even when logging is off.
            if case .shell = newState { DebugLog.shared.logConfig(reason: "connect") }
        }
        // Host-key prompt sheet.
        // Going away without a button tap fails closed (see `onDisappear` below), so the
        // continuation is never leaked.
        .sheet(item: $vm.pendingPrompt) { prompt in
            Group {
                switch prompt {
                case let .firstTrust(hostLabel, keyType, offered):
                    FirstTrustModal(hostLabel: hostLabel, keyType: keyType, offered: offered,
                                    onDecision: { vm.resolvePrompt(id: prompt.id, accept: $0) })
                case let .newKeyType(hostLabel, keyType, offered, knownTypes):
                    NewKeyTypeModal(hostLabel: hostLabel, keyType: keyType, offered: offered,
                                    knownTypes: knownTypes, onDecision: { vm.resolvePrompt(id: prompt.id, accept: $0) })
                case let .mismatch(hostLabel, keyType, stored, offered):
                    MismatchModal(hostLabel: hostLabel, keyType: keyType, stored: stored,
                                  offered: offered, onDecision: { vm.resolvePrompt(id: prompt.id, accept: $0) })
                case let .outdatedAlgorithms(hostLabel, algorithms):
                    OutdatedAlgorithmsModal(hostLabel: hostLabel, algorithms: algorithms,
                                            onDecision: { vm.resolvePrompt(id: prompt.id, accept: $0) })
                }
            }
            .interactiveDismissDisabled()
            // Fails closed if the sheet goes away without a tap. Keyed to this prompt's id,
            // so the first sheet closing after "Trust" cannot decline the next prompt.
            .onDisappear { vm.resolvePrompt(id: prompt.id, accept: false) }
        }
        // Host editor opened from the "needs older algorithms" failure, at its older-algorithms
        // section. Saving there and closing it tries the connection again.
        .sheet(item: $algorithmEditorHost, onDismiss: {
            if let id = algorithmEditorHostID, let before = algorithmEditorBefore {
                let passwordChanged = ConnectionViewModel.passwordWriteGeneration != algorithmEditorPasswordGeneration
                if vm.retryAfterHostEdit(hostID: id, before: before, passwordChanged: passwordChanged) == .hostDeleted {
                    // The host is gone: the password form (if up) must not connect to it.
                    needsPasswordEntry = false
                    dismiss()
                }
            }
            algorithmEditorHostID = nil
            algorithmEditorBefore = nil
        }) { wrapper in
            HostEditorView(editing: wrapper.host, expandOlderAlgorithms: wrapper.expandOlderAlgorithms)
        }
        // Keyboard-interactive sign-in (one-time codes, PAM prompts). Closing it by
        // swipe cancels the attempt.
        .sheet(isPresented: Binding(
            get: { vm.keyboardInteractiveActive },
            set: { if !$0 { vm.endKeyboardInteractive() } }
        )) {
            KeyboardInteractiveSheet(vm: vm)
        }
        // Hardware-keyboard Cmd-shortcuts, registered only while in the shell so
        // they never shadow text editing on the connect/password screens (4e).
        .background {
            if case .shell = vm.state { KeyboardCommandsView(vm: vm) }
        }
        .sheet(item: $vm.presentedSheet) { sheet in
            sessionSheet(sheet)
        }
        // Reconnect with nothing to sign in with (a cold-reattached password host):
        // ask here; the live session stays up until the user confirms.
        .alert("Reconnect to \(host.label)", isPresented: $vm.reconnectNeedsPassword) {
            SecureField("Password", text: $reconnectPassword)
            Button("Reconnect") {
                InputClickFeedback.play()
                let typed = reconnectPassword
                reconnectPassword = ""
                vm.reconnect(withPassword: typed)
            }
            Button("Cancel", role: .cancel) { reconnectPassword = "" }
        } message: {
            Text("Enter your password to reconnect.")
        }
        // Confirmed ssh:// link → open a nested session for the (found-or-created) host.
        .fullScreenCover(item: $quickConnectHost) { wrapper in
            SessionView(host: wrapper.host)
        }
        // Insert Photo: the system picker, which needs no photo library permission.
        .photosPicker(isPresented: $vm.photoPickerPresented, selection: $pickedPhoto, matching: .images)
        .onChange(of: pickedPhoto) { _, item in
            guard let item else { return }
            pickedPhoto = nil
            vm.uploadPhoto { try? await item.loadTransferable(type: Data.self) }
        }
        // A tapped image path, full screen with zoom and sharing (the system viewer).
        .quickLookPreview($vm.openedImage)
        // A web link opens only after the user has seen its full address, so text on
        // the screen can't send them somewhere other than where it appears to point.
        .alert("Open this link?", isPresented: Binding(
            get: { pendingWebLink != nil },
            set: { if !$0 { pendingWebLink = nil } }
        ), presenting: pendingWebLink) { url in
            Button("Open") {
                InputClickFeedback.play()
                UIApplication.shared.open(url)
            }
            Button("Cancel", role: .cancel) { InputClickFeedback.play() }
        } message: { url in
            Text(url.absoluteString)
        }
        .onAppear {
            if !registeredOpen {
                registeredOpen = true
                let defaults = (try? AppStores.shared.hosts.defaults()) ?? Defaults()
                let session = CoverSession(
                    label: host.label, hostName: host.hostName,
                    transport: resolveTransport(host: host, defaults: defaults))
                coverSession = session
                PrivacyCover.shared.push(session)
                AppStores.shared.sessionOpened()
            }
            resolveCredentials()
        }
        .onDisappear {
            if registeredOpen {
                registeredOpen = false
                if let session = coverSession { PrivacyCover.shared.pop(session) }
                coverSession = nil
                AppStores.shared.sessionClosed()
            }
        }
        // tmux hears whether this device is light or dark. Only while active: iOS flips the
        // appearance back and forth to take both app-switcher pictures in the background.
        .onChange(of: scenePhase == .active ? theme.terminalIsLight : nil, initial: true) { _, isLight in
            if let isLight { vm.setTerminalIsLight(isLight) }
        }
        // Flush learned predictor state when the app backgrounds, so a session
        // that gets backgrounded and killed doesn't lose what it learned (only a
        // clean teardown flushed before). No-op when the predictor is off.
        // Logged unconditionally (all phases, not just background) so a session
        // trace can tell a predictor flush apart from other background causes and
        // match it to a user report of foregrounding/backgrounding.
        .onChange(of: scenePhase) { oldPhase, phase in
            // Save on the way OUT of active, not only on background: a force-quit from
            // the app switcher kills the app within milliseconds of `.background`, before
            // Mosh's state is captured (device 2026-12-19: two resumes with no saved
            // state). The switcher opening makes the app `.inactive` first, which leaves
            // time to finish. Cost: Control Center / Notification Center / a call also
            // pass through `.inactive`, and the session re-homes when they close. A Face ID
            // prompt the app raised itself, or a first Mosh connect with no resume record
            // yet (no first frame), does not suspend (`moshPhaseAction`).
            // Suspend is idempotent (no live Mosh session → no-op).
            let didFlush = phase == .background || (phase == .inactive && oldPhase == .active)
            if didFlush {
                vm.disarmAutoSpace()
                vm.flushPredictor()
                vm.suspendMoshForBackground(from: appScenePhase(oldPhase), to: appScenePhase(phase))
            }
            if phase == .active {
                // An SSH session whose tmux gestures gave up gets them back on return.
                vm.noteForegroundForTmuxControl()
                // Warm foreground: re-home the mosh session suspended on background.
                // If nothing was resumable (record gone) but we suspended, the cover
                // was pinned open by `moshSuspendedForResume` and its `.onChange` won't
                // re-fire (state stayed `.idle`), dismiss here so we don't strand a
                // blank cover. A successful re-home returns true and drove `.shell`.
                // The password form and the raw "Reconnect?" prompt sit on `.idle` while they
                // wait for the user (a password manager or Face ID autofill briefly takes the
                // app out of the foreground): neither is a finished session to dismiss.
                // While this screen presents another (a nested session from an ssh:// link
                // or the host picker, Settings), dismissing would take that one down with
                // it: wait until it closes (`onChange(of: presentsNestedScreen)` below).
                let reHomed = vm.resumeMoshOnForegroundIfNeeded(isAwaitingPassword: needsPasswordEntry)
                if !reHomed, case .idle = vm.state, vm.resumeFailure == nil,
                   !needsPasswordEntry, vm.resumeRawPrompt == nil, !presentsNestedScreen {
                    dismiss()
                }
            }
            DebugLog.shared.log(.lifecycle,
                "app scenePhase: \(phaseLabel(oldPhase)) → \(phaseLabel(phase)) flushedPredictor=\(didFlush)")
        }
        // The screen this one presented closed. If the foreground re-home found nothing to
        // bring back while it was up, the dismiss it held off happens now.
        .onChange(of: presentsNestedScreen) { _, presenting in
            guard !presenting, case .idle = vm.state, vm.resumeFailure == nil, !needsPasswordEntry,
                  vm.resumeRawPrompt == nil, !vm.moshSuspendedForResume else { return }
            dismiss()
        }
    }

    /// True while this screen presents another on top: a nested session (an ssh:// link's
    /// cover) or one of the session sheets (the host picker, which can open a session of
    /// its own, Settings, the launcher, tips).
    private var presentsNestedScreen: Bool {
        quickConnectHost != nil || vm.presentedSheet != nil
    }

    /// The modal a Cmd-shortcut asked for (Phase 4e).
    @ViewBuilder private func sessionSheet(_ sheet: SessionSheet) -> some View {
        switch sheet {
        case .settings:
            SettingsView(keybarSettings: AppStores.shared.keybarSettings,
                         session: vm.sessionControls)
        case .launcher:
            NavigationStack { MacroLibraryView(store: AppStores.shared.keybarSettings, showsDoneButton: true) }
        case .tips:
            NavigationStack { TipsView(tmuxOnScreen: vm.tmuxOnScreen) }
        case .hostPicker:
            HostListView(isSessionPicker: true)
        case let .quickConnect(target):
            QuickConnectSheet(
                target: target,
                onConnect: {
                    let host = try? vm.hostForSSHTarget(target)
                    vm.presentedSheet = nil
                    if let host { quickConnectHost = IdentifiableHost(host) }
                },
                onCancel: { vm.presentedSheet = nil })
        }
    }

    // MARK: - Lifecycle logging

    /// Readable label for a `ScenePhase`, for the `.lifecycle` fg/bg transition log.
    private func phaseLabel(_ phase: ScenePhase) -> String {
        switch phase {
        case .active: "active"
        case .inactive: "inactive"
        case .background: "background"
        @unknown default: "unknown(\(String(describing: phase)))"
        }
    }

    /// The Kit phase for a `ScenePhase` (`moshPhaseAction`). An unknown future phase
    /// counts as active: it never suspends a session.
    private func appScenePhase(_ phase: ScenePhase) -> AppScenePhase {
        switch phase {
        case .active: .active
        case .inactive: .inactive
        case .background: .background
        @unknown default: .active
        }
    }

    /// Diagnostic-only (2026-08-08): logs SwiftUI's view of the terminal mount point's geometry
    /// (available size + safe-area insets) so an app-switch capture pairs with the UIView-side
    /// `geo:raw-container` line. This answers whether SwiftUI is the layer that hands down the
    /// unstable bounds (keybar-included ~499 vs keybar-excluded ~431) and whether its
    /// `safeAreaInsets.bottom` signals the keybar the UIView's own `safeAreaInsets` does not.
    /// No layout effect (mounted in a zero-effect `.background(GeometryReader)`).
    private func logSwiftUIGeometry(_ proxy: GeometryProxy, phase: String) {
        let s = proxy.size
        let sa = proxy.safeAreaInsets
        DebugLog.shared.log(.geometry,
            "geo:swiftui phase=\(phase) size=\(Int(s.width))x\(Int(s.height)) "
            + "sa=(t\(Int(sa.top)),b\(Int(sa.bottom)),l\(Int(sa.leading)),tr\(Int(sa.trailing)))")
    }

    // MARK: - Credential resolution

    /// Attempts to load the stored password from the Keychain secret store.
    /// If found, connects immediately. If not, shows the manual password prompt.
    private func resolveCredentials() {
        guard !credentialsResolved else { return }
        defer { resolving = false }
        credentialsResolved = true

        // Launch-resume: if this session was opened by the resume flow with a concrete
        // action, execute it (cold Mosh reattach or the raw-SSH prompt) instead of a
        // fresh connect. `executeResume` returns false only for `.none`, which falls
        // through to the normal credential resolution below.
        if let resume, resume != .none {
            DebugLog.shared.log(.connect, "session:resume execute host=\(logHost(host.label))")
            if vm.executeResume(resume, host: host) { return }
        }

        connectFromCredentials()
    }

    /// Connects with what the host already has (a key or a stored password), or shows the
    /// password form when it has neither. Also what Retry runs.
    private func connectFromCredentials() {
        let defaults = (try? AppStores.shared.hosts.defaults()) ?? Defaults()
        let storedPassword = storedPassword()
        // Mirror the connect-path auth precedence so a key-configured host never
        // gets stuck on the password prompt (the "key auth coming in 2b" regression).
        switch credentialResolution(hasUsableKey: hostHasUsableKey(defaults: defaults),
                                     hasStoredPassword: storedPassword != nil) {
        case .connectWithKey:
            // `authenticate` tries each resolved key in order, then this password
            // (a stored one, if any). With no stored password it is empty and the
            // password step is skipped once a key has been tried.
            vm.connect(savedHost: currentHost, password: storedPassword ?? "")
        case .connectWithStoredPassword:
            password = storedPassword ?? ""
            vm.connect(savedHost: currentHost, password: password)
        case .promptForPassword:
            needsPasswordEntry = true
        }
    }

    /// Opens this host's editor at its older-algorithms section (the failure screen's
    /// "Allow outdated algorithms" step, where the warning for Tier 3 is).
    private func openAlgorithmEditor() { openStoredHostEditor(expandOlderAlgorithms: true) }

    /// Opens this host's editor from the failure screen's "Edit Host".
    private func openHostEditor() { openStoredHostEditor(expandOlderAlgorithms: false) }

    private func openStoredHostEditor(expandOlderAlgorithms: Bool) {
        guard let stored = vm.algorithmRetryHostFromStore() else { return }
        algorithmEditorHostID = stored.id
        algorithmEditorBefore = stored
        algorithmEditorPasswordGeneration = ConnectionViewModel.passwordWriteGeneration
        algorithmEditorHost = IdentifiableHost(stored, expandOlderAlgorithms: expandOlderAlgorithms)
    }

    /// The host as stored now: the editor can change it (or the older-algorithms sheet can)
    /// while this screen is up, and `host` is only the copy it was opened with.
    private var currentHost: Host { vm.storedHost(id: host.id) ?? host }

    /// The host's non-empty stored password, or nil (absent, unreadable, or empty).
    private func storedPassword() -> String? {
        ConnectionViewModel.storedPassword(for: currentHost)
    }

    /// True if any identity the host resolves to has its private key on this
    /// device, the same check `ConnectionViewModel.authenticate` gates on.
    private func hostHasUsableKey(defaults: Defaults) -> Bool {
        ConnectionViewModel.hasUsableKey(host: currentHost, defaults: defaults)
    }

    // MARK: - Password prompt

    /// Shown when the host has no stored `passwordRef` secret.
    private var passwordPrompt: some View {
        NavigationStack {
            Form {
                Section {
                    Text(host.label)
                        .font(.headline)
                        .foregroundStyle(Color(theme.text.primary))
                    Text(host.hostName)
                        .font(.caption)
                        .foregroundStyle(Color(theme.text.secondary))
                }

                Section("Authentication") {
                    SecureField("Password", text: $password)
                        .textContentType(.password)
                        .focused($passwordFocused)
                        .submitLabel(.go)
                        .disabled(vm.state == .connecting)
                        .onSubmit { submitPassword() }
                    // This prompt only appears when the host has no usable key. Key
                    // auth is used automatically for hosts with an assigned identity.
                    Text("Enter your password. To sign in with an SSH key instead, edit this host and add a key.")
                        .font(.caption)
                        .foregroundStyle(Color(theme.text.secondary))
                }

                Section {
                    Button {
                        submitPassword()
                    } label: {
                        if vm.state == .connecting {
                            ProgressView()
                        } else {
                            Text("Connect")
                        }
                    }
                    .disabled(password.isEmpty || vm.state == .connecting)
                }

                if case .failed(let message) = vm.state,
                   vm.connectFailure?.cause != .passwordNeeded {
                    Section {
                        if let failure = vm.connectFailure {
                            ConnectFailureView(failure: failure, centered: false,
                                               onConnectWithSSH: { vm.connectWithSSHThisTime() },
                                               onAllowOlderAlgorithms: { vm.allowOlderAlgorithmsAndRetry() },
                                               onOpenAlgorithmSettings: { openAlgorithmEditor() },
                                               onEditHost: { openHostEditor() })
                        } else {
                            Text(message)
                                .font(.caption)
                                .foregroundStyle(.red)
                        }
                    }
                }
            }
            .navigationTitle("Connect")
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("Cancel") { InputClickFeedback.play(); vm.cancelConnectAttempt(); dismiss() }
                }
            }
            .onAppear { focusPasswordSoon() }
        }
    }

    /// Focuses the password field a moment later: a field that is being re-enabled in the
    /// same update (it is disabled while connecting) ignores an immediate focus request.
    private func focusPasswordSoon() {
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 200_000_000)
            passwordFocused = true
        }
    }

    /// Connects with the typed password. The form stays up so a rejection lands back in it.
    private func submitPassword() {
        guard !password.isEmpty, vm.state != .connecting else { return }
        InputClickFeedback.play()
        credentialsResolved = true
        vm.connect(savedHost: currentHost, password: password)
    }

    // MARK: - Status / connecting / error

    /// Covers the mounted terminal while `vm.connectOverlay` is up. Same spinner + label
    /// as `statusView`'s `.connecting` case, on the terminal's own background so the
    /// reveal does not flash a different color. `contentShape` + hit testing + an empty
    /// tap handler make it swallow every touch (nothing reaches the terminal's gesture
    /// engine or tmux while the launch is in flight).
    private func connectingOverlay(label: String, showsDisconnect: Bool = false) -> some View {
        ZStack {
            Color(theme.terminal.bg)
            VStack(spacing: 20) {
                ProgressView()
                    .scaleEffect(1.5)
                Text(label)
                    .foregroundStyle(Color(theme.text.secondary))
                if showsDisconnect {
                    Button("Disconnect") { InputClickFeedback.play(); vm.disconnect() }
                        .buttonStyle(.bordered)
                }
            }
        }
        .accessibilityElement(children: .contain)
        .contentShape(Rectangle())
        .allowsHitTesting(true)
        .onTapGesture {}
    }

    /// Shown while connecting or on failure (when not in the password prompt).
    /// Wraps content in a `NavigationStack` so a Close button is always reachable,
    /// unlike `passwordPrompt`, this view may be shown without any surrounding nav host.
    private var statusView: some View {
        NavigationStack {
            VStack(spacing: 20) {
                switch vm.state {
                case .idle:
                    // Transient state on the way OUT (a clean exit / disconnect sets
                    // .idle, then .onChange fires dismiss()). Render nothing so the
                    // connecting spinner does not flash for a frame before the view
                    // dismisses to the connection list. A fresh pre-connect session is
                    // .resolving or .connecting, never .idle here, so blank is correct.
                    Color.clear
                case .connecting:
                    ProgressView()
                        .scaleEffect(1.5)
                    Text("Connecting to \(currentHost.label)…")
                        .foregroundStyle(Color(theme.text.secondary))
                case .failed(let message):
                    Image(systemName: "exclamationmark.triangle")
                        .font(.largeTitle)
                        .foregroundStyle(Color(theme.state.broken))
                    Group {
                        if let failure = vm.connectFailure {
                            ConnectFailureView(failure: failure,
                                               onConnectWithSSH: { vm.connectWithSSHThisTime() },
                                               onAllowOlderAlgorithms: { vm.allowOlderAlgorithmsAndRetry() },
                                               onOpenAlgorithmSettings: { openAlgorithmEditor() },
                                               onEditHost: { openHostEditor() })
                        } else {
                            Text(message)
                                .multilineTextAlignment(.center)
                                .foregroundStyle(Color(theme.text.primary))
                        }
                    }
                    .padding(.horizontal, 32)
                    HStack(spacing: 16) {
                        Button("Close") { InputClickFeedback.play(); vm.cancelConnectAttempt(); dismiss() }
                            .buttonStyle(.bordered)
                        // A rejected password never reaches here: SessionView's `.onChange`
                        // sends it back to the password form instead, so Retry only ever
                        // repeats a key or stored-password sign-in.
                        Button("Retry") {
                            InputClickFeedback.play()
                            if password.isEmpty {
                                connectFromCredentials()
                            } else {
                                // A typed password the server accepted earlier (the session
                                // later dropped): reuse it. A rejected one is cleared, never here.
                                vm.connect(savedHost: currentHost, password: password)
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(Color(theme.accent.primary))
                    }
                case .shell:
                    // Handled in the outer `Group`, this branch is unreachable here.
                    EmptyView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("Close") { InputClickFeedback.play(); vm.cancelConnectAttempt(); dismiss() }
                }
            }
        }
    }
}

/// The small "≡" corner button over a live session. Shown only while the keybar is not
/// on screen (`sessionMenuButtonVisible`); observes the keybar settings itself so a
/// settings change re-renders only this button, not the whole session view.
private struct SessionMenuButton: View {
    @ObservedObject var vm: ConnectionViewModel
    @ObservedObject var hardwareKeyboard: HardwareKeyboardMonitor
    @ObservedObject private var keybarSettings = AppStores.shared.keybarSettings
    @Environment(\.theme) private var theme

    private var visible: Bool {
        sessionMenuButtonVisible(
            inShell: vm.state == .shell,
            keybarAttached: vm.keybarAttached,
            hardwareKeyboardConnected: hardwareKeyboard.isConnected,
            hideKeybarWithHardwareKeyboard: keybarSettings.settings.hideKeybarWithHardwareKeyboard)
    }

    var body: some View {
        if visible {
            Image(systemName: "line.3.horizontal")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Color(theme.text.secondary))
                .frame(width: 32, height: 32)
                .background(Color(theme.surface.panel).opacity(0.85), in: Circle())
                // A 44pt touch target around the 32pt disc.
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
                .padding(.top, 0).padding(.trailing, 2)
                .onTapGesture {
                    InputClickFeedback.play()
                    vm.presentedSheet = .settings
                }
                .onLongPressGesture {
                    InputClickFeedback.play()
                    vm.requestKeyboardFocus()
                }
                .accessibilityElement()
                .accessibilityLabel("Session menu")
                .accessibilityHint("Opens Settings with Reconnect and Disconnect.")
                .accessibilityAddTraits(.isButton)
                .accessibilityAction(named: "Show keyboard") { vm.requestKeyboardFocus() }
        }
    }
}
