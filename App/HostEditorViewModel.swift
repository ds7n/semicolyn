// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import SemicolynKit

/// Errors thrown by `HostEditorViewModel.save()` that the view surfaces inline.
enum EditorSaveError: Error {
    /// One or more hard-block issues prevent saving. The `issues` array contains
    /// every blocking issue and is already reflected in `HostEditorViewModel.issues`.
    case hardBlocksPresent([ValidationIssue])
    /// The host was saved, but deleting its previous password secret failed.
    case passwordCleanupFailed(String)
}

/// Drives `HostEditorView`: owns the working draft `Host`, runs validation, and
/// persists on save.
///
/// Must be created and used on the main actor because it mutates `@Published`
/// properties that drive SwiftUI updates.
@MainActor
final class HostEditorViewModel: ObservableObject {
    /// The working draft. The view binds directly to fields on this host.
    @Published var host: Host
    /// Current validation issues. Recomputed by `revalidate()` each time a
    /// field changes and on every Save attempt.
    @Published var issues: [ValidationIssue] = []

    /// The resolved `Defaults` record, loaded once at init. Used by the view to
    /// resolve the effective transport (`resolveTransport(host:defaults:)`) so
    /// menu gating (e.g. `moshSection` visibility) matches the same legacy
    /// mosh.enabled migration that connection routing uses, not just the
    /// explicit `host.transport` leaf.
    let defaults: Defaults

    /// `true` when the editor is creating a new host; `false` when editing an
    /// existing one (controls the sheet title and Delete-row visibility).
    let isNew: Bool

    /// The host as it was when the editor opened (nil when creating).
    private let original: Host?

    /// Working-copy password entered via the "Use password" toggle. Not stored
    /// on `host` until Save so the Keychain is only written on explicit commit.
    @Published var passwordText: String = ""
    /// Whether the "Use password instead" toggle is on. Toggling off clears
    /// `passwordText` and `host.passwordRef`.
    @Published var usePassword: Bool = false

    /// True after tapping Change on the "Password saved" row: the field is shown for a
    /// replacement password.
    @Published var changingPassword = false

    /// The form as it was when it opened. Cancel and swipe-down compare against this.
    private let initialSnapshot: HostEditorSnapshot

    // MARK: - Init

    /// Opens the editor for a brand-new host, optionally pre-filled from `template`
    /// (Duplicate). Nothing is saved until Save, so a template that is never saved
    /// leaves no trace.
    init(creating: Bool, template: Host? = nil) {
        self.isNew = creating
        let start = HostEditorSnapshot.forNewHost(template: template)
        self.initialSnapshot = start
        self.original = nil
        self.host = start.host
        self.defaults = (try? AppStores.shared.hosts.defaults()) ?? Defaults()
    }

    /// Opens the editor for an existing host.
    init(editing host: Host) {
        self.isNew = false
        let start = HostEditorSnapshot.forEditing(host)
        self.initialSnapshot = start
        self.original = host
        self.host = host
        self.defaults = (try? AppStores.shared.hosts.defaults()) ?? Defaults()
        // Restore toggle state from stored passwordRef.
        self.usePassword = start.usePassword
    }

    // MARK: - Dirty tracking

    /// True once the user has changed anything since the form opened (a typed password
    /// counts). An untouched form is not dirty, so Cancel and swipe-down just close it.
    var hasChanges: Bool {
        hostEditorHasChanges(
            initial: initialSnapshot,
            current: HostEditorSnapshot(host: host, usePassword: usePassword, passwordText: passwordText))
    }

    /// What the Auth section's password row shows.
    var passwordRow: PasswordRowState {
        passwordRowState(usePassword: usePassword, hasSavedPassword: host.passwordRef.value != nil,
                         changing: changingPassword, text: passwordText)
    }

    /// Puts the parts of a pasted `user@host:port` into the Address, User and Port fields.
    func applyAddressParts(_ parts: HostAddressParts) {
        host.hostName = parts.host
        if let user = parts.user { host.user = .explicit(user) }
        if let port = parts.port { host.port = .explicit(port) }
        revalidate()
    }

    // MARK: - Validation

    /// Whether the Save button should be enabled. Requires no hard-block issues
    /// AND both required text fields non-empty.
    var canSave: Bool {
        SemicolynKit.canSave(issues)
            && !host.label.isEmpty
            && !host.hostName.isEmpty
    }

    /// Recomputes `issues` against the live store state. Call on every field
    /// change; the view uses `onChange` to drive this.
    func revalidate() {
        let others = (try? AppStores.shared.hosts.allHosts())?.filter { $0.id != host.id } ?? []
        let defaults = (try? AppStores.shared.hosts.defaults()) ?? Defaults()
        let pwRefResolves = passwordRefResolves()
        // Hidden groups (`UnwiredOptions`) are not validated: a stored value the
        // user can't see must never block Save.
        issues = visibleIssues(
            validateHostForm(host, others: others, defaults: defaults,
                             passwordRefResolves: pwRefResolves),
            jumpChainShown: UnwiredOptions.jumpChain,
            portForwardingShown: UnwiredOptions.portForwarding)
    }

    // MARK: - Save

    /// Persists the host. Throws `EditorSaveError.hardBlocksPresent` if any
    /// hard-block issues remain after a final revalidation pass.
    ///
    /// On success:
    /// - If a password was entered, writes it to the secret store and assigns
    ///   `host.passwordRef`.
    /// - Calls `HostStore.saveHost(_:)` and returns the `SaveOutcome`
    ///   (a duplicate name is already warned about inline).
    ///
    /// - Returns: `SaveOutcome` from `HostStore.saveHost`.
    @discardableResult
    func save() throws -> SaveOutcome {
        host.hostName = host.hostName.trimmingCharacters(in: .whitespacesAndNewlines)
        // Persist a password if one was entered via the toggle.
        if usePassword && !passwordText.isEmpty {
            let ref: UUID = host.id  // use the host id as the stable password ref key
            try AppStores.shared.secrets.setSecret(
                Data(passwordText.utf8),
                for: .password(id: ref)
            )
            host.passwordRef = .explicit(ref)
            ConnectionViewModel.notePasswordWritten(for: host.id)
        } else if !usePassword {
            // Toggle is off: clear any existing password ref.
            host.passwordRef = .inherit
        }

        // Final validation pass with the committed password state.
        revalidate()

        let hardBlocks = issues.filter { $0.severity == .hardBlock }
        guard hardBlocks.isEmpty else {
            throw EditorSaveError.hardBlocksPresent(hardBlocks)
        }

        // Outdated-encryption warnings the user accepted were for the old endpoint.
        if let original {
            host = forgettingAcceptedAlgorithmsIfEndpointChanged(old: original, new: host)
        }
        let outcome = try AppStores.shared.hosts.saveHost(host)

        // A password the host no longer references (removed, or removed and the toggle
        // turned back on with nothing typed) is dropped from the Keychain.
        var cleanupFailure: String?
        if let old = initialSnapshot.host.passwordRef.value, host.passwordRef.value == nil {
            do { try AppStores.shared.secrets.deleteSecret(.password(id: old)) }
            catch { cleanupFailure = error.localizedDescription }
        }

        // Cleanup (spec): editing an existing host can change its endpoint
        // (hostname/port), invalidating any stored resume record. Conservatively clear
        // the resume record for this host on ANY existing-host save; a fresh create
        // (isNew) has no prior record so nothing to clear.
        if !isNew {
            AppStores.shared.resume.clear(hostID: host.id)
        }

        if let cleanupFailure { throw EditorSaveError.passwordCleanupFailed(cleanupFailure) }
        return outcome
    }

    // MARK: - Helpers

    /// Returns `true` iff the host's `passwordRef` can be resolved.
    ///
    /// Resolves to `true` when:
    /// - There is no password ref (nothing to check).
    /// - The user has entered a new password in-editor (will be written on save).
    /// - The existing Keychain secret is still present.
    private func passwordRefResolves() -> Bool {
        guard let ref = host.passwordRef.value else { return true }
        // If the user has the toggle on with new text, they're about to set it.
        if usePassword && !passwordText.isEmpty { return true }
        return (try? AppStores.shared.secrets.getSecret(.password(id: ref))) != nil
    }
}
