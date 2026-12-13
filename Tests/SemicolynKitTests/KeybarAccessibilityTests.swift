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

    func testEveryDefaultKeybarSymbolHasAName() {
        let defaults = ["-", "|", "/", "$", "\"", ".", ":", "'", "`", "=", "*", "[", "<", "_", ">", ";",
                        "\\", "(", ")", "{", "}", "~", "+", "^", "]"]
        for s in defaults {
            XCTAssertNotEqual(spokenSymbolName(s), s, "no spoken name for \(s)")
        }
    }

    func testSecondaryNames() {
        XCTAssertEqual(spokenName(for: .literal("_")), "underscore")
        XCTAssertEqual(spokenName(for: .key(.tab, KeyModifiers(shift: true))), "Shift Tab")
        XCTAssertEqual(spokenName(for: .key(.arrow(.left), KeyModifiers())), "left arrow")
        XCTAssertEqual(spokenName(for: .key(.char("c"), KeyModifiers(control: true))), "Control c")
        XCTAssertEqual(spokenName(for: .key(.function(5), KeyModifiers(control: true, option: true, shift: true))),
                       "Control Option Shift F5")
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
        XCTAssertEqual(actions.count, 5)
        XCTAssertEqual(PadAccessibilityAction.paneMenu.name, "Pane menu")
    }

    func testEscTextIsFixed() {
        XCTAssertEqual(escKeyAccessibilityLabel, "Escape")
        XCTAssertEqual(escKeySettingsActionName, "Settings and session menu")
        XCTAssertEqual(escKeyAccessibilityHint, "Swipe up or down for settings and the session menu.")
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
