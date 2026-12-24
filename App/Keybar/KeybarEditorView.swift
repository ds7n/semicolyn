// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import SemicolynKit

/// The modal flows reachable from the Keybar editor's "+ Add" / row edit.
private enum KeybarEditorSheet: Identifiable {
    case launcher, createMacro, createSlot, createModifierKey, editCtrl
    case editSlot(CustomSlot)
    case editFixed(FixedKeyID)
    case editMacro(Macro)
    case editModifierKey(ModifierKeySpec)
    var id: String {
        switch self {
        case .launcher:          return "launcher"
        case .createMacro:       return "createMacro"
        case .createSlot:        return "createSlot"
        case .createModifierKey: return "createModifierKey"
        case .editCtrl:          return "editCtrl"
        case .editSlot(let s):   return "edit-\(s.id.raw)"
        case .editFixed(let k):  return "editfixed-\(k)"
        case .editMacro(let m):  return "editmacro-\(m.id.raw)"
        case .editModifierKey(let k): return "editmod-\(k.modifiers.names)-\(k.behavior.rawValue)"
        }
    }
}

/// Settings → Keybar: every slot in order across the Left, Middle (swipe to
/// scroll) and Right regions, as ONE list (Kit `editorRows`) so a key can be dragged
/// past a region title into another region; a drag the rules refuse snaps back. Each
/// region ends in its own Add row. Delete via swipe (Esc, Pad and the Modifier
/// excluded); the Move menu (or a long press on the row) moves between regions too.
/// "Reset Keybar…" (confirmed) restores the layout, swipes and the
/// hardware-keyboard toggle (edited in Settings > Keyboard & Shortcuts); macros and gesture keys
/// are kept.
struct KeybarEditorView: View {
    @ObservedObject var store: KeybarSettingsStore
    @State private var confirmingReset = false
    @State private var editorSheet: KeybarEditorSheet?
    /// Bumped when a drag is refused: the List moved the row on screen already, and the
    /// unchanged layout alone would not move it back.
    @State private var listVersion = 0

    private var layout: KeybarLayout { store.settings.layout }

    var body: some View {
        List {
            Section {
                ForEach(layout.editorRows, id: \.self) { editorRow($0) }
                    .onMove { moveRows($0, $1) }
                    .onDelete(perform: delete)
            } footer: {
                Text("Drag a key past a title to move it to that region. A macro key runs one macro. A gesture key runs a different macro for tap, swipe up, swipe down and long-press. A modifier key turns Ctrl, Alt or Shift on.")
            }

            Section {
                Button("Reset Keybar…", role: .destructive) { confirmingReset = true }
                .confirmationDialog("Reset keybar?", isPresented: $confirmingReset, titleVisibility: .visible) {
                    Button("Reset", role: .destructive) { store.resetKeepingLibrary() }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text("Your layout and swipe changes return to the defaults. Your macros and gesture keys are kept, and you can add them back from Add.")
                }
            }
        }
        .id(listVersion)
        .environment(\.editMode, .constant(.active))   // always show reorder handles
        .navigationTitle("Keybar")
        .sheet(item: $editorSheet, onDismiss: { store.addRegion = .middle }) { which in
            NavigationStack {
                switch which {
                case .launcher:        MacroLibraryView(store: store, showsDoneButton: true)
                case .createMacro:
                    // From the Add menu a new macro lands on the bar as a macro key.
                    MacroCreationView(store: store) { store.addToBar(.pinnedMacro($0.id)) }
                case .createSlot:      CustomSlotEditorView(store: store, slot: nil)
                case .createModifierKey: ModifierKeyEditorView(store: store, editing: nil)
                case .editCtrl:        CtrlKeyEditorView(store: store)
                case .editMacro(let m): MacroCreationView(store: store, editing: m)
                case .editModifierKey(let k): ModifierKeyEditorView(store: store, editing: k)
                case .editSlot(let s):  CustomSlotEditorView(store: store, slot: s)
                case .editFixed(let k): FixedKeySecondaryEditorView(store: store, id: k)
                }
            }
        }
    }

    // MARK: - Row

    @ViewBuilder private func editorRow(_ item: KeybarEditorRow) -> some View {
        switch item {
        case .title(let region):
            Text(regionTitle(region))
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary)
                .textCase(.uppercase)
                .moveDisabled(true)
                .deleteDisabled(true)
        case .key(let slot, let region):
            row(slot, in: region)
                .deleteDisabled(!KeybarLayout.isRemovable(slot))
        case .add(let region):
            addMenu(region)
                .moveDisabled(true)
                .deleteDisabled(true)
        }
    }

    private func regionTitle(_ region: KeybarRegion) -> String {
        switch region {
        case .left:   return "Left (always visible)"
        case .middle: return "Middle (swipe to scroll)"
        case .right:  return "Right (always visible)"
        }
    }

    /// The short region name used in the per-row "Move to" menu.
    private func regionName(_ region: KeybarRegion) -> String {
        switch region {
        case .left:   return "Left"
        case .middle: return "Middle"
        case .right:  return "Right"
        }
    }

    @ViewBuilder private func row(_ slot: KeybarSlot, in region: KeybarRegion) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(slotLabel(slot))
                if let detail = keybarEditorDetail(for: slot, settings: store.settings) {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer()
            if case .custom(let id) = slot, let customSlot = store.settings.library.customSlot(id) {
                Button { editorSheet = .editSlot(customSlot) } label: {
                    Image(systemName: "pencil").font(.footnote)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Edit gesture key")
            }
            if let edit = editSheet(for: slot) {
                Button { editorSheet = edit } label: {
                    Image(systemName: "pencil").font(.footnote)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Edit \(slotLabel(slot))")
            }
            if let fixedID = fixedKeyID(for: slot) {
                Button { editorSheet = .editFixed(fixedID) } label: {
                    Image(systemName: "pencil").font(.footnote)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Edit swipe up and down actions")
            }
            // Borderless, like the pencil buttons: in an always-editing List a plain Menu's
            // tap goes to the row (which does nothing in edit mode), so the menu never
            // opened. Labeled, so it reads as the way between regions.
            Menu {
                moveButtons(slot, from: region)
            } label: {
                Label("Move", systemImage: "arrow.left.arrow.right")
                    .font(.footnote)
                    .padding(.vertical, 6)
                    .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .accessibilityLabel("Move \(slotLabel(slot))")
        }
        // Edit and the same Move choices on a long press anywhere on the row.
        .contextMenu {
            if let edit = editSheet(for: slot) {
                Button("Edit") { editorSheet = edit }
            }
            moveButtons(slot, from: region)
        }
    }

    /// The editor a macro key, the ⌃ key or a modifier key opens (gesture keys and
    /// symbols keep their own pencils).
    private func editSheet(for slot: KeybarSlot) -> KeybarEditorSheet? {
        switch slot {
        case .pinnedMacro(let id): return store.settings.library.macro(id).map { .editMacro($0) }
        case .modifier:            return .editCtrl
        case .modifierKey(let k):  return .editModifierKey(k)
        default:                   return nil
        }
    }

    /// One "Move to <region>" button per region `slot` may move to from `region`.
    @ViewBuilder private func moveButtons(_ slot: KeybarSlot, from region: KeybarRegion) -> some View {
        ForEach(KeybarLayout.allowedRegions(for: slot).filter { $0 != region }, id: \.self) { target in
            Button("Move to \(regionName(target))") {
                apply(layout.moving(slot, to: target))
            }
        }
    }

    // MARK: - Add

    /// The Add row at the end of `region`: everything added from it lands in `region`.
    @ViewBuilder private func addMenu(_ region: KeybarRegion) -> some View {
        Menu {
            ForEach(store.settings.addableBuiltIns, id: \.self) { slot in
                Button(slotLabel(slot)) { apply(layout.appending(slot, to: region)) }
            }
            // Gesture keys that left the bar (removed, or by Reset) stay in storage; list them
            // so they can be put back instead of rebuilt.
            let offBar = store.settings.offBarCustomSlots
            if !offBar.isEmpty {
                Divider()
                ForEach(offBar) { key in
                    Button(slotLabel(.custom(key.id))) { apply(layout.appending(.custom(key.id), to: region)) }
                }
            }
            Divider()
            Button("Pin Existing Macro…") { open(.launcher, adding: region) }
            Button("Create Macro…") { open(.createMacro, adding: region) }
            Button("Create Gesture Key…") { open(.createSlot, adding: region) }
            Button("Create Modifier Key…") { open(.createModifierKey, adding: region) }
        } label: {
            Label("Add to \(regionName(region))", systemImage: "plus")
                .padding(.vertical, 4)
                .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
    }

    /// Opens a create flow whose new key lands in `region`.
    private func open(_ sheet: KeybarEditorSheet, adding region: KeybarRegion) {
        store.addRegion = region
        editorSheet = sheet
    }

    // MARK: - Actions

    /// Handles a swipe-to-delete. Only key rows delete; slots that cannot be removed
    /// (Esc, Pad, Modifier) are skipped.
    private func delete(_ offsets: IndexSet) {
        let rows = layout.editorRows
        for index in offsets where rows.indices.contains(index) {
            guard case .key(let slot, _) = rows[index], KeybarLayout.isRemovable(slot) else { continue }
            apply(layout.removing(slot))
        }
    }

    /// A drag in the list: applied, or refused and redrawn so the row snaps back.
    private func moveRows(_ source: IndexSet, _ destination: Int) {
        guard let moved = layout.movingEditorRows(fromOffsets: source, toOffset: destination) else {
            DebugLog.shared.log(.keybar, "keybar:dragRefused from=\(source.map { $0 }) to=\(destination)")
            listVersion += 1
            return
        }
        apply(moved)
    }

    /// Commits a mutation that may have been refused (nil) by a sticky rule.
    private func apply(_ newLayout: KeybarLayout?) {
        guard let newLayout else {
            DebugLog.shared.log(.keybar, "keybar:layoutApply refused")
            return
        }
        DebugLog.shared.log(.keybar, "keybar:layoutApply left=\(newLayout.left.count) middle=\(newLayout.middle.count) right=\(newLayout.right.count)")
        store.settings.layout = newLayout
    }

    /// Map a fixed KeybarSlot to its FixedKeyID for the swipe-secondary editor.
    /// Only symbol + Tab rows are editable here; F-keys come from the Fn slot
    /// (not a KeybarSlot row) and keep their built-in defaults.
    private func fixedKeyID(for slot: KeybarSlot) -> FixedKeyID? {
        switch slot {
        case .symbol(let s): return .symbol(s)
        case .tab:           return .tab
        default:             return nil
        }
    }

    private func slotLabel(_ slot: KeybarSlot) -> String {
        keybarEditorTitle(for: slot, library: store.settings.library)
    }
}
