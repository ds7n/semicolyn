// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import SemicolynKit

/// Identifies a launch-resume presentation: the resolved saved host plus the pure
/// `ResumeAction` to execute. `id` is the record's session id (stable, unique per
/// resumable session) so `.fullScreenCover(item:)` presents exactly once.
private struct ResumeTarget: Identifiable {
    let host: Host
    let action: ResumeAction
    var id: UUID {
        switch action {
        case .coldReattach(let r), .promptRaw(let r): return r.sessionID
        case .reforeground, .none: return host.id
        }
    }
}

/// Root host-library screen. Shows an empty-state CTA when no hosts exist;
/// otherwise a searchable list where each row can be tapped to connect, swiped for
/// Edit / Delete, or long-pressed for Connect / Edit / Duplicate / Delete. The
/// toolbar also offers "Connect to user@host…" (`QuickConnectEntrySheet`).
struct HostListView: View {
    /// True when this list is the picker opened from inside a live session (⇧⌘N): it never
    /// runs the launch-resume sweep (the live session's own record would be offered back to
    /// it) and has a Cancel button.
    var isSessionPicker = false
    @StateObject private var vm = HostListViewModel()
    @Environment(\.theme) private var theme
    @Environment(\.dismiss) private var dismiss
    /// `nil` means the editor is closed; `.creating` opens it for a new host;
    /// `.editing(host)` opens it for an existing host.
    @State private var editorMode: HostEditorMode?
    /// Whether the top-level Settings sheet is presented.
    @State private var showingSettings = false
    /// Non-nil when the user has tapped a saved host to connect (Task 8).
    @State private var connectingHost: IdentifiableHost?
    /// Non-nil when launch-resume resolved an actionable record: presents a session
    /// cover that executes the action (cold reattach or the raw-SSH prompt).
    @State private var resumeTarget: ResumeTarget?
    /// Guards the once-per-launch resume sweep so re-entering `onAppear` (e.g. after a
    /// sheet dismiss) never re-triggers it.
    @State private var didRunResume = false
    /// A host swiped for Delete, awaiting confirmation.
    @State private var pendingDelete: Host?
    /// The Hosts search text (`filterHosts`).
    @State private var search = ""
    /// Whether the "Connect to user@host…" sheet is up.
    @State private var showingQuickConnect = false
    /// The host chosen in that sheet, connected once the sheet has gone away.
    @State private var quickConnectHost: Host?
    /// Non-nil when saving the quick-connect host failed (shown in an alert).
    @State private var quickConnectError: String?
    /// A save failure raised while the sheet is closing, shown once it is gone (an alert
    /// raised during a sheet's dismissal is dropped).
    @State private var pendingQuickConnectError: String?
    /// Whether the Tips & Gestures sheet (from the empty state) is up.
    @State private var showingTips = false
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        NavigationStack {
            Group {
                switch vm.load {
                case .hosts: hostList
                case .hostsStale:
                    hostList.safeAreaInset(edge: .top) {
                        Text("Couldn't refresh your hosts. Showing the last list.")
                            .font(.footnote)
                            .foregroundStyle(Color(theme.state.warning))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                            .background(.bar)
                    }
                case .empty: emptyState
                case .unreadable: unreadableState
                }
            }
            .navigationTitle("Hosts")
            .toolbar {
                ToolbarItemGroup(placement: .navigationBarLeading) {
                    if isSessionPicker {
                        Button("Cancel") { InputClickFeedback.play(); dismiss() }
                    }
                    Button {
                        InputClickFeedback.play()
                        showingSettings = true
                    } label: {
                        Image(systemName: "gearshape")
                    }
                    .accessibilityLabel("Settings")
                }
                ToolbarItemGroup(placement: .navigationBarTrailing) {
                    Button {
                        InputClickFeedback.play()
                        showingQuickConnect = true
                    } label: {
                        Image(systemName: "bolt.horizontal")
                    }
                    .accessibilityLabel("Connect to user@host…")
                    Button {
                        InputClickFeedback.play()
                        editorMode = .creating
                    } label: {
                        Image(systemName: "plus")
                    }
                    .accessibilityLabel("Add Host")
                }
            }
            .onAppear {
                vm.reload()
                runLaunchResumeIfNeeded()
            }
            // A list loaded while the phone was locked (an early launch) can be read now.
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { vm.reload() }
            }
            // Settings sheet, Task 4. Reload on dismiss: deleting an SSH key there
            // rewrites the hosts that used it.
            .sheet(isPresented: $showingSettings, onDismiss: { vm.reload() }) {
                SettingsView(keybarSettings: AppStores.shared.keybarSettings)
            }
            .sheet(isPresented: $showingTips) {
                NavigationStack { TipsView() }
            }
            // Connect to user@host…: find-or-create the host, then connect.
            // The session cover opens once the sheet is gone (two presentations at once
            // would drop the second).
            .sheet(isPresented: $showingQuickConnect, onDismiss: {
                vm.reload()
                if let message = pendingQuickConnectError {
                    pendingQuickConnectError = nil
                    quickConnectError = message
                }
                if let host = quickConnectHost {
                    quickConnectHost = nil
                    connectingHost = IdentifiableHost(host)
                }
            }) {
                QuickConnectEntrySheet(
                    onConnect: { target in
                        do {
                            quickConnectHost = try ConnectionViewModel.savedOrNewHost(for: target)
                        } catch {
                            pendingQuickConnectError = "The host couldn't be saved, so Semicolyn didn't connect. \(error.localizedDescription)"
                        }
                        showingQuickConnect = false
                    },
                    onCancel: { showingQuickConnect = false })
            }
            // Session cover, Task 8: tap a saved host to connect.
            .fullScreenCover(item: $connectingHost, onDismiss: { vm.reload() }) { wrapper in
                SessionView(host: wrapper.host)
            }
            // Launch-resume cover: opens a session that executes the resolved
            // ResumeAction (cold Mosh reattach, or the raw-SSH reconnect prompt).
            .fullScreenCover(item: $resumeTarget, onDismiss: { vm.reload() }) { target in
                SessionView(host: target.host, resume: target.action)
            }
            // Host editor sheet, Task 3.
            .sheet(item: $editorMode, onDismiss: { vm.reload() }) { mode in
                switch mode {
                case .creating:
                    HostEditorView(creating: true)
                case .duplicating(let draft):
                    HostEditorView(creating: true, template: draft)
                case .editing(let host):
                    HostEditorView(editing: host)
                }
            }
            // Swipe Delete asks first, with the same message as the editor's Delete.
            .confirmationDialog(
                "Delete “\(pendingDelete?.label ?? "")”?",
                isPresented: Binding(get: { pendingDelete != nil },
                                     set: { if !$0 { pendingDelete = nil } }),
                titleVisibility: .visible,
                presenting: pendingDelete
            ) { host in
                Button("Delete", role: .destructive) {
                    InputClickFeedback.play()
                    vm.delete(host)
                    pendingDelete = nil
                }
                Button("Cancel", role: .cancel) { pendingDelete = nil }
            } message: { _ in
                Text(hostDeleteMessage)
            }
            // Delete-refusal alert.
            .alert(
                "Can't Delete “\(vm.deleteErrorHostLabel)”",
                isPresented: Binding(
                    get: { vm.deleteError != nil },
                    set: { if !$0 { vm.deleteError = nil } }
                )
            ) {
                Button("OK", role: .cancel) { InputClickFeedback.play(); vm.deleteError = nil }
            } message: {
                Text(vm.deleteError ?? "")
            }
            .alert(
                "Couldn't Connect",
                isPresented: Binding(
                    get: { quickConnectError != nil },
                    set: { if !$0 { quickConnectError = nil } }
                )
            ) {
                Button("OK", role: .cancel) { InputClickFeedback.play(); quickConnectError = nil }
            } message: {
                Text(quickConnectError ?? "")
            }
        }
    }

    // MARK: - Launch resume

    /// Run the once-per-launch resume sweep: reconcile orphans, decide (pure), and, for
    /// an actionable result (`.coldReattach` / `.promptRaw`), resolve the host and open
    /// the resume cover. `isWarm: false`: a cold app launch has no surviving live VM, so
    /// the App only ever handles the cold + prompt cases here. A `.none` result (or an
    /// unresolvable host) leaves the user on the host list. Idempotent via `didRunResume`.
    private func runLaunchResumeIfNeeded() {
        guard !isSessionPicker, !didRunResume else { return }
        didRunResume = true
        let action = AppStores.shared.resume.resumeOnLaunch(isWarm: false)
        switch action {
        case .coldReattach(let record), .promptRaw(let record):
            guard let host = (try? AppStores.shared.hosts.host(id: record.hostID)) ?? nil else {
                DebugLog.shared.log(.connect, "resume:launch host \(record.hostID) unresolved → host list")
                return
            }
            DebugLog.shared.log(.connect, "resume:launch present host=\(logHost(host.label))")
            resumeTarget = ResumeTarget(host: host, action: action)
        case .reforeground, .none:
            // Nothing to reforeground on a cold launch; normal host-list landing.
            return
        }
    }

    // MARK: - Empty state

    private var emptyState: some View {
        ContentUnavailableView {
            Label("No Hosts Yet", systemImage: "server.rack")
        } description: {
            Text("You'll need the server's address, your username, and a password or SSH key. You can create a key in the next step.")
        } actions: {
            Button {
                InputClickFeedback.play()
                editorMode = .creating
            } label: {
                Text("Add Host")
                    .font(.headline)
                    .frame(minWidth: 200, minHeight: 28)
            }
            .buttonStyle(.borderedProminent)

            Button {
                InputClickFeedback.play()
                showingQuickConnect = true
            } label: {
                Text("Connect to user@host…")
                    .frame(minWidth: 200, minHeight: 28)
            }
            .buttonStyle(.bordered)

            HStack(spacing: 16) {
                Button("Settings") { InputClickFeedback.play(); showingSettings = true }
                Text("·").foregroundStyle(Color(theme.text.secondary)).accessibilityHidden(true)
                Button("Tips & Gestures") { InputClickFeedback.play(); showingTips = true }
            }
            .font(.footnote)
            .padding(.top, 8)
        }
    }

    private var unreadableState: some View {
        VStack(spacing: 12) {
            Text("Your hosts can't be read right now")
                .font(.headline)
                .foregroundStyle(Color(theme.text.primary))
            Text("They're still saved. This can happen while your phone is locked. Unlock it and try again.")
                .font(.subheadline)
                .foregroundStyle(Color(theme.text.secondary))
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
            Button("Try Again") { InputClickFeedback.play(); vm.reload() }
                .buttonStyle(.bordered)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Host list

    private var hostList: some View {
        List {
            ForEach(filterHosts(vm.hosts, query: search), id: \.id) { host in
                Button {
                    InputClickFeedback.play()
                    connectingHost = IdentifiableHost(host)
                } label: {
                    HostRow(host: host, subtitle: hostRowSubtitle(host, defaults: vm.defaults))
                }
                .buttonStyle(.plain)
                .contextMenu {
                    Button {
                        connectingHost = IdentifiableHost(host)
                    } label: {
                        Label("Connect", systemImage: "play")
                    }
                    Button {
                        editorMode = .editing(host)
                    } label: {
                        Label("Edit", systemImage: "pencil")
                    }
                    Button {
                        editorMode = .duplicating(vm.duplicateDraft(host))
                    } label: {
                        Label("Duplicate", systemImage: "plus.square.on.square")
                    }
                    // Confirmed first, same dialog as the swipe.
                    Button(role: .destructive) {
                        pendingDelete = host
                    } label: {
                        Label("Delete", systemImage: "trash")
                    }
                }
                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                    // Delete action: confirmed first. Not `role: .destructive`, which
                    // animates the row away before the user has confirmed.
                    Button {
                        InputClickFeedback.play()
                        pendingDelete = host
                    } label: {
                        Label("Delete", systemImage: "trash")
                    }
                    .tint(.red)

                    // Edit action
                    Button {
                        InputClickFeedback.play()
                        editorMode = .editing(host)
                    } label: {
                        Label("Edit", systemImage: "pencil")
                    }
                    .tint(Color(theme.accent.primary))
                }
            }
        }
        .searchable(text: $search, prompt: "Search hosts")
        .overlay {
            if filterHosts(vm.hosts, query: search).isEmpty {
                ContentUnavailableView.search(text: search)
            }
        }
    }
}

// MARK: - Host row

/// A single row in the host list: name on top, `user@host:port` (and Mosh) in muted
/// text below, leaving out defaults and anything the name already says.
private struct HostRow: View {
    let host: Host
    let subtitle: String?
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(host.label)
                .font(.body)
                .foregroundStyle(Color(theme.text.primary))
            if let subtitle {
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(Color(theme.text.secondary))
            }
        }
        .padding(.vertical, 2)
        // Fill the row width and make the whole area (not just the text glyphs)
        // the button's hit target, so a tap anywhere in the row connects.
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }
}

// MARK: - Editor mode

/// Discriminates between the two entry points for the host editor sheet.
private enum HostEditorMode: Identifiable {
    case creating
    case editing(Host)
    /// A new host pre-filled from a copy of an existing one (Duplicate); not saved yet.
    case duplicating(Host)

    var id: String {
        switch self {
        case .creating: return "creating"
        case .duplicating(let host): return "duplicating-" + host.id.uuidString
        case .editing(let host): return host.id.uuidString
        }
    }
}

// MARK: - Identifiable wrapper for Host (Task 8)

/// `Host` itself does not conform to `Identifiable`, so `.fullScreenCover(item:)`
/// (and any other `item:`-based modifier) requires a thin wrapper that provides a
/// stable, Identifiable id. Using the host's own `UUID` keeps identity trivially
/// stable and avoids any alloc overhead beyond the box itself.
private struct IdentifiableHost: Identifiable {
    let id: UUID
    let host: Host
    init(_ host: Host) { self.id = host.id; self.host = host }
}
