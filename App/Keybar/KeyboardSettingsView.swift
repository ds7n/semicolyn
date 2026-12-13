// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import SemicolynKit

/// Settings → Keyboard & Shortcuts: key size, word suggestions, the hardware-keyboard setting (moved
/// here from Keybar) and the hardware-keyboard shortcut list.
struct KeyboardSettingsView: View {
    @ObservedObject var store: KeybarSettingsStore
    /// tmux is on screen (nil with no session); decides which shortcuts are listed.
    var tmuxOnScreen: Bool? = nil
    @State private var confirmingClear = false
    @State private var cleared = false
    @State private var clearFailed = false
    @AppStorage(TrackpadSpeed.defaultsKey) private var trackpadSpeed = TrackpadSpeed.default

    var body: some View {
        List {
            Section {
                Toggle("Larger keys",
                       isOn: Binding(get: { store.settings.largerKeys },
                                     set: { store.settings.largerKeys = $0 }))
            } footer: {
                Text("Makes the keybar about 44 points tall, with larger key and suggestion text. It uses about one row of the terminal.")
            }
            Section {
                Toggle("Show suggestions",
                       isOn: Binding(get: { store.settings.showSuggestions },
                                     set: { store.settings.showSuggestions = $0 }))
                Button(role: .destructive) {
                    InputClickFeedback.play()
                    confirmingClear = true
                } label: {
                    Label("Clear Learned Suggestions…", systemImage: "trash")
                }
                .confirmationDialog("Clear learned suggestions?", isPresented: $confirmingClear,
                                    titleVisibility: .visible) {
                    Button("Clear", role: .destructive) {
                        InputClickFeedback.play()
                        Task {
                            do {
                                try await AppStores.shared.purgePredictorLearned()
                                cleared = true
                            } catch {
                                clearFailed = true
                            }
                        }
                    }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text("This can't be undone. Built-in suggestions are kept.")
                }
            } header: {
                Text("Suggestions")
            } footer: {
                Text("Off hides the suggestion row and stops learning from what you type. Words already learned are kept until you clear them.")
            }
            Section {
                VStack(alignment: .leading) {
                    Text("Trackpad speed")
                    HStack {
                        Image(systemName: "tortoise")
                            .accessibilityHidden(true)
                        Slider(value: $trackpadSpeed,
                               in: TrackpadSpeed.minimum...TrackpadSpeed.maximum,
                               step: 0.1)
                            .accessibilityLabel("Trackpad speed")
                            .accessibilityValue(String(format: "%.1fx", trackpadSpeed))
                        Image(systemName: "hare")
                            .accessibilityHidden(true)
                    }
                }
            } footer: {
                Text("Touch and hold the space bar, then slide to move the cursor. Slide slowly for single characters, faster to travel further.")
            }
            Section {
                Toggle("Hide keybar when a hardware keyboard is connected",
                       isOn: Binding(get: { store.settings.hideKeybarWithHardwareKeyboard },
                                     set: { store.settings.hideKeybarWithHardwareKeyboard = $0 }))
            } footer: {
                Text(store.settings.showSuggestions
                     ? "Hides the extra key row while a hardware keyboard is attached. Word suggestions stay visible."
                     : "Hides the extra key row while a hardware keyboard is attached.")
            }
            KeyboardShortcutsSection(tmuxOnScreen: tmuxOnScreen)
        }
        .navigationTitle(SettingsSection.keyboard.title)
        .alert("Learned suggestions cleared", isPresented: $cleared) {
            Button("OK", role: .cancel) { InputClickFeedback.play() }
        }
        .alert("Couldn't clear learned suggestions", isPresented: $clearFailed) {
            Button("OK", role: .cancel) { InputClickFeedback.play() }
        } message: {
            Text("Try again. If it keeps failing, restart the app.")
        }
    }
}
