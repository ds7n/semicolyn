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
            Section("Touch gestures") {
                tip("Switch tmux windows", "Swipe left or right on the terminal.")
                tip("Paste", "Touch and hold the terminal until the menu appears, then tap Paste.")
                tip("Zoom a pane", "Touch and hold in tmux until the menu appears, then tap Zoom Pane; do it again to unzoom.")
                tip("Panes and windows",
                    "Long-press Tab or the arrow pad for Split Right, Split Down, New Window, Zoom and Close Pane.")
                tip("Move the cursor",
                    "Touch and hold the space bar, then slide. Slide slowly for single characters, faster to travel further.")
                tip("Select text", "Double-tap a word or triple-tap a line, then drag the handles.")
                tip("Hide the keyboard",
                    "Add the Hide keyboard key in Settings > Keybar > Add. Tap the terminal to bring the keyboard back.")
                tip("Bring the keyboard back", "Tap the terminal.")
                tip("Settings and the session menu",
                    "Long-press Esc. When the keybar is hidden, tap ≡ in the corner (long-press ≡ to show the keyboard).")
                tip("Second characters", "Swipe a key up or down to type its second character.")
                tip("Function keys", "Tap Fn for F1 to F12 once; tap it again to lock them on.")
                tip("Text size", "Pinch the terminal.")
            }

            Section("Hardware keyboard") {
                tip("No Esc key?",
                    "Most Magic Keyboards omit Esc. Map it in Settings → General → Keyboard → "
                    + "Hardware Keyboard → Modifier Keys → Caps Lock → Escape.")
                tip("Caps Lock as Control",
                    "In the same Modifier Keys screen, map Caps Lock → Control to reach ⌃C and "
                    + "friends without stretching.")
                tip("Held modifiers",
                    "Hold ⌃, ⌥, or ⇧ with a key; no sticky-tap dance like the on-screen keybar.")
                tip("Copy & paste",
                    "⌘C / ⌘V use the standard terminal copy-paste; the touch long-press menu still works too.")
            }

            KeyboardShortcutsSection(tmuxOnScreen: tmuxOnScreen)
        }
        .navigationTitle("Tips & Gestures")
        .toolbar {
            if showsDoneButton {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
    }

    private func tip(_ title: String, _ body: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.headline)
            Text(body).font(.caption).foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
    }
}

/// The hardware-keyboard shortcut list (`KeyboardCommandCatalog`), shared by Tips &
/// Gestures and Settings > Keyboard. The window and pane shortcuts need tmux, so they get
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
