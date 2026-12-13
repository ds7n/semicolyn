// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import SemicolynKit

/// Single-scrollable host editor, handles both create and edit.
///
/// Sections always expanded for v1: Basics (name, address, user, port) and
/// Sign-in (identities pill row + password toggle). Sections 3-9 are deferred to
/// later tasks. Validation spine is wired to `HostFormValidation` via
/// `HostEditorViewModel`; soft-block issues render as non-blocking inline banners.
struct HostEditorView: View {
    // `vm`/`theme` are accessed from the section extensions in
    // HostEditorView+Sections (a separate file), so they must be at least
    // `internal`, Swift `private` is file-scoped and would not compile there.
    @StateObject var vm: HostEditorViewModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.theme) var theme

    /// Whether to show the discard-confirmation action sheet.
    @State private var showingDiscardConfirm = false
    /// Resolved defaults (loaded once on appear for hint labels).
    /// `internal` (not `private`): read by the section extensions in a separate file.
    @State var defaults: Defaults = Defaults()
    // Fix 4, touched tracking (gate required-field banners)
    /// True once the user has interacted with the Label field.
    @State private var labelTouched = false
    /// True once the user has interacted with the Hostname field.
    @State private var hostNameTouched = false

    // Task 4, collapsible section expansion state
    /// Whether the Connection section is expanded.
    @State var connectionExpanded = false
    /// Whether the Jump chain section is expanded.
    @State var jumpChainExpanded = false
    /// Whether the Port forwarding section is expanded.
    @State var portForwardingExpanded = false

    // Task 5, collapsible section expansion state
    /// Whether the Mosh section is expanded.
    @State var moshExpanded = false
    /// Whether the Tailscale section is expanded.
    @State var tailscaleExpanded = false
    /// Whether the tmux section is expanded.
    @State var tmuxExpanded = false
    /// Whether the Privacy section is expanded.
    @State var privacyExpanded = false
    /// Whether the Older algorithms section is expanded.
    @State var olderAlgorithmsExpanded = false
    /// Open with the Older algorithms section expanded (the failure screen's deep link).
    private let expandOlderAlgorithms: Bool

    // Task 6, identity picker state
    /// Whether the inline identity picker half-sheet is presented.
    @State private var showingIdentityPicker = false

    // Task 5, delete flow state
    /// Whether the delete confirmation sheet is presented.
    @State var showingDeleteConfirm = false
    /// Non-nil when a delete was refused because the host is a referenced jumphost.
    /// Cleared by the delete refusal banner's dismiss action.
    @State var deleteRefusalReferrers: [HostRef]? = nil
    /// Non-nil when an unexpected save or delete error occurs; drives the generic error alert.
    @State private var genericError: String? = nil

    // MARK: - Init

    init(creating: Bool, template: Host? = nil) {
        _vm = StateObject(wrappedValue: HostEditorViewModel(creating: creating, template: template))
        expandOlderAlgorithms = false
    }

    init(editing host: Host, expandOlderAlgorithms: Bool = false) {
        _vm = StateObject(wrappedValue: HostEditorViewModel(editing: host))
        self.expandOlderAlgorithms = expandOlderAlgorithms
    }

    // MARK: - Computed

    /// Whether anything changed since the form opened (`HostEditorViewModel.hasChanges`).
    private var hasChanges: Bool { vm.hasChanges }

    private var title: String {
        vm.isNew ? "New Host" : vm.host.label.isEmpty ? "Edit Host" : vm.host.label
    }

    /// What unset fields fall back to: the Connection Defaults value, else the built-in.
    /// `internal`: read by the section extensions in a separate file.
    var fallbacks: InheritedFallbacks { InheritedFallbacks(defaults: vm.defaults) }

    // MARK: - Body

    var body: some View {
        NavigationStack {
            Form {
                basicsSection
                authSection
                connectionSection
                tmuxSection
                privacySection
                olderAlgorithmsSection
                if selectedTransport == .mosh {
                    moshSection
                }
                // Stored but not applied yet: hidden until wired (`UnwiredOptions`).
                if UnwiredOptions.jumpChain { jumpChainSection }
                if UnwiredOptions.portForwarding { portForwardingSection }
                if UnwiredOptions.tailscale { tailscaleSection }
                if !vm.isNew {
                    deleteSection
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { toolbarContent }
            .onAppear {
                defaults = (try? AppStores.shared.hosts.defaults()) ?? Defaults()
                vm.revalidate()
                applyInitialExpansion()
            }
            .onChange(of: vm.issues) { _, _ in
                syncSectionAutoExpand()
            }
        }
        // Swiping the sheet down would throw away unsaved edits with no prompt: block it
        // while the form is dirty (Cancel asks first).
        .interactiveDismissDisabled(hasChanges)
        // Task 6, inline identity picker half-sheet
        .sheet(isPresented: $showingIdentityPicker) {
            IdentityPickerSheet(alreadyUsed: Set(vm.host.identities.value ?? [])) { identity in
                var ids = vm.host.identities.value ?? []
                if !ids.contains(identity.id) {
                    ids.append(identity.id)
                }
                vm.host.identities = .explicit(ids)
                vm.revalidate()
            }
            .presentationDetents([.medium, .large])
        }
        .confirmationDialog(
            "You have unsaved changes.",
            isPresented: $showingDiscardConfirm,
            titleVisibility: .visible
        ) {
            Button("Discard Changes", role: .destructive) { InputClickFeedback.play(); dismiss() }
            Button("Keep Editing", role: .cancel) {}
        }
        // Task 5, delete confirmation sheet
        .confirmationDialog(
            "Delete “\(vm.host.label)”?",
            isPresented: $showingDeleteConfirm,
            titleVisibility: .visible
        ) {
            Button("Delete", role: .destructive) { InputClickFeedback.play(); performDelete() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(hostDeleteMessage)
        }
        // Task 5, delete refusal alert (host is referenced as jumphost)
        .alert(
            "Can't Delete “\(vm.host.label)”",
            isPresented: Binding(
                get: { deleteRefusalReferrers != nil },
                set: { if !$0 { deleteRefusalReferrers = nil } }
            )
        ) {
            Button("OK", role: .cancel) { InputClickFeedback.play(); deleteRefusalReferrers = nil }
        } message: {
            if let referrers = deleteRefusalReferrers {
                let names = referrers.map { $0.label.isEmpty ? $0.id.uuidString : $0.label }
                    .joined(separator: ", ")
                Text("Used as jumphost by: \(names). Remove these references first.")
            }
        }
        // Generic error alert, unexpected save or delete failures
        .alert("Error", isPresented: Binding(
            get: { genericError != nil },
            set: { if !$0 { genericError = nil } }
        )) {
            Button("OK", role: .cancel) { InputClickFeedback.play(); genericError = nil }
        } message: {
            Text(genericError ?? "")
        }
    }

    // MARK: - Toolbar

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItem(placement: .navigationBarLeading) {
            Button("Cancel") {
                InputClickFeedback.play()
                if hasChanges {
                    showingDiscardConfirm = true
                } else {
                    dismiss()
                }
            }
        }
        // No "unsaved / up to date" subtitle: Save already reflects change state.
        ToolbarItem(placement: .principal) {
            Text(title)
                .font(.headline)
                .foregroundStyle(Color(theme.text.primary))
        }
        ToolbarItem(placement: .navigationBarTrailing) {
            Button("Save") {
                InputClickFeedback.play()
                performSave()
            }
            .disabled(!vm.canSave)
            .fontWeight(vm.canSave ? .semibold : .regular)
            .foregroundStyle(
                vm.canSave
                    ? Color(theme.accent.primary)
                    : Color(theme.text.secondary)  // Fix 5, was theme.text.muted
            )
        }
    }

    // MARK: - Basics section

    private var basicsSection: some View {
        Section("Basics") {
            // Label (required)
            LabeledContent {
                TextField("Required, e.g. Home server", text: $vm.host.label)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .onChange(of: vm.host.label) { _, _ in
                        labelTouched = true  // Fix 4, mark touched on first edit
                        vm.revalidate()
                    }
            } label: {
                requiredLabel("Name", missing: vm.host.label.isEmpty)
            }

            // Hostname (required)
            LabeledContent {
                TextField("Required, e.g. example.com", text: $vm.host.hostName)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .keyboardType(.URL)
                    .onChange(of: vm.host.hostName) { _, _ in
                        hostNameTouched = true  // Fix 4, mark touched on first edit
                        vm.revalidate()
                    }
            } label: {
                requiredLabel("Address", missing: vm.host.hostName.isEmpty)
            }

            // User (optional, inheritable)
            LabeledContent {
                TextField(
                    userPlaceholder,
                    text: Binding(
                        get: { inheritedStringToText(vm.host.user) },
                        set: { vm.host.user = textToInheritedString($0) }
                    )
                )
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .onChange(of: vm.host.user) { _, _ in vm.revalidate() }
            } label: {
                Text("User")
                    .foregroundStyle(Color(theme.text.primary))
            }

            // Port (optional, inheritable)
            LabeledContent {
                TextField(
                    portPlaceholder,
                    text: Binding(
                        get: { inheritedIntToText(vm.host.port) },
                        set: { vm.host.port = textToInheritedInt($0) }
                    )
                )
                .keyboardType(.numberPad)
                .onChange(of: vm.host.port) { _, _ in vm.revalidate() }
            } label: {
                Text("Port")
                    .foregroundStyle(Color(theme.text.primary))
            }

            // Inline validation banners for Basics fields
            // Fix 4, gate required-field banners on touched state
            if labelTouched && hasIssue(.missingLabel) {
                IssueBanner(message: "Name is required to save.", severity: .hardBlock)
            }
            if duplicateLabelIssue != nil {
                IssueBanner(
                    message: "Another host is already named \u{201C}\(vm.host.label)\u{201D}. You can still save.",
                    severity: .softBlock
                )
            }
            // Fix 4, gate required-field banners on touched state
            if hostNameTouched && hasIssue(.missingHostName) {
                IssueBanner(message: "Address is required to save.", severity: .hardBlock)
            }
            addressAndPortBanners
            // Fix 2, gate no-user banner: suppress on a fresh untouched new-host form
            if hasNoUserIssue && ((!vm.isNew) || labelTouched || hostNameTouched) {
                IssueBanner(
                    message: "No user is set here or in Connection Defaults. Set one before you connect.",
                    severity: .softBlock
                )
            }
        }
    }

    /// A field label that says "Required" while the field is empty (shape, not just
    /// colour, and read aloud by VoiceOver); nothing extra once it is filled.
    private func requiredLabel(_ title: String, missing: Bool) -> some View {
        HStack(spacing: 4) {
            Text(title)
            if missing {
                Text("\u{2022}")
                    .font(.caption)
                    .foregroundStyle(Color(theme.state.broken))
                    .accessibilityLabel("Required")
            }
        }
    }

    /// Inline problems with the Address and Port values, with a one-tap fix when the
    /// Address holds a whole `user@host:port`.
    @ViewBuilder
    private var addressAndPortBanners: some View {
        ForEach(Array(vm.issues.enumerated()), id: \.offset) { _, issue in
            switch issue.kind {
            case .addressNotValid(let problem):
                IssueBanner(message: problem.message, severity: .hardBlock)
            case .addressHasExtras(let parts):
                VStack(alignment: .leading, spacing: 6) {
                    IssueBanner(message: HostAddressCheck.movable(parts).message ?? "", severity: .hardBlock)
                    Button(addressFixTitle(parts)) {
                        InputClickFeedback.play()
                        vm.applyAddressParts(parts)
                    }
                    .font(.caption.weight(.semibold))
                }
            case .portOutOfRange:
                IssueBanner(message: portProblem(vm.host.port.value) ?? "", severity: .hardBlock)
            default:
                EmptyView()
            }
        }
    }

    /// "Use alice, example.com and port 2222" for the one-tap Address fix.
    private func addressFixTitle(_ parts: HostAddressParts) -> String {
        var pieces = ["address \(parts.host)"]
        if let user = parts.user { pieces.insert("user \(user)", at: 0) }
        if let port = parts.port { pieces.append("port \(port)") }
        return "Use " + pieces.joined(separator: ", ")
    }

    // MARK: - Sign-in section

    private var authSection: some View {
        Section {
            // Identities pill row
            if let identityRefs = vm.host.identities.value, !identityRefs.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(identityRefs, id: \.self) { ref in
                            IdentityPill(identityRef: ref) {
                                vm.host.identities = removingIdentity(ref, from: vm.host.identities)
                                vm.revalidate()
                            }
                        }
                    }
                    .padding(.vertical, 4)
                }
            }

            // No key of its own: the Connection Defaults key (if any) is used.
            if vm.host.identities == .inherit,
               let defaultKey = fallbacks.identities.first {
                LabeledContent("SSH Key", value: defaultChoiceLabel(identityName(defaultKey)))
            }

            // Identity add button
            Button {
                InputClickFeedback.play()
                showingIdentityPicker = true
            } label: {
                Label(
                    vm.host.identities.value?.isEmpty ?? true
                        ? "Add SSH Key"
                        : "Add Another SSH Key",
                    systemImage: "plus.circle"
                )
                .foregroundStyle(Color(theme.accent.primary))
            }

            // Use password toggle
            Toggle(isOn: $vm.usePassword) {
                Text("Save a password")
                    .foregroundStyle(Color(theme.text.primary))
            }
            .onChange(of: vm.usePassword) { _, newValue in
                if !newValue {
                    vm.passwordText = ""
                    vm.changingPassword = false
                    vm.host.passwordRef = .inherit
                }
                vm.revalidate()
            }

            // Password row, only visible when toggle is on
            switch vm.passwordRow {
            case .off:
                EmptyView()
            case .saved:
                LabeledContent {
                    HStack(spacing: 16) {
                        Button("Change") {
                            InputClickFeedback.play()
                            vm.changingPassword = true
                        }
                        Button("Remove", role: .destructive) {
                            InputClickFeedback.play()
                            vm.usePassword = false
                        }
                    }
                    .buttonStyle(.borderless)
                } label: {
                    Label("Password saved", systemImage: "checkmark.circle")
                        .foregroundStyle(Color(theme.text.primary))
                }
            case .entering, .enteringEmpty:
                passwordField
                if vm.passwordRow == .enteringEmpty {
                    IssueBanner(
                        message: vm.host.passwordRef.value != nil
                            ? "Leave this empty to keep the saved password."
                            : "Enter a password to save, or turn this off. Nothing is saved while it is empty.",
                        severity: .softBlock)
                }
            }

            if vm.usePassword && hasIssue(.stalePasswordRef) {
                IssueBanner(
                    message: "Linked password missing. Re-enter the password or remove it.",
                    severity: .hardBlock
                )
            }

        } header: {
            Text("Sign-in")
        } footer: {
            // Matches `authenticateInOrder`: keys in order, then the saved password.
            Text("SSH keys are tried in order. The saved password is used if this host has no key on this device or the server rejects them.")
        }
    }

    private var passwordField: some View {
        LabeledContent {
            SecureField("Password", text: $vm.passwordText)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .onChange(of: vm.passwordText) { _, _ in vm.revalidate() }
        } label: {
            Text("Password")
                .foregroundStyle(Color(theme.text.primary))
        }
    }

    /// A saved key's display name, or a short id when it is not on this device.
    private func identityName(_ ref: IdentityRef) -> String {
        let all = (try? AppStores.shared.hosts.allIdentities()) ?? []
        return all.first(where: { $0.id == ref })?.displayName
            ?? String(ref.uuidString.prefix(8).lowercased())
    }

    // MARK: - Validation helpers

    // `internal` (not `private`): called from the section extensions in a separate file.
    func hasIssue(_ kind: ValidationIssue.Kind) -> Bool {
        vm.issues.contains { $0.kind == kind }
    }

    private var hasNoUserIssue: Bool {
        vm.issues.contains { $0.kind == .noUserSet }
    }

    private var duplicateLabelIssue: ValidationIssue? {
        vm.issues.first {
            if case .duplicateLabel = $0.kind { return true }
            return false
        }
    }

    // MARK: - Placeholder hints

    private var userPlaceholder: String { fallbacks.userPlaceholder }

    private var portPlaceholder: String { defaultPlaceholder(String(fallbacks.port)) }

    // MARK: - Expansion logic

    /// Sets initial expansion for sections 3-8 per the spec's rules:
    /// new host → all collapsed; edit → expand iff the section has a non-default value.
    /// Also applies auto-expand for any hard issue whose section should be visible.
    private func applyInitialExpansion() {
        if !vm.isNew {
            // Connection: expand if any Tier-2 field is explicit
            connectionExpanded =
                vm.host.serverAliveInterval != .inherit ||
                vm.host.serverAliveCountMax != .inherit ||
                vm.host.compression != .inherit ||
                vm.host.forwardAgent != .inherit ||
                vm.host.strictHostKeyChecking != .inherit ||
                vm.host.preferredAuthentications != .inherit

            // Jump chain: expand if proxyJump has any hops
            jumpChainExpanded = vm.host.proxyJump.value?.isEmpty == false

            // Port forwarding: expand if any forward list is non-empty
            portForwardingExpanded =
                vm.host.localForwards.value?.isEmpty == false ||
                vm.host.remoteForwards.value?.isEmpty == false ||
                vm.host.dynamicForwards.value?.isEmpty == false

            // Mosh: expand if mosh is explicitly configured
            moshExpanded = vm.host.mosh != .inherit

            // Tailscale: expand if tailscale is explicitly configured
            tailscaleExpanded = vm.host.tailscale != .inherit

            // tmux / Privacy: expand if the host sets any of their leaves
            let cfg = vm.host.semicolyn.value
            tmuxExpanded = cfg?.tmux?.useTmux != nil || cfg?.tmux?.sessionName != nil
            privacyExpanded = cfg?.predictor?.incognito != nil || cfg?.osc52?.allow != nil
            olderAlgorithmsExpanded = cfg?.allowLegacyAlgorithms == true || cfg?.allowDeprecatedAlgorithms == true
        }
        if expandOlderAlgorithms { olderAlgorithmsExpanded = true }
        // Auto-expand on hard issues (also triggered live via onChange → revalidate)
        syncSectionAutoExpand()
    }

    /// Expands a section if it contains a hard-block issue. Call after revalidate().
    /// Only expands; never collapses a user-opened section.
    func syncSectionAutoExpand() {
        let hasJumpIssue = vm.issues.contains { issue in
            if issue.kind == .jumpChainCycle { return true }
            if case .inlineJumpHostMissingHostName = issue.kind { return true }
            return false
        }
        if hasJumpIssue { jumpChainExpanded = true }

        let hasPortIssue = vm.issues.contains { issue in
            if case .localForwardMissingField = issue.kind { return true }
            if case .remoteForwardMissingField = issue.kind { return true }
            if case .dynamicForwardMissingField = issue.kind { return true }
            return false
        }
        if hasPortIssue { portForwardingExpanded = true }

        // Connection has no hard-block validation issues in v1, so it is never force-expanded here.
        // Add a block here if a Connection-scoped hard issue is introduced.
    }

    // MARK: - Delete action

    /// Routes the confirmed delete through `HostStore`. On success, dismisses the
    /// editor (the list reloads via its sheet `onDismiss`). On
    /// `StoreError.jumpHostInUse`, sets `deleteRefusalReferrers`, the refusal
    /// alert is presented by the `.alert` modifier above.
    func performDelete() {
        do {
            // The full delete (host keys, password, resume state), same as the Hosts list.
            try AppStores.shared.deleteHost(id: vm.host.id)
            dismiss()
        } catch StoreError.jumpHostInUse(let referrers) {
            deleteRefusalReferrers = referrers
        } catch {
            // Unexpected store error, surface via the generic error alert.
            genericError = "Couldn't delete this host. \(error.localizedDescription)"
        }
    }

    // MARK: - Save action

    private func performSave() {
        do {
            try vm.save()
            dismiss()
        } catch EditorSaveError.hardBlocksPresent {
            // Issues are already reflected in vm.issues; the view renders them.
            // The Save button is disabled when hard blocks exist, so this branch
            // should not be reached in practice; it guards against race conditions.
        } catch EditorSaveError.passwordCleanupFailed(let reason) {
            genericError = "The host was saved, but its old password couldn't be removed from the Keychain. \(reason)"
        } catch {
            // Unexpected storage error, surface via the generic error alert.
            genericError = "Couldn't save this host. \(error.localizedDescription)"
        }
    }
}

// MARK: - Identity pill

/// A small rounded pill showing the identity's display name, with an xmark (and a
/// "Remove from Host" context menu) that removes the key from this host. Resolves
/// the `IdentityRef` (UUID) against `allIdentities()` at render time; falls back to
/// a truncated UUID if the identity is not found.
private struct IdentityPill: View {
    let identityRef: IdentityRef
    let onRemove: () -> Void
    @Environment(\.theme) private var theme

    private var identity: Identity? {
        let all = (try? AppStores.shared.hosts.allIdentities()) ?? []
        return all.first(where: { $0.id == identityRef })
    }

    private var label: String {
        identity?.displayName ?? String(identityRef.uuidString.prefix(8).lowercased())
    }

    /// Puts the key's public line (or its install command) on the clipboard, with the
    /// same local-only policy as the SSH Keys screen.
    private func copy(_ text: String?) {
        guard let text else { return }
        copyToClipboard(text, source: .app)
    }

    var body: some View {
        HStack(spacing: 6) {
            Text(label)
                .font(.caption)
                .foregroundStyle(Color(theme.text.primary))
            if let identity, publicKeyShareText(identity) != nil {
                Button {
                    InputClickFeedback.play()
                    copy(publicKeyShareText(identity))
                } label: {
                    Image(systemName: "doc.on.doc")
                        .font(.caption)
                        .foregroundStyle(Color(theme.text.secondary))
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Copy public key for \(label)")
            }
            Button {
                InputClickFeedback.play()
                onRemove()
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.caption)
                    .foregroundStyle(Color(theme.text.secondary))
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Remove \(label) from host")
        }
        .padding(.leading, 10)
        .padding(.trailing, 6)
        .padding(.vertical, 4)
        .background(Color(theme.surface.panelHigh))
        .clipShape(Capsule())
        .contextMenu {
            if let identity {
                if let line = publicKeyShareText(identity) {
                    Button { copy(line) } label: {
                        Label("Copy Public Key", systemImage: "doc.on.doc")
                    }
                }
                if let command = authorizedKeysInstallCommand(identity) {
                    Button { copy(command) } label: {
                        Label("Copy Install Command", systemImage: "terminal")
                    }
                }
            }
            Button(role: .destructive) { onRemove() } label: {
                Label("Remove from Host", systemImage: "minus.circle")
            }
        }
    }
}

// MARK: - Issue banner

/// A single-line inline banner for a validation issue. Hard blocks render in
/// error red; soft blocks render in warning amber.
struct IssueBanner: View {
    let message: String
    let severity: ValidationSeverity
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: severity == .hardBlock ? "xmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(
                    severity == .hardBlock
                        ? Color(theme.state.broken)
                        : Color(theme.state.warning)
                )
            Text(message)
                .font(.caption)
                .foregroundStyle(Color(theme.text.secondary))
        }
        .padding(.vertical, 2)
    }
}

/// The host delete confirmation message, shared by the editor and the Hosts list swipe.
/// Learned suggestions are shared by every host, so deleting one leaves them (privacy
/// audit P-M2); the message says where to clear them.
let hostDeleteMessage = "This host will be removed from your library. This can't be undone.\n\n"
    + "Suggestions learned from your typing are shared by all hosts and are kept. "
    + "To remove them, go to Settings > Suggestions & Privacy."

