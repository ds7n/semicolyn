// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// The display glyph for a swipe secondary: a literal renders as itself; a key
/// renders as its symbol (tab -> ⇥, shift-tab -> ⇤, escape -> ⎋, enter -> ⏎,
/// backspace -> ⌫, arrows -> ↑↓←→, Fn -> "F<n>", char -> the char). Pure so the
/// keybar's hint labels are unit-tested on Linux, not only visually on device.
public func hintGlyph(for v: SecondaryValue) -> String {
    switch v {
    case .literal(let s): return s
    case .key(let input, let mods):
        switch input {
        case .tab:       return mods.shift ? "⇤" : "⇥"
        case .escape:    return "⎋"
        case .enter:     return "⏎"
        case .backspace: return "⌫"
        case .arrow(let d):
            switch d { case .up: return "↑"; case .down: return "↓"
                       case .left: return "←"; case .right: return "→" }
        case .function(let n): return "F\(n)"
        case .char(let c):     return String(c)
        }
    }
}

/// The up/down hint glyphs for a key, each nil when that direction is unbound.
/// A pure projection of `SwipeSecondaries` onto (up, down) display strings, so the
/// slot view can render the stacked hint column (up over down) without logic.
public func hintGlyphs(for s: SwipeSecondaries) -> (up: String?, down: String?) {
    (up: s.up.map(hintGlyph(for:)), down: s.down.map(hintGlyph(for:)))
}

/// The mark a gesture key draws for a swipe: the first character of what the swipe runs
/// (its override label, else its macro's name), uppercased, so the key shows WHAT a
/// swipe does; `fallback` (an arrow) when the label is empty or the swipe unbound.
public func gestureKeyHint(label: String?, fallback: String) -> String {
    guard let first = label?.trimmingCharacters(in: .whitespaces).first else { return fallback }
    return String(first).uppercased()
}

/// The height (pt) of the flick preview bubble over a key: `growth` taller than the key,
/// but, while the suggestion strip sits above the keybar, no taller than the key's
/// distance to the top of the accessory (`keyTop`) so it stays inside the accessory.
/// With the strip hidden there is no room above the bar, so the bubble rises over the
/// terminal's bottom edge at full size instead.
public func flickBubbleHeight(keyHeight: Double, keyTop: Double, stripShown: Bool,
                              growth: Double = 12) -> Double {
    let wanted = keyHeight + growth
    return stripShown ? max(0, min(wanted, keyTop)) : wanted
}
