// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import SemicolynKit

final class ModifierStateTests: XCTestCase {
    func testTapArmsCtrlOneShotThenClearsOnConsume() {
        var m = ModifierState()
        m.tapCtrl()
        XCTAssertEqual(m.ctrl, .armed)
        XCTAssertEqual(m.current(), KeyModifiers(control: true))
        m.consumeAfterKeystroke()
        XCTAssertEqual(m.ctrl, .off)               // one-shot cleared
        XCTAssertEqual(m.current(), KeyModifiers())
    }

    func testTapWhileArmedTogglesOff() {
        var m = ModifierState()
        m.tapCtrl(); m.tapCtrl()
        XCTAssertEqual(m.ctrl, .off)
    }

    func testAltAndShiftAreOneShotNoLock() {
        var m = ModifierState()
        m.toggleAlt()
        XCTAssertEqual(m.current(), KeyModifiers(option: true))
        m.consumeAfterKeystroke()
        XCTAssertFalse(m.current().option)         // cleared
        m.toggleShift()
        XCTAssertEqual(m.current(), KeyModifiers(shift: true))
        m.consumeAfterKeystroke()
        XCTAssertFalse(m.current().shift)
    }

    func testCombinedCtrlPlusAltBothOneShotClearOnConsume() {
        var m = ModifierState()
        m.tapCtrl(); m.toggleAlt()
        XCTAssertEqual(m.current(), KeyModifiers(control: true, option: true))
        m.consumeAfterKeystroke()
        XCTAssertEqual(m.current(), KeyModifiers())  // both one-shot: cleared together
    }

    // A repeat flick disarms, for each of Alt and Shift; the other modifier is untouched.
    func testRepeatFlickDisarmsAltAndShift() {
        var m = ModifierState()
        m.toggleAlt()
        XCTAssertTrue(m.altArmed)
        m.toggleAlt()
        XCTAssertFalse(m.altArmed)
        XCTAssertFalse(m.hasArmedModifier)
        m.toggleShift(); m.toggleAlt()
        m.toggleShift()
        XCTAssertEqual(m.current(), KeyModifiers(option: true))
        XCTAssertTrue(m.shiftArmed == false && m.altArmed)
    }

    // Disarmed by a repeat flick, a later flick arms again (no stuck state).
    func testToggleThreeTimesIsArmed() {
        var m = ModifierState()
        m.toggleShift(); m.toggleShift(); m.toggleShift()
        XCTAssertEqual(m.current(), KeyModifiers(shift: true))
    }
}
