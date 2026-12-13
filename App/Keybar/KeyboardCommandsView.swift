// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import SemicolynKit

/// Bridges a pure `KeyboardChord` to SwiftUI's key-equivalent types so the
/// catalog can drive `.keyboardShortcut`.
extension KeyboardChord {
    var keyEquivalent: KeyEquivalent? {
        guard input.count == 1, let ch = input.first else { return nil }
        return KeyEquivalent(ch)
    }
    var eventModifiers: EventModifiers {
        var mods: EventModifiers = []
        if command { mods.insert(.command) }
        if shift { mods.insert(.shift) }
        if control { mods.insert(.control) }
        if option { mods.insert(.option) }
        return mods
    }
}

/// An invisible overlay that registers every hardware-keyboard Cmd-shortcut as a
/// SwiftUI `.keyboardShortcut`, routing each to `vm.perform`. iOS surfaces these
/// in the ⌘-hold discoverability HUD using each button's title (external-keyboard
/// spec "Cmd-shortcut map"). `⌘C` and `⌘V` are left to the terminal's standard
/// `copy:`/`paste:` (see `KeyboardCommandCatalog.appRegistered(tmuxOnScreen:)`) and `⌘F`
/// (find-in-scrollback) is deferred to its own slice, so none of them is registered.
struct KeyboardCommandsView: View {
    @ObservedObject var vm: ConnectionViewModel

    /// The window and pane shortcuts are registered only while tmux is on screen, so the
    /// ⌘-hold overlay lists only what works.
    private var registered: [KeyboardCommandSpec] {
        KeyboardCommandCatalog.appRegistered(tmuxOnScreen: vm.tmuxOnScreen)
    }

    var body: some View {
        ZStack {
            // Keyed by chord (unique in the catalog), so a tmux-state change inserts and removes
            // shortcuts instead of rewriting the ones in place.
            ForEach(registered, id: \.chord) { spec in
                if let key = spec.chord.keyEquivalent {
                    Button(spec.title) { vm.perform(spec.command) }
                        .keyboardShortcut(key, modifiers: spec.chord.eventModifiers)
                }
            }
        }
        .opacity(0)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
