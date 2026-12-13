// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only

/// The modifiers `encodeKey` really honours for `key`; the others are dropped when the key
/// is sent. Escape, Return, Backspace, the arrows and F-keys take none. Tab takes Shift
/// (Back-tab). A character takes Alt always (it sends Escape first), Ctrl only when it has a
/// control form (letters, `@[\]^_`, space, `?`), and Shift only when it has a distinct
/// upper case (a letter, but not a digit or "ß").
public func modifiersSupported(for key: KeyInput) -> KeyModifiers {
    switch key {
    case .escape, .enter, .backspace, .arrow, .function:
        return KeyModifiers()
    case .tab:
        return KeyModifiers(shift: true)
    case .char(let ch):
        return KeyModifiers(control: controlByte(for: ch) != nil, option: true,
                            shift: shiftedCharacter(for: ch) != nil)
    }
}

/// Splits armed modifiers for one key: `applied` is what the key will really send, `kept`
/// stays armed for a later key. Shift is not applied together with a Ctrl that applies
/// (`encodeKey` sends the control byte and ignores Shift), and stays armed.
public func applyModifiers(_ requested: KeyModifiers,
                           to key: KeyInput) -> (applied: KeyModifiers, kept: KeyModifiers) {
    let supported = modifiersSupported(for: key)
    var applied = KeyModifiers(control: requested.control && supported.control,
                               option: requested.option && supported.option,
                               shift: requested.shift && supported.shift)
    if applied.control { applied.shift = false }
    let kept = KeyModifiers(control: requested.control && !applied.control,
                            option: requested.option && !applied.option,
                            shift: requested.shift && !applied.shift)
    return (applied, kept)
}
