// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import SemicolynKit

/// The keyboard accessory bar. Left and right regions render fixed at their
/// edges; the middle region pans horizontally and absorbs the slack. The
/// composition comes from the user's persisted `KeybarSettings`.
struct KeybarView: View {
    @ObservedObject var keybarSettings: KeybarSettingsStore
    @ObservedObject var vm: ConnectionViewModel
    /// Observed live, so attaching or detaching a hardware keyboard mid-session changes the
    /// bar at once: with one connected the bar shrinks to its compact built-in subset, or
    /// hides entirely per the user's setting (4e); detaching it brings the full bar back.
    @ObservedObject var hardwareKeyboard: HardwareKeyboardMonitor
    private var hardwareKeyboardConnected: Bool { hardwareKeyboard.isConnected }
    @Environment(\.theme) private var theme
    @Environment(\.keybarMetrics) private var metrics
    /// Opens Settings→Keybar (long-press the Esc pill). Seed of the spec's
    /// unified picker; the rest of that picker is a later slice.
    @State private var showingSettings = false

    private var layout: KeybarLayout { keybarSettings.settings.layout }

    /// Hardware keyboard connected + the user opted to hide the keybar (4e). The
    /// predictor strip is governed independently and stays put.
    private var hidden: Bool {
        hardwareKeyboardConnected && keybarSettings.settings.hideKeybarWithHardwareKeyboard
    }

    var body: some View {
        Group {
            if hidden {
                EmptyView()
            } else if hardwareKeyboardConnected {
                barChrome { compactContent }
            } else {
                barChrome { fullContent }
            }
        }
        // The UIInputViewAudioFeedback context for `UIDevice.playInputClick()` is now
        // provided by `KeybarInputAccessory` (this keybar is hosted as the terminal's
        // real inputAccessoryView), so no in-view audio-feedback host is needed here.
        .sheet(isPresented: $showingSettings, onDismiss: { vm.requestKeyboardFocus() }) {
            SettingsView(keybarSettings: keybarSettings,
                         session: vm.sessionControls)
        }
    }

    /// Shared bar chrome: themed panel background + insets.
    ///
    /// Device #2 (Build 2): the full-width frame must align its content `.leading`, or SwiftUI
    /// centers/distributes the bar's HStack across the full width and the locked keys spread
    /// edge-to-edge with large gaps. `.leading` packs them at the leading edge (the Build-1
    /// probe on the inner ScrollView was the wrong element; this is the real fix).
    @ViewBuilder private func barChrome<C: View>(@ViewBuilder _ content: () -> C) -> some View {
        content()
            // Tightened input area (2026-07-24): 3→2; sides 8→4 (2026-10-12). Each key now
            // carries half the gap and the vertical padding as touch area (`SlotChrome`), so
            // the bar's own padding is the remainder: the same pixels as before.
            .padding(.horizontal, 4 - metrics.hitOutsetX)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(theme.surface.panel))
    }

    /// Full bar: fixed left + horizontally scrolling middle + fixed right.
    /// The middle ScrollView takes `maxWidth: .infinity`, so it owns all slack and
    /// both fixed regions pack tight against their edges. The 3pt gap between keys is
    /// each key's own touch margin (`SlotChrome`), so the stacks have no spacing; a
    /// hairline divider is overlaid on the boundary between regions and takes no space.
    private var fullContent: some View {
        HStack(spacing: 0) {
            if !layout.left.isEmpty {
                HStack(spacing: 0) {
                    ForEach(Array(layout.left.enumerated()), id: \.offset) { i, slot in
                        edgeKey(slotView(slot), leading: i == 0)
                    }
                }
                .overlay(alignment: .trailing) { regionDivider.offset(x: 0.5) }
            }
            fKeyScroller(scrollItems)
            if !layout.right.isEmpty {
                HStack(spacing: 0) {
                    ForEach(Array(layout.right.enumerated()), id: \.offset) { i, slot in
                        edgeKey(slotView(slot), trailing: i == layout.right.count - 1)
                    }
                }
                .overlay(alignment: .leading) { regionDivider.offset(x: -0.5) }
            }
        }
    }

    /// The horizontally scrolling row of keys (the middle region, or the F-keys).
    private func fKeyScroller(_ items: [KeybarScrollItem]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 0) {
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    scrollItemView(item)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// The bar's edge padding: the drawn keys' inset from the screen edge, beyond their
    /// own half-gap touch margin.
    private var edgePadding: CGFloat { CGFloat(4 - metrics.hitOutsetX) }

    /// `key`, its touch area stretched over the bar's edge padding on the screen-edge
    /// side(s) (`KeyEdgeExtra`). The negative padding cancels the extra in layout, so the
    /// drawn key does not move: only taps that drift off the edge now land on it.
    @ViewBuilder private func edgeKey<K: View>(_ key: K, leading: Bool = false, trailing: Bool = false) -> some View {
        let extra = KeyEdgeExtra(leading: leading ? edgePadding : 0, trailing: trailing ? edgePadding : 0)
        key.environment(\.keyEdgeExtra, extra)
            .padding(.leading, -extra.leading)
            .padding(.trailing, -extra.trailing)
    }

    /// A subtle 1pt line centered on the boundary between two regions (the keys' own
    /// touch margins make up the gap there; offset ±0.5 puts the line's centre on the edge).
    private var regionDivider: some View {
        Capsule()
            .fill(Color(theme.text.secondary).opacity(0.35))
            .frame(width: 1, height: 18)
            .allowsHitTesting(false)
    }

    /// Compact bar (hardware keyboard): built-in widgets from the fixed regions
    /// only, each kept on its own side, plus Fn (when it is on the bar) so a keyboard
    /// with no function row can still send F1 to F12: while Fn is engaged the F-keys fill
    /// the middle (Kit `compactKeybarContent`). No spacing: each key carries its own gap.
    private var compactContent: some View {
        let compact = compactKeybarContent(layout: layout, fnEngaged: vm.fnState.engaged)
        return HStack(spacing: 0) {
            ForEach(Array(compact.left.enumerated()), id: \.offset) { i, slot in
                edgeKey(slotView(slot), leading: i == 0)
            }
            if compact.center.isEmpty {
                Spacer(minLength: 0)
            } else {
                fKeyScroller(compact.center)
            }
            ForEach(Array(compact.right.enumerated()), id: \.offset) { i, slot in
                edgeKey(slotView(slot), trailing: i == compact.right.count - 1)
            }
        }
    }

    private var scrollItems: [KeybarScrollItem] {
        keybarScrollItems(scrollSlots: layout.middle,
                          fnEngaged: vm.fnState.engaged)
    }

    @ViewBuilder private func scrollItemView(_ item: KeybarScrollItem) -> some View {
        switch item {
        case .fkey(let n):    FkeySlotView(n: n, vm: vm, keybarSettings: keybarSettings)
        case .slot(let slot): slotView(slot)
        }
    }

    /// One slot. Each key view owns its press tracking (`keyTap`, or `keyPressFeedback`
    /// for a key with its own long press), so the tap and the pressed look share one
    /// recognizer.
    @ViewBuilder private func slotView(_ slot: KeybarSlot) -> some View {
        switch slot {
        case .escPill:        EscPillView(vm: vm, onOpenSettings: { showingSettings = true })
        case .pad:            PadView(vm: vm, inTmux: vm.tmuxOnScreen)
        case .modifier:       ModifierSlotView(modifiers: vm.keybar.modifiers,
                                               behavior: keybarSettings.settings.ctrlBehavior, vm: vm)
        case .modifierKey(let spec):
            ModifierKeySlotView(spec: spec, modifiers: vm.keybar.modifiers, vm: vm)
        case .tab:            TabSlotView(vm: vm, keybarSettings: keybarSettings, inTmux: vm.tmuxOnScreen)
        case .fn:             FnSlotView(mode: vm.fnState.mode, vm: vm)
        case .hideKeyboard:   HideKeyboardSlotView(vm: vm)
        case .symbol(let s):  SymbolSlotView(symbol: s, vm: vm, keybarSettings: keybarSettings)
        case .pinnedMacro(let id):
            if let macro = keybarSettings.settings.library.macro(id) {
                PinnedMacroSlotView(macro: macro, vm: vm)
            } else {
                MissingSlotView()
            }
        case .custom(let id):
            if let slot = keybarSettings.settings.library.customSlot(id) {
                CustomSlotView(slot: slot, library: keybarSettings.settings.library, vm: vm)
            } else {
                MissingSlotView()
            }
        }
    }
}
