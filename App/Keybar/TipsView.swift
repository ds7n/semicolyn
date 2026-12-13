// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import SemicolynKit

/// Tips & Gestures: the touch gestures (as the gesture engine and keybar implement
/// them), the hardware-keyboard conventions Semicolyn relies on iOS for (Esc remap,
/// Caps-as-Control) and the Cmd-shortcut map (external-keyboard spec "Esc handling"
/// / "Caps-as-Ctrl" / "Cmd-shortcut map"). Reached via `⌘?` (a sheet, with Done)
/// or Settings > Tips & Gestures (pushed, no Done).
struct TipsView: View {
    /// Show the Done button: true when presented as its own sheet.
    var showsDoneButton = true
    /// tmux is on screen (nil: no session, e.g. opened from Settings before connecting);
    /// decides whether the tmux-only shortcuts are listed.
    var tmuxOnScreen: Bool? = nil
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        List {
            Section("Touch gestures") { tips(TipsCatalog.touchGestures) }
            Section("Keybar and suggestions") { tips(TipsCatalog.keybarAndSuggestions) }
            Section("Hardware keyboard") { tips(TipsCatalog.hardwareKeyboard) }
            Section("VoiceOver") { tips(TipsCatalog.voiceOver) }

            KeyboardShortcutsSection(tmuxOnScreen: tmuxOnScreen)
        }
        .navigationTitle("Tips & Gestures")
        .toolbar {
            if showsDoneButton {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
    }

    @ViewBuilder private func tips(_ list: [Tip]) -> some View {
        ForEach(list, id: \.title) { tip in
            VStack(alignment: .leading, spacing: 3) {
                Text(tip.title).font(.headline)
                Text(tip.body).font(.caption).foregroundStyle(.secondary)
            }
            .padding(.vertical, 2)
            .accessibilityElement(children: .combine)
        }
    }
}

/// The hardware-keyboard shortcut list (`KeyboardCommandCatalog`), shared by Tips &
/// Gestures and Settings > Keyboard & Shortcuts. The window and pane shortcuts need tmux, so they get
/// their own section, shown only while tmux is on screen (or with no session, as a preview).
struct KeyboardShortcutsSection: View {
    /// tmux is on screen; nil when there is no session.
    var tmuxOnScreen: Bool? = nil

    private var listed: [KeyboardCommandSpec] { KeyboardCommandCatalog.listed(tmuxOnScreen: tmuxOnScreen) }

    var body: some View {
        let general = listed.filter { !$0.command.requiresTmux }
        let inTmux = listed.filter { $0.command.requiresTmux }
        Section("Keyboard shortcuts") { rows(general) }
        if !inTmux.isEmpty {
            Section {
                rows(inTmux)
            } header: {
                Text("Keyboard shortcuts in tmux")
            } footer: {
                if tmuxOnScreen == nil { Text("These work while a tmux session is on screen.") }
            }
        }
    }

    @ViewBuilder private func rows(_ specs: [KeyboardCommandSpec]) -> some View {
        ForEach(Array(specs.enumerated()), id: \.offset) { _, spec in
            HStack {
                Text(spec.chord.glyphs)
                    .font(.system(.body, design: .monospaced))
                    .frame(minWidth: 56, alignment: .leading)
                Text(spec.title).foregroundStyle(.secondary)
                Spacer()
            }
        }
    }
}
