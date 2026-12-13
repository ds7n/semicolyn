// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import SemicolynKit

final class KeybarAccessibilityTests: XCTestCase {
    // MARK: spoken names

    func testSymbolsAreSpokenByName() {
        XCTAssertEqual(spokenSymbolName("|"), "pipe")
        XCTAssertEqual(spokenSymbolName("~"), "tilde")
        XCTAssertEqual(spokenSymbolName("/"), "slash")
        XCTAssertEqual(spokenSymbolName("\\"), "backslash")
        XCTAssertEqual(spokenSymbolName("-"), "dash")
        XCTAssertEqual(spokenSymbolName("\""), "double quote")
        XCTAssertEqual(spokenSymbolName(" "), "space")
    }

    func testUnnamedCharactersAreSpokenAsThemselves() {
        XCTAssertEqual(spokenSymbolName("a"), "a")
        XCTAssertEqual(spokenSymbolName("7"), "7")
        XCTAssertEqual(spokenSymbolName(""), "")
    }

    func testEveryDefaultKeybarSymbolAndSecondaryHasItsExactName() {
        let expected: [String: String] = [
            "-": "dash", "|": "pipe", "/": "slash", "$": "dollar sign", "\"": "double quote", ".": "dot",
            "_": "underscore", "=": "equals", ">": "greater than", ";": "semicolon", "\\": "backslash",
            "*": "asterisk", "(": "open parenthesis", ")": "close parenthesis", "'": "apostrophe",
            ":": "colon", "{": "open brace", "}": "close brace",
        ]
        var seen = Set<String>()
        for slot in KeybarLayout.default.allSlots {
            guard case .symbol(let s) = slot else { continue }
            seen.insert(s)
            let sec = FixedKeyDefaults.defaults(for: .symbol(s))
            for case .literal(let l)? in [sec.up, sec.down] { seen.insert(l) }
        }
        XCTAssertEqual(seen, Set(expected.keys))
        for s in seen { XCTAssertEqual(spokenSymbolName(s), expected[s], "name for \(s)") }
    }

    func testUpperCaseLettersAreSpokenAsCapitals() {
        XCTAssertEqual(spokenSymbolName("G"), "capital G")
        XCTAssertEqual(spokenSymbolName("g"), "g")
        XCTAssertEqual(spokenSymbolName("7"), "7")
        XCTAssertEqual(spokenName(for: .key(.char("G"), KeyModifiers())), "capital G")
        XCTAssertEqual(macroEventSpokenName(MacroEvent(key: .char("G"))), "capital G")
    }

    func testSecondaryNames() {
        XCTAssertEqual(spokenName(for: .literal("_")), "underscore")
        XCTAssertEqual(spokenName(for: .key(.tab, KeyModifiers(shift: true))), "Shift Tab")
        XCTAssertEqual(spokenName(for: .key(.arrow(.left), KeyModifiers())), "left arrow")
        XCTAssertEqual(spokenName(for: .key(.char("c"), KeyModifiers(control: true))), "Control c")
        XCTAssertEqual(spokenName(for: .key(.function(5), KeyModifiers(control: true, option: true, shift: true))),
                       "Control Alt Shift F5")
        XCTAssertEqual(spokenName(for: .key(.escape, KeyModifiers())), "Escape")
        XCTAssertEqual(spokenName(for: .key(.enter, KeyModifiers())), "Return")
        XCTAssertEqual(spokenName(for: .key(.backspace, KeyModifiers())), "Backspace")
    }

    // MARK: fixed-key actions

    func testFixedKeyActionsUpThenDown() {
        let s = SwipeSecondaries(up: .literal("_"), down: .literal("="))
        XCTAssertEqual(fixedKeyAccessibilityActions(s), [
            SwipeAccessibilityAction(direction: .up, name: "Send underscore"),
            SwipeAccessibilityAction(direction: .down, name: "Send equals"),
        ])
    }

    func testFixedKeyActionsOnlyForBoundDirections() {
        XCTAssertEqual(fixedKeyAccessibilityActions(SwipeSecondaries(down: .literal(";"))),
                       [SwipeAccessibilityAction(direction: .down, name: "Send semicolon")])
        XCTAssertEqual(fixedKeyAccessibilityActions(SwipeSecondaries(up: .literal(">"))),
                       [SwipeAccessibilityAction(direction: .up, name: "Send greater than")])
        XCTAssertEqual(fixedKeyAccessibilityActions(SwipeSecondaries()), [])
    }

    func testTabDefaultSecondaryReadsAsShiftTab() {
        let s = FixedKeyDefaults.defaults(for: .tab)
        XCTAssertEqual(fixedKeyAccessibilityActions(s),
                       [SwipeAccessibilityAction(direction: .up, name: "Send Shift Tab")])
    }

    // MARK: modifier key

    func testModifierValueWhenNothingArmed() {
        XCTAssertEqual(modifierAccessibilityValue(ModifierState()), "Not armed")
    }

    func testModifierValueNamesEveryArmedModifier() {
        var m = ModifierState()
        m.tapCtrl()
        XCTAssertEqual(modifierAccessibilityValue(m), "Control armed")
        m.toggleAlt()
        XCTAssertEqual(modifierAccessibilityValue(m), "Control armed, Alt armed")
        m.toggleShift()
        XCTAssertEqual(modifierAccessibilityValue(m), "Control armed, Alt armed, Shift armed")
        m.tapCtrl()
        XCTAssertEqual(modifierAccessibilityValue(m), "Alt armed, Shift armed")
    }

    func testModifierActionsNameWhatTheyWillDo() {
        var m = ModifierState()
        XCTAssertEqual(modifierAccessibilityActions(m), [
            ModifierAccessibilityAction(toggle: .alt, name: "Arm Alt"),
            ModifierAccessibilityAction(toggle: .shift, name: "Arm Shift"),
        ])
        m.toggleAlt()
        XCTAssertEqual(modifierAccessibilityActions(m), [
            ModifierAccessibilityAction(toggle: .alt, name: "Disarm Alt"),
            ModifierAccessibilityAction(toggle: .shift, name: "Arm Shift"),
        ])
        m.toggleShift()
        XCTAssertEqual(modifierAccessibilityActions(m).map(\.name), ["Disarm Alt", "Disarm Shift"])
    }

    // MARK: pad and Esc

    func testPadOffersFourArrowsOutsideTmux() {
        let actions = padAccessibilityActions(tmuxOnScreen: false)
        XCTAssertEqual(actions, [.arrow(.up), .arrow(.down), .arrow(.left), .arrow(.right)])
        XCTAssertEqual(actions.map(\.name), ["Arrow up", "Arrow down", "Arrow left", "Arrow right"])
    }

    func testPadAddsPaneMenuUnderTmux() {
        let actions = padAccessibilityActions(tmuxOnScreen: true)
        XCTAssertEqual(actions.last, .paneMenu)
        XCTAssertEqual(actions, [.arrow(.up), .arrow(.down), .arrow(.left), .arrow(.right), .paneMenu])
        XCTAssertEqual(actions.map(\.name),
                       ["Arrow up", "Arrow down", "Arrow left", "Arrow right", "Pane menu"])
    }

    func testHintsNameWhatIsInTheActionsNotTheGesture() {
        XCTAssertEqual(escKeyAccessibilityHint, "Settings and session menu in actions.")
        XCTAssertEqual(padAccessibilityHint, "Arrow keys in actions.")
        XCTAssertEqual(tabAccessibilityHint(tmuxOnScreen: true), "Pane menu in actions.")
        XCTAssertNil(tabAccessibilityHint(tmuxOnScreen: false))
    }

    func testIdenticalSwipeNamesGetTheirDirection() {
        let s = SwipeSecondaries(up: .literal("~"), down: .literal("~"))
        XCTAssertEqual(fixedKeyAccessibilityActions(s), [
            SwipeAccessibilityAction(direction: .up, name: "Send tilde, up"),
            SwipeAccessibilityAction(direction: .down, name: "Send tilde, down"),
        ])
        XCTAssertEqual(fixedKeyAccessibilityActions(s).map(\.id), [.up, .down])
    }

    // MARK: gesture keys

    private func slot(tap: String? = nil, up: String? = nil, down: String? = nil, hold: String? = nil,
                      upLabel: String? = nil, label: String? = nil) -> CustomSlot {
        func b(_ id: String?, _ l: String? = nil) -> GestureBinding? {
            id.map { GestureBinding(macro: MacroID($0), overrideLabel: l) }
        }
        return CustomSlot(id: CustomSlotID("s"), label: label, tap: b(tap), swipeUp: b(up, upLabel),
                          swipeDown: b(down), longPress: b(hold))
    }

    private let names: [String: String] = ["a": "Alpha", "b": "Beta", "c": "Gamma", "d": "Delta"]
    private func name(_ id: MacroID) -> String? { names[id.raw] }

    func testCustomSlotActionsOrderAndNames() {
        let s = slot(tap: "a", up: "b", down: "c", hold: "d")
        XCTAssertEqual(customSlotAccessibilityActions(s, macroName: name), [
            CustomSlotAccessibilityAction(gesture: .swipeUp, name: "Swipe up: Beta"),
            CustomSlotAccessibilityAction(gesture: .swipeDown, name: "Swipe down: Gamma"),
            CustomSlotAccessibilityAction(gesture: .longPress, name: "Long press: Delta"),
        ])
    }

    func testCustomSlotTapIsNotAnAction() {
        XCTAssertEqual(customSlotAccessibilityActions(slot(tap: "a"), macroName: name), [])
    }

    func testCustomSlotOverrideLabelWinsAndEmptyOverrideFallsBack() {
        XCTAssertEqual(customSlotAccessibilityActions(slot(up: "b", upLabel: "Go"), macroName: name).map(\.name),
                       ["Swipe up: Go"])
        XCTAssertEqual(customSlotAccessibilityActions(slot(up: "b", upLabel: ""), macroName: name).map(\.name),
                       ["Swipe up: Beta"])
    }

    func testCustomSlotOrphanedBindingIsSkipped() {
        XCTAssertEqual(customSlotAccessibilityActions(slot(up: "zzz", down: "c"), macroName: name).map(\.name),
                       ["Swipe down: Gamma"])
    }

    func testCustomSlotLabel() {
        XCTAssertEqual(customSlotAccessibilityLabel(slot(tap: "a"), macroName: name), "Alpha")
        XCTAssertEqual(customSlotAccessibilityLabel(slot(tap: "a", label: "X"), macroName: name), "X")
        XCTAssertEqual(customSlotAccessibilityLabel(slot(tap: "zzz"), macroName: name), "Gesture key")
    }
}

final class MacroStepAccessibilityTests: XCTestCase {
    func testStepLabelsSpeakModifiersAndKeys() {
        XCTAssertEqual(macroStepAccessibilityLabel(index: 0, event: MacroEvent(key: .char("r"), modifiers: KeyModifiers(control: true))),
                       "Step 1, Control r")
        XCTAssertEqual(macroStepAccessibilityLabel(index: 1, event: MacroEvent(key: .enter)), "Step 2, Return")
        XCTAssertEqual(macroStepAccessibilityLabel(index: 9, event: MacroEvent(key: .char(" "))), "Step 10, space")
        XCTAssertEqual(macroEventSpokenName(MacroEvent(key: .function(12))), "F12")
        XCTAssertEqual(macroEventSpokenName(MacroEvent(key: .arrow(.down), modifiers: KeyModifiers(option: true))),
                       "Alt down arrow")
    }

    func testTextEventsCarryModifiersOnTheFirstCharacterOnly() {
        let ctrl = KeyModifiers(control: true)
        let r = macroEvents(forText: "ls", modifiers: ctrl)
        XCTAssertEqual(r.events, [MacroEvent(key: .char("l"), modifiers: ctrl), MacroEvent(key: .char("s"))])
        XCTAssertEqual(r.remaining, KeyModifiers())
    }

    func testOneCharacterWithSeveralModifiers() {
        let r = macroEvents(forText: "r", modifiers: KeyModifiers(control: true, option: true, shift: true))
        // Ctrl wins over Shift in encodeKey, so Shift is not claimed and stays armed.
        XCTAssertEqual(r.events, [MacroEvent(key: .char("r"), modifiers: KeyModifiers(control: true, option: true))])
        XCTAssertEqual(r.remaining, KeyModifiers(shift: true))
    }

    func testUnsupportedModifiersStayArmedAndAreNotRecorded() {
        let r = macroEvents(forText: "5", modifiers: KeyModifiers(control: true, option: true, shift: true))
        XCTAssertEqual(r.events, [MacroEvent(key: .char("5"), modifiers: KeyModifiers(option: true))])
        XCTAssertEqual(r.remaining, KeyModifiers(control: true, shift: true))
    }

    func testTextEventsWithoutModifiersAreLiteral() {
        let r = macroEvents(forText: "a b", modifiers: KeyModifiers())
        XCTAssertEqual(r.events, [MacroEvent(key: .char("a")), MacroEvent(key: .char(" ")), MacroEvent(key: .char("b"))])
        XCTAssertEqual(r.remaining, KeyModifiers())
    }

    func testEmptyTextRecordsNothingAndKeepsModifiersArmed() {
        let r = macroEvents(forText: "", modifiers: KeyModifiers(control: true))
        XCTAssertEqual(r.events, [])
        XCTAssertEqual(r.remaining, KeyModifiers(control: true))
    }
}

final class ThemeRowAccessibilityTests: XCTestCase {
    func testUnlockedThemeIsJustItsName() {
        XCTAssertEqual(themeRowAccessibilityLabel(name: "Glacier", locked: false, previewing: false), "Glacier")
        XCTAssertEqual(themeRowAccessibilityLabel(name: "Glacier", locked: false, previewing: true), "Glacier")
    }

    func testLockedThemeNamesSupporterOrPreviewing() {
        XCTAssertEqual(themeRowAccessibilityLabel(name: "Bell Bronze", locked: true, previewing: false),
                       "Bell Bronze, Supporter")
        XCTAssertEqual(themeRowAccessibilityLabel(name: "Bell Bronze", locked: true, previewing: true),
                       "Bell Bronze, previewing")
    }
}
