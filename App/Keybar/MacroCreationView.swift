// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import SemicolynKit

/// A compact human label for one macro event, used in chip previews
/// (modifier glyphs + the key).
func macroEventLabel(_ event: MacroEvent) -> String {
    let base: String
    switch event.key {
    case .char(let c):     base = c == " " ? "␣" : String(c)
    case .enter:           base = "⏎"
    case .tab:             base = "⇥"
    case .escape:          base = "esc"
    case .backspace:       base = "⌫"
    case .arrow(let d):    base = ["up": "↑", "down": "↓", "left": "←", "right": "→"][d.rawValue] ?? "?"
    case .function(let n): base = "F\(n)"
    }
    var mods = ""
    if event.modifiers.control { mods += "⌃" }
    if event.modifiers.option { mods += "⌥" }
    if event.modifiers.shift { mods += "⇧" }
    return mods + base
}

/// Macro authoring: name + a "Type it" (template) or "Build it" (step by step)
/// body. "Type it" parses `{Ctrl+R}docker{Enter}` syntax live (`${...}` is plain
/// text); "Build it" builds a chip sequence from a text field + special-key
/// buttons (live-keybar capture during a session is a follow-up). On Save the
/// macro is persisted to the library and handed to `onSaved`. With `editing` set it
/// opens prefilled (in "Build it", whose steps are the macro's body) and saves under the
/// SAME id, so every key that uses the macro follows the edit.
/// (keybar-customization spec "Macro creation".)
struct MacroCreationView: View {
    @ObservedObject var store: KeybarSettingsStore
    @Environment(\.dismiss) private var dismiss
    /// The macro being edited, nil when creating a new one.
    let editing: Macro?
    /// Receives the saved (already-persisted) macro, e.g. to pre-assign it to a
    /// slot binding the caller is editing.
    let onSaved: (Macro) -> Void
    /// Shows the "Key type" menus, which also offer a modifier key (Next key only, Until tapped
    /// again or While held). Off only where a macro is picked for a gesture key's binding.
    let offersModifierKey: Bool

    init(store: KeybarSettingsStore, editing: Macro? = nil, offersModifierKey: Bool = true,
         onSaved: @escaping (Macro) -> Void = { _ in }) {
        self.store = store
        self.editing = editing
        self.offersModifierKey = offersModifierKey
        self.onSaved = onSaved
        if let editing {
            _name = State(initialValue: editing.name)
            _mode = State(initialValue: .record)
            _recorder = State(initialValue: MacroRecorder(events: editing.body))
        }
    }

    enum Mode: String, CaseIterable, Identifiable {
        case template = "Type it", record = "Build it"
        var id: String { rawValue }
    }

    /// What the new key does: send this macro's keys, or act as a modifier.
    enum KeyType: Hashable { case sendKeys, modifier(ModifierBehavior) }

    @State private var keyType: KeyType = .sendKeys
    /// The modifiers a modifier-type key sets.
    @State private var keyModifiers = KeyModifiers(control: true)
    @State private var duplicateModifierKey = false
    @State private var name = ""
    @State private var mode: Mode = .template
    @State private var templateText = ""
    @State private var recorder = MacroRecorder()
    @State private var pendingText = ""
    /// Modifiers armed for the next key added in "Build it" (one-shot, like the keybar's).
    @State private var pendingModifiers = KeyModifiers()

    /// The parsed body for the current mode, or nil if the template is malformed.
    private var parsedBody: [MacroEvent]? {
        switch mode {
        case .template: return try? MacroTemplate.parse(templateText)
        case .record:
            // Text typed but not yet added counts, as if Add were tapped; an armed
            // modifier with no key to take it makes this nil, so Save stays off.
            return macroBuildBody(recorded: recorder.events, pendingText: pendingText,
                                  pendingModifiers: pendingModifiers)
        }
    }

    /// "Build it": the step Add would add now, e.g. "⌃a", or nil with nothing typed.
    private var pendingStepLabel: String? {
        guard !pendingText.isEmpty else { return nil }
        return macroEvents(forText: pendingText, modifiers: pendingModifiers).events
            .map(macroEventLabel).joined()
    }

    /// "Build it": the armed modifiers no key will take yet, e.g. "Ctrl"; nil when none.
    private var unusedModifierNames: String? {
        let left = macroEvents(forText: pendingText, modifiers: pendingModifiers).remaining
        return left.isEmpty ? nil : left.names
    }

    private var templateErrorText: String? {
        guard mode == .template, !templateText.isEmpty else { return nil }
        do { _ = try MacroTemplate.parse(templateText); return nil }
        catch { return describe(error) }
    }

    private var canSave: Bool {
        if case .modifier = keyType { return !keyModifiers.isEmpty }
        return !name.trimmingCharacters(in: .whitespaces).isEmpty && !(parsedBody ?? []).isEmpty
    }

    var body: some View {
        Form {
            if offersModifierKey { keyTypeSection }
            if case .modifier = keyType { staysOnSection; modifierKeySection } else { macroSections }
        }
        .keyboardDismissControls()
        .navigationTitle(editing == nil ? "New Macro" : "Edit Macro")
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") { save() }.disabled(!canSave)
            }
        }
    }

    // MARK: - Key type

    /// "When tapped": type keys (a macro) or turn on a modifier. Two plain questions, so
    /// "Type these keys" never reads as a fourth timing option next to the modifier ones.
    private var keyTypeSection: some View {
        let isModifier = Binding<Bool>(
            get: { if case .modifier = keyType { return true } else { return false } },
            set: { keyType = $0 ? .modifier(.oneShot) : .sendKeys }
        )
        return Section {
            Picker("When tapped", selection: isModifier) {
                Text("Type these keys").tag(false)
                Text("Turn on Ctrl/Alt/Shift").tag(true)
            }
            .pickerStyle(.menu)
        } header: {
            Text("Key type")
        } footer: {
            if case .modifier = keyType {
                Text("Changes the keys you type next; it sends nothing itself.")
            } else {
                Text("Tap the key to type the keys below. A tmux prefix like Ctrl+A belongs here: tap it, then type the next key.")
            }
        }
    }

    /// "Stays on for", shown only for a modifier key.
    private var staysOnSection: some View {
        let behavior = Binding<ModifierBehavior>(
            get: { if case .modifier(let b) = keyType { return b } else { return .oneShot } },
            set: { keyType = .modifier($0) }
        )
        return ModifierBehaviorPicker(behavior: behavior)
    }

    private var modifierKeySection: some View {
        Section {
            Toggle("Ctrl ⌃", isOn: $keyModifiers.control)
            Toggle("Alt ⌥", isOn: $keyModifiers.option)
            Toggle("Shift ⇧", isOn: $keyModifiers.shift)
        } header: {
            Text("Modifiers")
        } footer: {
            if duplicateModifierKey {
                Text("That modifier key is already on the bar.").foregroundStyle(.red)
            }
        }
    }

    // MARK: - Macro

    @ViewBuilder private var macroSections: some View {
        Section("Name") {
            TextField("e.g. Deploy", text: $name)
        }
        Section {
            Picker("Mode", selection: $mode) {
                ForEach(Mode.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
        } header: {
            Text("Mode")
        } footer: {
            Text("Type it: write text with {Keys} in braces. Build it: add text and keys step by step.")
        }
        if mode == .template { templateSection } else { recordSection }
        previewSection
    }

    // MARK: - Template

    @ViewBuilder private var templateSection: some View {
        Section {
            TextField("{Ctrl+R}docker{Enter}", text: $templateText)
                .autocorrectionDisabled()
                .font(.system(.body, design: .monospaced))
        } header: {
            Text("Template")
        } footer: {
            if let err = templateErrorText {
                Text(err).foregroundStyle(.red)
            } else {
                Text("Text is typed as is. Add keys in braces: {Enter}, {Tab}, {Esc}, {F1} to {F12}, or combos like {Ctrl+R}.")
            }
        }
    }

    // MARK: - Record

    @ViewBuilder private var recordSection: some View {
        Section {
            modifierToggles
            HStack {
                TextField("type literal text", text: $pendingText)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                Button("Add") { appendPending() }
                    .disabled(pendingText.isEmpty)
            }
            specialKeyButtons
            functionKeyMenu
        } header: {
            Text("Add to sequence")
        } footer: {
            if let unused = unusedModifierNames {
                Text("\(unused) is armed: type a letter or tap a key to use it, or turn it off.")
            } else if let step = pendingStepLabel {
                Text("Next step: \(step). Tap Add, or Save includes it.")
            }
        }
        Section("Sequence") {
            if recorder.isEmpty {
                Text("Nothing recorded yet.").foregroundStyle(.secondary)
            } else {
                ForEach(Array(recorder.events.enumerated()), id: \.offset) { idx, event in
                    Text(macroEventLabel(event)).font(.system(.body, design: .monospaced))
                        .accessibilityLabel(macroStepAccessibilityLabel(index: idx, event: event))
                }
                .onDelete { $0.forEach { recorder.removeEvent(at: $0) } }
                .onMove { recorder.moveEvent(from: $0.first ?? 0, to: $1) }
            }
        }
    }

    private var specialKeyButtons: some View {
        let keys: [(String, KeyInput)] = [
            ("⏎", .enter), ("⇥", .tab), ("esc", .escape), ("⌫", .backspace),
            ("␣", .char(" ")), ("↑", .arrow(.up)), ("↓", .arrow(.down)),
            ("←", .arrow(.left)), ("→", .arrow(.right)),
        ]
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack {
                ForEach(Array(keys.enumerated()), id: \.offset) { _, pair in
                    Button(pair.0) { recordKey(pair.1) }
                        .buttonStyle(.bordered)
                        .accessibilityLabel(macroEventSpokenName(MacroEvent(key: pair.1)))
                }
            }
        }
    }

    /// Ctrl / Alt / Shift for the next key added (cleared once a key is added).
    private var modifierToggles: some View {
        // With text typed, a modifier its first character cannot take is disabled (unless
        // already armed, so it can still be turned off).
        let supported = pendingText.first.map { modifiersSupported(for: .char($0)) }
            ?? KeyModifiers(control: true, option: true, shift: true)
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Next key with").foregroundStyle(.secondary)
                Toggle("Ctrl", isOn: $pendingModifiers.control)
                    .disabled(!supported.control && !pendingModifiers.control)
                Toggle("Alt", isOn: $pendingModifiers.option)
                    .disabled(!supported.option && !pendingModifiers.option)
                Toggle("Shift", isOn: $pendingModifiers.shift)
                    .disabled(!supported.shift && !pendingModifiers.shift)
            }
            .toggleStyle(.button)
            .buttonStyle(.bordered)
            Text("Turn on a modifier, then type a letter or tap a key: Ctrl then “a” makes Ctrl+A. Arrows, Enter, Esc, Backspace and F-keys are sent without modifiers, so they stay armed for the next key.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    private var functionKeyMenu: some View {
        Menu("F1 to F12") {
            ForEach(1...12, id: \.self) { n in
                Button("F\(n)") { recordKey(.function(n)) }
            }
        }
    }

    // MARK: - Preview

    @ViewBuilder private var previewSection: some View {
        if let body = parsedBody, !body.isEmpty {
            Section("Preview") {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 4) {
                        ForEach(Array(body.enumerated()), id: \.offset) { _, event in
                            Text(macroEventLabel(event))
                                .font(.system(.caption, design: .monospaced))
                                .padding(.horizontal, 5).padding(.vertical, 2)
                                .background(Color.secondary.opacity(0.15))
                                .clipShape(RoundedRectangle(cornerRadius: 4))
                        }
                    }
                }
            }
        }
    }

    // MARK: - Actions

    private func appendPending() {
        let typed = macroEvents(forText: pendingText, modifiers: pendingModifiers)
        for event in typed.events { recorder.record(event) }
        pendingText = ""
        pendingModifiers = typed.remaining
    }

    /// Adds a special key with the armed modifiers it supports (Kit `applyModifiers`).
    private func recordKey(_ key: KeyInput) {
        // Only the modifiers this key really sends are recorded; the rest stay armed.
        let split = applyModifiers(pendingModifiers, to: key)
        recorder.record(MacroEvent(key: key, modifiers: split.applied))
        pendingModifiers = split.kept
    }

    private func save() {
        if case .modifier(let behavior) = keyType {
            let slot = KeybarSlot.modifierKey(ModifierKeySpec(modifiers: keyModifiers, behavior: behavior))
            let layout = store.settings.layout
            guard layout.region(of: slot) == nil else { duplicateModifierKey = true; return }
            if let editing, store.settings.isPinned(editing.id),
               let replaced = layout.replacing(.pinnedMacro(editing.id), with: slot) {
                // The macro key becomes the modifier key in the same place.
                store.settings.layout = replaced
            } else {
                store.addToBar(slot)
            }
            // A converted macro nothing else uses would only linger in the library.
            if let editing, store.settings.keyCount(using: editing.id) == 0 { store.deleteMacro(editing.id) }
            DebugLog.shared.log(.keybar, "keybar:modifierKeySaved mods=\(keyModifiers.names) behavior=\(behavior.rawValue)")
            dismiss()
            return
        }
        guard let body = parsedBody, !body.isEmpty else { return }
        let macro = Macro(id: editing?.id ?? store.mintMacroID(),
                          name: name.trimmingCharacters(in: .whitespaces), body: body)
        store.saveMacro(macro)
        onSaved(macro)
        dismiss()
    }

    private func describe(_ error: Error) -> String {
        switch error as? MacroTemplateError {
        case .unterminatedPlaceholder: return "Unclosed “{”: every key in braces needs a “}”."
        case .emptyPlaceholder:        return "Empty “{}”."
        case .unexpectedCloseBrace:    return "Stray “}”: use “}}” for a literal brace."
        case .danglingModifier:        return "A modifier needs a key, e.g. {Ctrl+R}."
        case .unknownModifier(let m):  return "Unknown modifier “\(m)”."
        case .unknownKey(let k):       return "Unknown key “\(k)”."
        case nil:                      return "Invalid template."
        }
    }
}
