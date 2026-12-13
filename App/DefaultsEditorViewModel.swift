// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import SemicolynKit

/// View-model for the Connection Defaults editor. Owns the `Defaults` record and
/// writes every change straight back to the store (live apply, like every other
/// Settings screen: there is no Save or Cancel).
@MainActor final class DefaultsEditorViewModel: ObservableObject {
    @Published var defaults: Defaults {
        didSet {
            guard defaults != oldValue else { return }
            persist()
        }
    }

    /// The last record written to the store: an invalid port or UDP range is shown as an
    /// error and never saved, so every other edit still saves around it.
    private var lastSaved: Defaults

    /// The problem with the typed port, if any.
    var portMessage: String? { portProblem(defaults.port.value) }

    /// The problem with the typed Mosh UDP range, if any.
    var udpRangeProblem: UDPPortRangeProblem? {
        udpPortRangeProblem(defaults.mosh.value?.udpPortRange)
    }

    /// The last store failure, shown as an alert; nil when the last write succeeded.
    @Published var saveError: String?

    /// The saved SSH keys, for the "Default SSH key" picker.
    let identities: [Identity]

    init() {
        let stored = (try? AppStores.shared.hosts.defaults()) ?? Defaults()
        defaults = stored
        lastSaved = stored
        identities = (try? AppStores.shared.hosts.allIdentities()) ?? []
    }

    /// The values unset fields fall back to on this screen (the built-ins).
    var fallbacks: InheritedFallbacks { .builtIn }

    private func persist() {
        var toSave = defaults
        if portMessage != nil { toSave.port = lastSaved.port }
        // Only the half-typed range is held back; the other Mosh fields still save.
        if udpRangeProblem != nil, case .explicit(var cfg?) = defaults.mosh {
            cfg.udpPortRange = lastSaved.mosh.value?.udpPortRange
            toSave.mosh = .explicit(cfg)
        }
        do {
            try AppStores.shared.hosts.saveDefaults(toSave)
            lastSaved = toSave
            saveError = nil
        } catch {
            DebugLog.shared.log(.lifecycle, "defaults:save FAILED \(error.localizedDescription)")
            saveError = error.localizedDescription
        }
    }
}
