// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import SemicolynKit

/// Modifier key behaviours (One-shot, Toggle, Hold), the user-added modifier key slot,
/// the ⌃ key's behaviour setting, and "Build it" saving.
final class ModifierKeyTests: XCTestCase {
    private final class Spy {
        var sent: [[UInt8]] = []
        func send(_ b: [UInt8]) { sent.append(b) }
    }

    private func make() -> (KeybarInputRouter, Spy) {
        let spy = Spy()
        return (KeybarInputRouter(applicationCursorKeys: { false }, send: spy.send), spy)
    }

    private let ctrl = KeyModifiers(control: true)
    private let ctrlShift = KeyModifiers(control: true, shift: true)

    // MARK: Router behaviours

    func testOneShotAppliesToTheNextKeyOnly() {
        let (r, spy) = make()
        r.tapModifierKey(ctrl, behavior: .oneShot)
        r.keyboardInput([0x61])
        r.keyboardInput([0x61])
        XCTAssertEqual(spy.sent, [[0x01], [0x61]])
    }

    func testOneShotTappedTwiceDisarms() {
        let (r, spy) = make()
        r.tapModifierKey(ctrl, behavior: .oneShot)
        r.tapModifierKey(ctrl, behavior: .oneShot)
        r.keyboardInput([0x61])
        XCTAssertEqual(spy.sent, [[0x61]])
    }

    func testToggleStaysOnAcrossKeysUntilTappedAgain() {
        let (r, spy) = make()
        r.tapModifierKey(ctrl, behavior: .toggle)
        r.keyboardInput([0x61])
        r.keyboardInput([0x62])
        r.tapModifierKey(ctrl, behavior: .toggle)
        r.keyboardInput([0x61])
        XCTAssertEqual(spy.sent, [[0x01], [0x02], [0x61]])
    }

    func testToggleAppliesToKeybarKeysToo() {
        let (r, spy) = make()
        r.tapModifierKey(ctrl, behavior: .toggle)
        r.tapSymbol("a")
        r.tapSymbol("b")
        XCTAssertEqual(spy.sent, [[0x01], [0x02]])
    }

    func testHoldAppliesOnlyWhileDown() {
        let (r, spy) = make()
        r.holdModifiers(ctrl, down: true)
        r.keyboardInput([0x61])
        r.keyboardInput([0x62])
        r.holdModifiers(ctrl, down: false)
        r.keyboardInput([0x61])
        XCTAssertEqual(spy.sent, [[0x01], [0x02], [0x61]])
    }

    func testHoldKeyTapDoesNothing() {
        let (r, spy) = make()
        r.tapModifierKey(ctrl, behavior: .hold)
        r.keyboardInput([0x61])
        XCTAssertEqual(spy.sent, [[0x61]])
        XCTAssertFalse(r.modifiers.hasArmedModifier)
    }

    func testToggleAltSendsEscPrefix() {
        let (r, spy) = make()
        r.tapModifierKey(KeyModifiers(option: true), behavior: .toggle)
        r.keyboardInput([0x78])
        r.keyboardInput([0x78])
        XCTAssertEqual(spy.sent, [[0x1b, 0x78], [0x1b, 0x78]])
    }

    // MARK: State

    func testToggleOffOnlyWhenAllItsModifiersAreOn() {
        var s = ModifierState()
        s.toggleLatch(KeyModifiers(control: true))
        s.toggleLatch(ctrlShift)            // Shift was off: turns both on
        XCTAssertEqual(s.toggled, ctrlShift)
        s.toggleLatch(ctrlShift)            // both on: turns both off
        XCTAssertEqual(s.toggled, KeyModifiers())
    }

    func testConsumeKeepsToggledAndHeld() {
        var s = ModifierState()
        s.tapCtrl()
        s.toggleLatch(KeyModifiers(option: true))
        s.setHeld(KeyModifiers(shift: true), down: true)
        s.consumeAfterKeystroke()
        XCTAssertEqual(s.current(), KeyModifiers(option: true, shift: true))
        XCTAssertEqual(s.oneShot, KeyModifiers())
    }

    func testCurrentIsTheUnionOfAllThree() {
        var s = ModifierState()
        XCTAssertFalse(s.hasArmedModifier)
        s.toggleAlt()
        s.toggleLatch(ctrl)
        XCTAssertEqual(s.current(), KeyModifiers(control: true, option: true))
        XCTAssertTrue(s.hasArmedModifier)
    }

    // MARK: Slot coding

    func testModifierKeySlotRoundTrips() throws {
        for behavior in ModifierBehavior.allCases {
            let slot = KeybarSlot.modifierKey(ModifierKeySpec(modifiers: ctrlShift, behavior: behavior))
            let data = try JSONEncoder().encode(slot)
            XCTAssertEqual(try JSONDecoder().decode(KeybarSlot.self, from: data), slot)
        }
    }

    func testModifierKeySlotWireForm() throws {
        let slot = KeybarSlot.modifierKey(ModifierKeySpec(modifiers: ctrl, behavior: .toggle))
        let json = try XCTUnwrap(String(data: JSONEncoder().encode(slot), encoding: .utf8))
        XCTAssertTrue(json.contains("\"kind\":\"modifierKey\""), json)
        XCTAssertTrue(json.contains("\"value\":\"ctrl\""), json)
        XCTAssertTrue(json.contains("\"behavior\":\"toggle\""), json)
    }

    func testModifierKeySlotWithNoModifiersFailsToDecode() {
        let bad = Data(#"{"kind":"modifierKey","value":"","behavior":"toggle"}"#.utf8)
        XCTAssertThrowsError(try JSONDecoder().decode(KeybarSlot.self, from: bad)) { error in
            guard case DecodingError.dataCorrupted = error else { return XCTFail("\(error)") }
        }
    }

    func testModifierKeySlotWithUnknownTokenFailsToDecode() {
        let bad = Data(#"{"kind":"modifierKey","value":"ctrl+meta","behavior":"hold"}"#.utf8)
        XCTAssertThrowsError(try JSONDecoder().decode(KeybarSlot.self, from: bad)) { error in
            guard case DecodingError.dataCorrupted = error else { return XCTFail("\(error)") }
        }
    }

    // MARK: Settings

    func testCtrlBehaviorDefaultsToOneShotForOldSettings() throws {
        var old = KeybarSettings()
        old.ctrlBehavior = .toggle
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(old)) as? [String: Any])
        json.removeValue(forKey: "ctrlBehavior")
        let decoded = try JSONDecoder().decode(KeybarSettings.self,
                                               from: JSONSerialization.data(withJSONObject: json))
        XCTAssertEqual(decoded.ctrlBehavior, .oneShot)
    }

    func testCtrlBehaviorRoundTrips() throws {
        var s = KeybarSettings()
        s.ctrlBehavior = .hold
        let decoded = try JSONDecoder().decode(KeybarSettings.self, from: JSONEncoder().encode(s))
        XCTAssertEqual(decoded.ctrlBehavior, .hold)
    }

    func testResetReturnsCtrlBehaviorToOneShot() {
        var s = KeybarSettings()
        s.ctrlBehavior = .toggle
        XCTAssertEqual(s.resettingKeepingLibrary().ctrlBehavior, .oneShot)
    }

    func testCtrlRowDetailFollowsBehavior() {
        var s = KeybarSettings()
        XCTAssertEqual(keybarEditorDetail(for: .modifier, settings: s),
                       "Tap: Ctrl. Swipe up: Alt. Swipe down: Shift.")
        s.ctrlBehavior = .toggle
        XCTAssertEqual(keybarEditorDetail(for: .modifier, settings: s),
                       "Tap: Ctrl on or off. Swipe up: Alt. Swipe down: Shift.")
        s.ctrlBehavior = .hold
        XCTAssertEqual(keybarEditorDetail(for: .modifier, settings: s),
                       "Hold: Ctrl. Swipe up: Alt. Swipe down: Shift.")
    }

    func testModifierKeyEditorText() {
        let slot = KeybarSlot.modifierKey(ModifierKeySpec(modifiers: ctrlShift, behavior: .toggle))
        XCTAssertEqual(keybarEditorTitle(for: slot, library: .empty), "Modifier key ⌃⇧ (Ctrl+Shift)")
        XCTAssertEqual(keybarEditorDetail(for: slot, settings: KeybarSettings()),
                       "Toggle: Tap to turn on for every key until you tap it again.")
    }

    // MARK: Layout

    func testModifierKeyMovesToAnyRegionAndCanBeRemoved() throws {
        let slot = KeybarSlot.modifierKey(ModifierKeySpec(modifiers: ctrl, behavior: .toggle))
        XCTAssertTrue(KeybarLayout.isRemovable(slot))
        let layout = KeybarLayout.default.appending(slot, to: .middle)
        XCTAssertEqual(try XCTUnwrap(layout.moving(slot, to: .left)).left.last, slot)
        XCTAssertEqual(try XCTUnwrap(layout.moving(slot, to: .right)).right.last, slot)
        XCTAssertNil(try XCTUnwrap(layout.removing(slot)).region(of: slot))
    }

    func testReplacingKeepsThePosition() throws {
        let a = KeybarSlot.modifierKey(ModifierKeySpec(modifiers: ctrl, behavior: .toggle))
        let b = KeybarSlot.modifierKey(ModifierKeySpec(modifiers: ctrl, behavior: .hold))
        let layout = KeybarLayout(left: [.escPill, a, .tab], middle: [], right: [.pad])
        XCTAssertEqual(try XCTUnwrap(layout.replacing(a, with: b)).left, [.escPill, b, .tab])
    }

    func testReplacingRefusesADuplicateOrAMissingKey() {
        let a = KeybarSlot.modifierKey(ModifierKeySpec(modifiers: ctrl, behavior: .toggle))
        let b = KeybarSlot.modifierKey(ModifierKeySpec(modifiers: ctrl, behavior: .hold))
        let both = KeybarLayout(left: [.escPill, a, b], middle: [], right: [.pad])
        XCTAssertNil(both.replacing(a, with: b))
        XCTAssertNil(KeybarLayout.default.replacing(a, with: b))
    }

    // MARK: Build it

    func testBuildBodyIncludesTypedTextNotYetAdded() {
        let body = macroBuildBody(recorded: [], pendingText: "a", pendingModifiers: ctrl)
        XCTAssertEqual(body, [MacroEvent(key: .char("a"), modifiers: ctrl)])
    }

    func testBuildBodyAppendsAfterRecordedSteps() {
        let recorded = [MacroEvent(key: .enter)]
        XCTAssertEqual(macroBuildBody(recorded: recorded, pendingText: "ls", pendingModifiers: KeyModifiers()),
                       recorded + [MacroEvent(key: .char("l")), MacroEvent(key: .char("s"))])
    }

    func testBuildBodyRefusesAnArmedModifierWithNoKey() {
        XCTAssertNil(macroBuildBody(recorded: [MacroEvent(key: .enter)], pendingText: "", pendingModifiers: ctrl))
    }

    func testBuildBodyRefusesAModifierTheTextCannotTake() {
        // Ctrl has no form for "1", so it would stay armed and be lost.
        XCTAssertNil(macroBuildBody(recorded: [], pendingText: "1", pendingModifiers: ctrl))
    }

    func testBuildBodyWithNothingPendingIsTheRecording() {
        let recorded = [MacroEvent(key: .char("a"), modifiers: ctrl)]
        XCTAssertEqual(macroBuildBody(recorded: recorded, pendingText: "", pendingModifiers: KeyModifiers()), recorded)
    }
}
