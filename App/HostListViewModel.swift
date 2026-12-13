// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import UIKit
import SemicolynKit

/// Drives `HostListView`: owns the loaded host list and surfaces delete
/// failures as a user-facing error string.
@MainActor
final class HostListViewModel: ObservableObject {
    @Published var hosts: [Host] = []
    /// Non-nil when `deleteHost` is refused because another host uses the
    /// target as a jump host. Cleared by the view after the alert is dismissed.
    @Published var deleteError: String?
    /// The label of the host whose delete failed, for the alert title.
    @Published var deleteErrorHostLabel = ""
    /// What the list shows: the hosts, "Add your first host", or "can't be read".
    @Published private(set) var load: HostListLoad = .hosts
    /// Connection Defaults, for each row's `user@host:port` line.
    @Published private(set) var defaults = Defaults()

    /// Reloads `hosts` from `HostStore`. A read error or a locked device (protected data
    /// unavailable) is reported as `.unreadable` instead of looking like an empty
    /// library; the previously loaded hosts stay on screen after a failed reload.
    func reload() {
        // A failed reload keeps the hosts already loaded (shown with a notice).
        var readFailed = false
        do { hosts = sortedHosts(try AppStores.shared.hosts.allHosts()) } catch { readFailed = true }
        defaults = (try? AppStores.shared.hosts.defaults()) ?? defaults
        load = hostListLoad(hostCount: hosts.count, readFailed: readFailed,
                            protectedDataAvailable: UIApplication.shared.isProtectedDataAvailable)
    }

    /// A copy of `host` for the editor to open in create mode (`duplicateHost`:
    /// "<label> copy", no password). Nothing is saved until the user taps Save.
    func duplicateDraft(_ host: Host) -> Host {
        duplicateHost(host, id: UUID(), existingLabels: hosts.map(\.label))
    }

    /// Attempts to delete `host`. On success, removes it from the in-memory
    /// list immediately (no second reload needed). On
    /// `StoreError.jumpHostInUse` sets `deleteError` to the verbatim
    /// refusal message from the spec; any other error is also surfaced.
    func delete(_ host: Host) {
        do {
            // Also drops the host's trusted host keys, saved password and resume state.
            try AppStores.shared.deleteHost(id: host.id)
            hosts.removeAll { $0.id == host.id }
            load = hostListLoad(hostCount: hosts.count, readFailed: false, protectedDataAvailable: true)
        } catch StoreError.jumpHostInUse(let referrers) {
            let labels = referrers.map(\.label).joined(separator: ", ")
            deleteErrorHostLabel = host.label
            deleteError = "Used as jumphost by: \(labels). Remove these references first."
        } catch {
            deleteErrorHostLabel = host.label
            deleteError = error.localizedDescription
        }
    }
}
