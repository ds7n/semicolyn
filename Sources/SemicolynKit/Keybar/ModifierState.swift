// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only

/// Ctrl arming state (function-keys spec, amended: tap=arm one-shot). The former
/// `.locked` state and its double-tap gesture were removed, the double-tap
/// recognizer forced SwiftUI to wait out the double-tap window before firing the
/// single-tap arm, which made touching Ctrl feel laggy (~0.5s). Ctrl is one-shot
/// only now; Alt/Shift already were.
public enum CtrlState: Equatable, Sendable { case off, armed }

/// The keybar's modifier arming state machine. One-shot arms (the ⌃ key's tap and
/// flicks) clear after a keystroke; toggled modifiers (a Toggle modifier key) stay on
/// until toggled off; held modifiers (a Hold modifier key) stay on while a finger is on
/// the key.
public struct ModifierState: Equatable, Sendable {
    public private(set) var ctrl: CtrlState = .off
    public private(set) var altArmed: Bool = false
    public private(set) var shiftArmed: Bool = false
    /// Modifiers turned on by a Toggle key; they survive keystrokes.
    public private(set) var toggled = KeyModifiers()
    /// Modifiers on while a Hold key is touched; they survive keystrokes.
    public private(set) var held = KeyModifiers()

    public init() {}

    /// Single tap on the Ctrl gesture: off→armed, armed→off (one-shot toggle).
    public mutating func tapCtrl() {
        switch ctrl {
        case .off:   ctrl = .armed
        case .armed: ctrl = .off
        }
    }

    /// Swipe-up arms Alt for one keystroke (no lock); flicking again before a key is typed
    /// disarms it, like tapping an armed Ctrl.
    public mutating func toggleAlt() { altArmed.toggle() }

    /// Swipe-down arms Shift for one keystroke (no lock); a repeat flick disarms it.
    public mutating func toggleShift() { shiftArmed.toggle() }

    /// One-shot arms `mods` (a One-shot modifier key). When all of them are already
    /// armed, disarms them instead, like tapping an armed ⌃.
    public mutating func toggleOneShot(_ mods: KeyModifiers) {
        let armed = oneShot.contains(mods)
        if mods.control { ctrl = armed ? .off : .armed }
        if mods.option { altArmed = !armed }
        if mods.shift { shiftArmed = !armed }
    }

    /// A Toggle key's tap: turns `mods` on until tapped again; when all of them are
    /// already on, turns them off.
    public mutating func toggleLatch(_ mods: KeyModifiers) {
        let on = toggled.contains(mods)
        if mods.control { toggled.control = !on }
        if mods.option { toggled.option = !on }
        if mods.shift { toggled.shift = !on }
    }

    /// A Hold key touched (`down`) or released.
    public mutating func setHeld(_ mods: KeyModifiers, down: Bool) {
        if mods.control { held.control = down }
        if mods.option { held.option = down }
        if mods.shift { held.shift = down }
    }

    /// The one-shot arms alone.
    public var oneShot: KeyModifiers {
        KeyModifiers(control: ctrl != .off, option: altArmed, shift: shiftArmed)
    }

    /// The modifiers to apply to the next keystroke: one-shot, toggled and held.
    public func current() -> KeyModifiers {
        oneShot.union(toggled).union(held)
    }

    /// True when any modifier is armed, toggled or held, i.e. a plain character typed
    /// on the terminal keyboard should be re-encoded through `encodeKey` rather than
    /// sent raw.
    public var hasArmedModifier: Bool { !current().isEmpty }

    /// Clear one-shot arms after a keystroke fires; toggled and held modifiers stay.
    public mutating func consumeAfterKeystroke() {
        if ctrl == .armed { ctrl = .off }
        altArmed = false
        shiftArmed = false
    }
}
