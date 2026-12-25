// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import UIKit
import SemicolynKit

/// Settings → Keybar → a modifier key: which of Ctrl, Alt and Shift it sets and how it
/// acts (One-shot, Toggle or Hold). `editing` nil creates a key in the store's
/// `addRegion`; otherwise the key is replaced in place, keeping its position.
struct ModifierKeyEditorView: View {
    @ObservedObject var store: KeybarSettingsStore
    let editing: ModifierKeySpec?
    @Environment(\.dismiss) private var dismiss

    @State private var modifiers: KeyModifiers
    @State private var behavior: ModifierBehavior
    @State private var duplicate = false

    init(store: KeybarSettingsStore, editing: ModifierKeySpec?) {
        _store = ObservedObject(wrappedValue: store)
        self.editing = editing
        _modifiers = State(initialValue: editing?.modifiers ?? KeyModifiers(control: true))
        _behavior = State(initialValue: editing?.behavior ?? .toggle)
    }

    var body: some View {
        Form {
            Section {
                Toggle("Ctrl ⌃", isOn: $modifiers.control)
                Toggle("Alt ⌥", isOn: $modifiers.option)
                Toggle("Shift ⇧", isOn: $modifiers.shift)
            } header: {
                Text("Modifiers")
            } footer: {
                if duplicate { Text("That modifier key is already on the bar.").foregroundStyle(.red) }
            }
            ModifierBehaviorPicker(behavior: $behavior)
            if let editing {
                Section {
                    Button("Remove from Keybar", role: .destructive) {
                        store.settings.layout = store.settings.layout.filtering { $0 != .modifierKey(editing) }
                        dismiss()
                    }
                }
            }
        }
        .navigationTitle(editing == nil ? "New Modifier Key" : "Modifier Key")
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") { save() }.disabled(modifiers.isEmpty)
            }
        }
    }

    private func save() {
        let slot = KeybarSlot.modifierKey(ModifierKeySpec(modifiers: modifiers, behavior: behavior))
        let layout = store.settings.layout
        if let editing {
            guard let replaced = layout.replacing(.modifierKey(editing), with: slot) else { duplicate = true; return }
            store.settings.layout = replaced
        } else {
            guard layout.region(of: slot) == nil else { duplicate = true; return }
            store.addToBar(slot)
        }
        DebugLog.shared.log(.keybar, "keybar:modifierKeySaved mods=\(modifiers.names) behavior=\(behavior.rawValue)")
        dismiss()
    }
}

/// Settings → Keybar → the ⌃ key: how its tap acts. Its flicks stay one-shot.
struct CtrlKeyEditorView: View {
    @ObservedObject var store: KeybarSettingsStore
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Form {
            ModifierBehaviorPicker(behavior: $store.settings.ctrlBehavior)
            Section {
                Text("Swipe up arms Alt and swipe down arms Shift, for the next key only.")
                    .foregroundStyle(.secondary)
            }
        }
        .navigationTitle("Ctrl Key")
        .toolbar {
            ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
        }
    }
}

/// The One-shot / Toggle / Hold choice with a line on what the chosen one does.
struct ModifierBehaviorPicker: View {
    @Binding var behavior: ModifierBehavior

    var body: some View {
        Section {
            Picker("Stays on for", selection: $behavior) {
                ForEach(ModifierBehavior.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .pickerStyle(.menu)
        } header: {
            Text("Stays on for")
        } footer: {
            Text(behavior.explanation)
        }
    }
}

extension View {
    /// A "hide keyboard" button in the navigation bar while the keyboard is up, and a drag
    /// on the form lowers the keyboard, so a form with text fields never leaves its lower
    /// half stuck behind the keyboard. (A `.keyboard` toolbar item never shows in these
    /// sheets, so the button lives in the navigation bar.)
    func keyboardDismissControls() -> some View { modifier(KeyboardDismissControls()) }
}

private struct KeyboardDismissControls: ViewModifier {
    @State private var keyboardShown = false

    func body(content: Content) -> some View {
        content
            .scrollDismissesKeyboard(.interactively)
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
                keyboardShown = true
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
                keyboardShown = false
            }
            .toolbar {
                if keyboardShown {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder),
                                                            to: nil, from: nil, for: nil)
                        } label: {
                            Image(systemName: "keyboard.chevron.compact.down")
                        }
                        .accessibilityLabel("Hide keyboard")
                    }
                }
            }
    }
}
