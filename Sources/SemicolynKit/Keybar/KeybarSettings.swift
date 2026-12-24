// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only

/// The full, persistable keybar customization: the user's three-region slot
/// composition and (4d-2) the macro / custom-slot library it references.
/// Persisted as JSON by the App's settings store.
public struct KeybarSettings: Equatable, Sendable, Codable {
    public var layout: KeybarLayout
    public var library: KeybarLibrary
    /// 4e: hide the keybar entirely when a hardware keyboard is connected. The
    /// predictor strip is governed independently and is unaffected by this.
    public var hideKeybarWithHardwareKeyboard: Bool
    /// User overrides for fixed-key swipe secondaries (symbol/tab/fkey). Empty = all defaults.
    public var fixedKeySecondaries: [FixedKeyID: SwipeSecondaries] = [:]
    /// Opt-in "Larger keys" (Settings > Keyboard & Shortcuts): a taller bar (44 pt) and larger key
    /// and suggestion text. Costs about one terminal row.
    public var largerKeys: Bool
    /// "Show suggestions" (Settings > Keyboard & Shortcuts). Off hides the suggestion strip AND stops
    /// learning from typing (`resolvedLearningPause`), so nothing is recorded unseen.
    public var showSuggestions: Bool
    /// How the ⌃ key's tap acts (its editor in Settings → Keybar). Its flicks up (Alt)
    /// and down (Shift) stay one-shot whatever this is.
    public var ctrlBehavior: ModifierBehavior

    public init(layout: KeybarLayout = .default,
                library: KeybarLibrary = .empty,
                hideKeybarWithHardwareKeyboard: Bool = false,
                fixedKeySecondaries: [FixedKeyID: SwipeSecondaries] = [:],
                largerKeys: Bool = false,
                showSuggestions: Bool = true,
                ctrlBehavior: ModifierBehavior = .oneShot) {
        self.layout = layout
        self.library = library
        self.hideKeybarWithHardwareKeyboard = hideKeybarWithHardwareKeyboard
        self.fixedKeySecondaries = fixedKeySecondaries
        self.largerKeys = largerKeys
        self.showSuggestions = showSuggestions
        self.ctrlBehavior = ctrlBehavior
    }

    /// The default: stock layout, empty library, keybar shown.
    public static let `default` = KeybarSettings()

    /// Settings > Keybar > "Reset Keybar…": the layout, swipe overrides and the
    /// hardware-keyboard toggle return to their defaults, while the library (every
    /// macro and gesture key) is kept. Keys that were on the bar leave it, but the
    /// macros and gesture keys they referenced can be added back from "Add".
    /// "Larger keys" and "Show suggestions" are kept too: they are preferences, not
    /// layout, and a reset must not turn learning back on.
    public func resettingKeepingLibrary() -> KeybarSettings {
        KeybarSettings(library: library, largerKeys: largerKeys, showSuggestions: showSuggestions)
    }

    /// The gesture keys in the library that are not on the bar, in library order. They
    /// stay in storage when removed from the bar (or by Reset) and are offered under
    /// "Add" so they can be put back.
    public var offBarCustomSlots: [CustomSlot] {
        let onBar = Set(layout.allSlots)
        return library.customSlots.filter { !onBar.contains(.custom($0.id)) }
    }

    /// The built-in keys Add offers: the default middle keys, Modifier, Tab and Hide
    /// keyboard, each only while it is not on the bar. Fixed order.
    public var addableBuiltIns: [KeybarSlot] {
        let onBar = Set(layout.allSlots)
        let candidates = KeybarLayout.default.middle + [KeybarSlot.modifier, .tab, .hideKeyboard]
        return candidates.filter { !onBar.contains($0) }
    }

    /// Whether the macro `id` is pinned to the bar as a macro key.
    public func isPinned(_ id: MacroID) -> Bool {
        layout.allSlots.contains(.pinnedMacro(id))
    }

    /// How many keybar keys use the macro `id`: a macro key pinned on the bar, plus
    /// every gesture key that binds it on any gesture (counted once per key).
    /// Settings > Macros confirms a delete only when this is above zero.
    public func keyCount(using id: MacroID) -> Int {
        let pinned = layout.allSlots.filter { $0 == .pinnedMacro(id) }.count
        let gestureKeys = library.customSlots.filter { slot in
            CustomSlotGesture.allCases.contains { slot.binding(for: $0)?.macro == id }
        }.count
        return pinned + gestureKeys
    }

    private enum CodingKeys: String, CodingKey {
        case layout, library, hideKeybarWithHardwareKeyboard, fixedKeySecondaries
        case largerKeys, showSuggestions, ctrlBehavior
    }

    /// Decode-only keys of the v1 schema: the retired whole-bar mirror toggle.
    private enum LegacyKeys: String, CodingKey { case layout, direction }
    private enum LegacyLayoutKeys: String, CodingKey { case locked, scroll }

    /// Back-compatible decode: keys added after a user's blob was written default
    /// rather than failing the decode (which would reset the layout). A v1 layout
    /// saved with `direction == "lockedRight"` migrates mirrored so the bar looks
    /// the same; any other or unknown direction migrates non-mirrored. Encoding
    /// always writes v2 without `direction`, so the migration runs once. A layout equal
    /// to ``KeybarLayout/previousDefault`` decodes as ``KeybarLayout/default``.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let saved = try c.decode(KeybarLayout.self, forKey: .layout)
        // An untouched old default follows the new one (Pad between Esc and Tab).
        layout = saved == .previousDefault ? .default : saved
        library = try c.decodeIfPresent(KeybarLibrary.self, forKey: .library) ?? .empty
        hideKeybarWithHardwareKeyboard =
            try c.decodeIfPresent(Bool.self, forKey: .hideKeybarWithHardwareKeyboard) ?? false
        fixedKeySecondaries =
            try c.decodeIfPresent([FixedKeyID: SwipeSecondaries].self, forKey: .fixedKeySecondaries) ?? [:]
        largerKeys = try c.decodeIfPresent(Bool.self, forKey: .largerKeys) ?? false
        showSuggestions = try c.decodeIfPresent(Bool.self, forKey: .showSuggestions) ?? true
        ctrlBehavior = try c.decodeIfPresent(ModifierBehavior.self, forKey: .ctrlBehavior) ?? .oneShot

        let legacy = try decoder.container(keyedBy: LegacyKeys.self)
        guard (try? legacy.decodeIfPresent(String.self, forKey: .direction)) == "lockedRight" else { return }
        let v1 = try legacy.nestedContainer(keyedBy: LegacyLayoutKeys.self, forKey: .layout)
        guard v1.contains(.locked) else { return }
        layout = KeybarLayout.fromV1(locked: try v1.decode([KeybarSlot].self, forKey: .locked),
                                     scroll: try v1.decode([KeybarSlot].self, forKey: .scroll),
                                     mirrored: true)
    }
}
