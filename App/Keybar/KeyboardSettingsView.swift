// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import SemicolynKit

/// Settings → Keyboard: the hardware-keyboard setting (moved here from Keybar) and
/// the hardware-keyboard shortcut list.
struct KeyboardSettingsView: View {
    @ObservedObject var store: KeybarSettingsStore
    @AppStorage(TrackpadSpeed.defaultsKey) private var trackpadSpeed = TrackpadSpeed.default

    var body: some View {
        List {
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
                Text("Hides the extra key row while a hardware keyboard is attached. Word suggestions stay visible.")
            }
            KeyboardShortcutsSection()
        }
        .navigationTitle("Keyboard")
    }
}
