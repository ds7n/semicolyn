// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import SemicolynKit

/// The modal flows reachable from the Keybar editor's "+ Add" / row edit.
private enum KeybarEditorSheet: Identifiable {
    case launcher, createMacro, createSlot
    case editSlot(CustomSlot)
    case editFixed(FixedKeyID)
    var id: String {
        switch self {
        case .launcher:          return "launcher"
        case .createMacro:       return "createMacro"
        case .createSlot:        return "createSlot"
        case .editSlot(let s):   return "edit-\(s.id.raw)"
        case .editFixed(let k):  return "editfixed-\(k)"
        }
    }
}

/// Settings → Keybar: every slot in order across the Left, Middle (swipe to
/// scroll) and Right regions. Reorder via drag handles, delete via swipe (Esc,
/// Pad and the Modifier excluded), move between regions via each row's Move menu
/// (or a long press on the row).
/// "Reset Keybar…" (confirmed) restores the layout, swipes and the
/// hardware-keyboard toggle (edited in Settings > Keyboard & Shortcuts); macros and gesture keys
/// are kept.
///
/// Note: SwiftUI cross-section drag is unreliable, so moving between regions
/// uses an explicit per-row "Move to" menu instead of dragging across sections.
struct KeybarEditorView: View {
    @ObservedObject var store: KeybarSettingsStore
    @State private var confirmingReset = false
    @State private var editorSheet: KeybarEditorSheet?

    private var layout: KeybarLayout { store.settings.layout }

    var body: some View {
        List {
            ForEach(KeybarRegion.allCases, id: \.self) { region in
                regionSection(region)
            }

            Section { addMenu } footer: {
                Text("A macro sends saved text or keys with one tap. A macro key runs one macro. A gesture key runs a different macro for tap, swipe up, swipe down and long-press.")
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
        .environment(\.editMode, .constant(.active))   // always show reorder handles
        .navigationTitle("Keybar")
        .sheet(item: $editorSheet) { which in
            NavigationStack {
                switch which {
                case .launcher:        MacroLibraryView(store: store, showsDoneButton: true)
                case .createMacro:
                    // From the Add menu a new macro lands on the bar as a macro key.
                    MacroCreationView(store: store) { store.appendToMiddle(.pinnedMacro($0.id)) }
                case .createSlot:      CustomSlotEditorView(store: store, slot: nil)
                case .editSlot(let s):  CustomSlotEditorView(store: store, slot: s)
                case .editFixed(let k): FixedKeySecondaryEditorView(store: store, id: k)
                }
            }
        }
    }

    // MARK: - Row

    @ViewBuilder private func regionSection(_ region: KeybarRegion) -> some View {
        let slots = layout.slots(in: region)
        Section(regionTitle(region)) {
            ForEach(slots, id: \.self) { slot in
                row(slot, in: region)
                    .deleteDisabled(!KeybarLayout.isRemovable(slot))
            }
            .onMove { store.settings.layout = layout.reordering(region, fromOffsets: $0, toOffset: $1) }
            .onDelete { delete($0, from: slots) }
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
        // The same choices on a long press anywhere on the row.
        .contextMenu { moveButtons(slot, from: region) }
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

    @ViewBuilder private var addMenu: some View {
        Menu {
            ForEach(store.settings.addableBuiltIns, id: \.self) { slot in
                Button(slotLabel(slot)) {
                    store.settings.layout = layout.appending(slot, to: .middle)
                }
            }
            // Gesture keys that left the bar (removed, or by Reset) stay in storage; list them
            // so they can be put back instead of rebuilt.
            let offBar = store.settings.offBarCustomSlots
            if !offBar.isEmpty {
                Divider()
                ForEach(offBar) { key in
                    Button(slotLabel(.custom(key.id))) {
                        store.settings.layout = layout.appending(.custom(key.id), to: .middle)
                    }
                }
            }
            Divider()
            Button("Pin Existing Macro…") { editorSheet = .launcher }
            Button("Create Macro…") { editorSheet = .createMacro }
            Button("Create Gesture Key…") { editorSheet = .createSlot }
        } label: {
            Label("Add", systemImage: "plus")
        }
    }

    // MARK: - Actions

    /// Handles a swipe-to-delete on a region. Single-row deletes only; slots that
    /// cannot be removed (Esc, Pad, Modifier) are skipped.
    private func delete(_ offsets: IndexSet, from region: [KeybarSlot]) {
        for index in offsets {
            let slot = region[index]
            guard KeybarLayout.isRemovable(slot) else { continue }
            apply(layout.removing(slot))
        }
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
