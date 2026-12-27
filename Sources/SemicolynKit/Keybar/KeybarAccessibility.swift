// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only

// VoiceOver text and actions for the keybar's keys. Each key is one labeled element; what a
// sighted user does with a swipe, a long press or the pad is a named action instead.

/// How VoiceOver says a typed symbol: the character's name, since a raw "|" or "~" is read
/// as nothing or as a punctuation noise. Characters without a name (letters, digits) are
/// spoken as themselves.
public func spokenSymbolName(_ symbol: String) -> String {
    switch symbol {
    case " ":  return "space"
    case "~":  return "tilde"
    case "`":  return "backtick"
    case "!":  return "exclamation mark"
    case "@":  return "at sign"
    case "#":  return "hash"
    case "$":  return "dollar sign"
    case "%":  return "percent"
    case "^":  return "caret"
    case "&":  return "ampersand"
    case "*":  return "asterisk"
    case "(":  return "open parenthesis"
    case ")":  return "close parenthesis"
    case "-":  return "dash"
    case "_":  return "underscore"
    case "=":  return "equals"
    case "+":  return "plus"
    case "[":  return "open bracket"
    case "]":  return "close bracket"
    case "{":  return "open brace"
    case "}":  return "close brace"
    case "\\": return "backslash"
    case "|":  return "pipe"
    case ";":  return "semicolon"
    case ":":  return "colon"
    case "'":  return "apostrophe"
    case "\"": return "double quote"
    case ",":  return "comma"
    case ".":  return "dot"
    case "<":  return "less than"
    case ">":  return "greater than"
    case "/":  return "slash"
    case "?":  return "question mark"
    default:
        // An upper-case letter is "capital G": a bare "G" is read like a lower-case one.
        if symbol.count == 1, let c = symbol.first, c.isLetter, c.isUppercase, c.lowercased() != symbol {
            return "capital \(symbol)"
        }
        return symbol
    }
}

/// How VoiceOver says a swipe secondary: a literal by its character name, a key by its name
/// with any modifiers first ("Control Shift Tab", "up arrow").
public func spokenName(for value: SecondaryValue) -> String {
    switch value {
    case .literal(let s):
        return spokenSymbolName(s)
    case .key(let input, let mods):
        var parts: [String] = []
        if mods.control { parts.append("Control") }
        if mods.option { parts.append("Alt") }
        if mods.shift { parts.append("Shift") }
        parts.append(_spokenKeyInput(input))
        return parts.joined(separator: " ")
    }
}

private func _spokenKeyInput(_ input: KeyInput) -> String {
    switch input {
    case .char(let c):      return spokenSymbolName(String(c))
    case .escape:           return "Escape"
    case .tab:              return "Tab"
    case .enter:            return "Return"
    case .backspace:        return "Backspace"
    case .arrow(let d):     return "\(d.rawValue) arrow"
    case .function(let n):  return "F\(n)"
    }
}

/// One named VoiceOver action standing in for a swipe on a fixed key.
public struct SwipeAccessibilityAction: Equatable, Sendable, Identifiable {
    public var id: KeySwipeDirection { direction }
    public let direction: KeySwipeDirection
    /// The action's name, e.g. "Send underscore".
    public let name: String
}

/// The named actions for a fixed key's bound swipe secondaries: up first, then down, each
/// only when bound.
/// When both directions send the same thing, each name gets its direction ("Send tilde, up")
/// so the two stay distinct in the rotor.
public func fixedKeyAccessibilityActions(_ secondaries: SwipeSecondaries) -> [SwipeAccessibilityAction] {
    let up = secondaries.up.map { "Send \(spokenName(for: $0))" }
    let down = secondaries.down.map { "Send \(spokenName(for: $0))" }
    let clash = up != nil && up == down
    var actions: [SwipeAccessibilityAction] = []
    if let up {
        actions.append(SwipeAccessibilityAction(direction: .up, name: clash ? "\(up), up" : up))
    }
    if let down {
        actions.append(SwipeAccessibilityAction(direction: .down, name: clash ? "\(down), down" : down))
    }
    return actions
}

// MARK: - Modifier key

/// The modifier key's label: its tap arms Control.
public let modifierKeyAccessibilityLabel = "Control"

/// The modifier key's spoken state, so an armed modifier is not conveyed by color alone:
/// "Control armed, Alt armed, Shift armed" for whichever are armed, else "Not armed".
public func modifierAccessibilityValue(_ state: ModifierState) -> String {
    var armed: [String] = []
    if state.ctrl != .off { armed.append("Control armed") }
    if state.altArmed { armed.append("Alt armed") }
    if state.shiftArmed { armed.append("Shift armed") }
    return armed.isEmpty ? "Not armed" : armed.joined(separator: ", ")
}

/// The non-default modifier a VoiceOver action toggles (Control is the key's own tap).
public enum ModifierToggle: Equatable, Hashable, Sendable { case alt, shift }

/// One named action on the modifier key.
public struct ModifierAccessibilityAction: Equatable, Sendable, Identifiable {
    public var id: ModifierToggle { toggle }
    public let toggle: ModifierToggle
    public let name: String
}

/// The modifier key's actions for the swipe-up Alt and swipe-down Shift toggles; each names
/// what it will do now ("Arm Alt", or "Disarm Alt" when already armed).
public func modifierAccessibilityActions(_ state: ModifierState) -> [ModifierAccessibilityAction] {
    [
        ModifierAccessibilityAction(toggle: .alt, name: state.altArmed ? "Disarm Alt" : "Arm Alt"),
        ModifierAccessibilityAction(toggle: .shift, name: state.shiftArmed ? "Disarm Shift" : "Arm Shift"),
    ]
}

// MARK: - Esc pill

/// The Esc pill's label.
public let escKeyAccessibilityLabel = "Escape"
/// Tells a VoiceOver user the long press exists: it is a named action. Hints say what is
/// available, not which gesture reaches it.
public let escKeyAccessibilityHint = "Settings and session menu in actions."
/// The action standing in for the Esc pill's long press.
public let escKeySettingsActionName = "Settings and session menu"

// MARK: - Pad

/// An action on the pad: an arrow key, or the pane menu (the pad's long press).
public enum PadAccessibilityAction: Equatable, Hashable, Sendable {
    case arrow(ArrowDirection)
    case paneMenu

    /// The action's name in the actions rotor.
    public var name: String {
        switch self {
        case .arrow(let d):  return "Arrow \(d.rawValue)"
        case .paneMenu:      return paneMenuActionName
        }
    }
}

/// The pad's label.
public let padAccessibilityLabel = "Arrow keys"
/// The pad's hint: the arrows are named actions.
public let padAccessibilityHint = "Arrow keys in actions."

/// Tab's hint: set only while it has the Pane menu action (tmux on screen).
public func tabAccessibilityHint(tmuxOnScreen: Bool) -> String? {
    tmuxOnScreen ? "Pane menu in actions." : nil
}
/// The name of the pane menu action (Tab's and the pad's long press under tmux).
public let paneMenuActionName = "Pane menu"

/// The pad's actions: the four arrows, plus the pane menu while tmux is on screen.
public func padAccessibilityActions(tmuxOnScreen: Bool) -> [PadAccessibilityAction] {
    var actions: [PadAccessibilityAction] = [.arrow(.up), .arrow(.down), .arrow(.left), .arrow(.right)]
    if tmuxOnScreen { actions.append(.paneMenu) }
    return actions
}

// MARK: - Gesture keys

/// One named action on a gesture key (a custom slot).
public struct CustomSlotAccessibilityAction: Equatable, Sendable, Identifiable {
    public var id: CustomSlotGesture { gesture }
    public let gesture: CustomSlotGesture
    /// e.g. "Swipe up: Git status".
    public let name: String
}

/// A gesture key's VoiceOver label: its displayed label, else "Gesture key".
public func customSlotAccessibilityLabel(_ slot: CustomSlot, macroName: (MacroID) -> String?) -> String {
    slot.displayLabel(macroName: macroName) ?? "Gesture key"
}

/// A gesture key's actions for its swipe-up, swipe-down and long-press bindings (the tap is
/// the default action), in that order. A binding is skipped when it would do nothing: its
/// macro is gone. The name is the binding's override label, else its macro's name.
public func customSlotAccessibilityActions(_ slot: CustomSlot,
                                           macroName: (MacroID) -> String?) -> [CustomSlotAccessibilityAction] {
    let gestures: [(CustomSlotGesture, String)] = [
        (.swipeUp, "Swipe up"), (.swipeDown, "Swipe down"), (.longPress, "Long press"),
    ]
    return gestures.compactMap { gesture, prefix in
        guard let binding = slot.binding(for: gesture), let macro = macroName(binding.macro) else { return nil }
        let label = binding.overrideLabel.flatMap { $0.isEmpty ? nil : $0 } ?? macro
        return CustomSlotAccessibilityAction(gesture: gesture, name: "\(prefix): \(label)")
    }
}

// MARK: - Macro steps

/// How VoiceOver says one macro step: its modifiers, then its key ("Control R", "Return",
/// "space", "F5").
public func macroEventSpokenName(_ event: MacroEvent) -> String {
    spokenName(for: .key(event.key, event.modifiers))
}

/// The label for step `index` (zero based) of a macro being built: "Step 2, Control R".
public func macroStepAccessibilityLabel(index: Int, event: MacroEvent) -> String {
    "Step \(index + 1), \(macroEventSpokenName(event))"
}

/// The events typing `text` records in "Build it", and the modifiers still armed after.
/// `modifiers` arm ONE key, the first character, and only the ones `encodeKey` honours for
/// it (Kit `applyModifiers`); the rest stay armed for a later key. Empty text records
/// nothing and keeps every modifier armed.
public func macroEvents(forText text: String,
                        modifiers: KeyModifiers) -> (events: [MacroEvent], remaining: KeyModifiers) {
    var remaining = modifiers
    let events = text.enumerated().map { index, ch -> MacroEvent in
        guard index == 0 else { return MacroEvent(key: .char(ch)) }
        let split = applyModifiers(modifiers, to: .char(ch))
        remaining = split.kept
        return MacroEvent(key: .char(ch), modifiers: split.applied)
    }
    return (events, remaining)
}

// MARK: - Appearance pickers

/// The spoken label of a theme row: its name, then "Supporter" for a locked theme or
/// "previewing" while a locked theme is being previewed. Whether it is the chosen theme is
/// the selected trait's job, not part of the label.
public func themeRowAccessibilityLabel(name: String, locked: Bool, previewing: Bool) -> String {
    guard locked else { return name }
    return previewing ? "\(name), previewing" : "\(name), Supporter"
}

/// The body "Build it" saves: the recorded steps plus any text typed but not yet added
/// (with the armed modifiers on its first character, as **Add** would). Nil when an armed
/// modifier would be left unused (armed with no text to take it), so Save stays off
/// instead of silently dropping it.
public func macroBuildBody(recorded: [MacroEvent], pendingText: String,
                           pendingModifiers: KeyModifiers) -> [MacroEvent]? {
    let pending = macroEvents(forText: pendingText, modifiers: pendingModifiers)
    guard pending.remaining.isEmpty else { return nil }
    return recorded + pending.events
}
