// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only

/// How a modifier key acts when touched.
public enum ModifierBehavior: String, CaseIterable, Sendable, Codable, Hashable {
    /// A tap arms the modifiers for the next key only (the keybar's classic behaviour).
    case oneShot
    /// A tap turns the modifiers on for every key until the key is tapped again.
    case toggle
    /// The modifiers are on only while a finger is on the key.
    case hold

    /// The name shown in the "Stays on for" menu.
    public var title: String {
        switch self {
        case .oneShot: return "Next key only"
        case .toggle:  return "Until tapped again"
        case .hold:    return "While held"
        }
    }

    /// One line on what the behaviour does, for the Settings footer.
    public var explanation: String {
        switch self {
        case .oneShot: return "Applies to the next key you type, then turns off."
        case .toggle:  return "Applies to every key you type until you tap this key again."
        case .hold:    return "Applies only while your finger is on this key; type with your other thumb."
        }
    }
}

extension KeyModifiers {
    /// No modifier set.
    public var isEmpty: Bool { !control && !option && !shift }

    /// Every modifier set in either.
    public func union(_ other: KeyModifiers) -> KeyModifiers {
        KeyModifiers(control: control || other.control,
                     option: option || other.option,
                     shift: shift || other.shift)
    }

    /// Whether every modifier set in `other` is also set here.
    public func contains(_ other: KeyModifiers) -> Bool {
        (control || !other.control) && (option || !other.option) && (shift || !other.shift)
    }

    /// The keybar glyphs, in Apple's order: "⌃⌥⇧" for all three, "" for none.
    public var glyphs: String {
        (control ? "⌃" : "") + (option ? "⌥" : "") + (shift ? "⇧" : "")
    }

    /// The spoken / written names joined by "+", e.g. "Ctrl+Shift"; "" for none.
    public var names: String {
        [control ? "Ctrl" : nil, option ? "Alt" : nil, shift ? "Shift" : nil]
            .compactMap { $0 }.joined(separator: "+")
    }
}

/// A user-added modifier key: which modifiers it sets and how it acts. Lives inline in
/// the layout (`KeybarSlot.modifierKey`), so two keys with the same spec cannot both be
/// on the bar, like any other slot.
public struct ModifierKeySpec: Hashable, Sendable, Codable {
    public var modifiers: KeyModifiers
    public var behavior: ModifierBehavior

    public init(modifiers: KeyModifiers, behavior: ModifierBehavior) {
        self.modifiers = modifiers
        self.behavior = behavior
    }

    /// Wire form of the modifiers inside a slot's `value`: "ctrl+alt+shift" subsets.
    var wireModifiers: String {
        [modifiers.control ? "ctrl" : nil, modifiers.option ? "alt" : nil, modifiers.shift ? "shift" : nil]
            .compactMap { $0 }.joined(separator: "+")
    }

    /// Parses `wireModifiers`; nil for an unknown token or no modifier at all.
    static func modifiers(fromWire text: String) -> KeyModifiers? {
        var m = KeyModifiers()
        for token in text.split(separator: "+") {
            switch token {
            case "ctrl":  m.control = true
            case "alt":   m.option = true
            case "shift": m.shift = true
            default:      return nil
            }
        }
        return m.isEmpty ? nil : m
    }
}
