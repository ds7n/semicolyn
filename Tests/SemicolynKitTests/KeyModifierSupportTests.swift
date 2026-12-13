// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import SemicolynKit

final class KeyModifierSupportTests: XCTestCase {
    private let all = KeyModifiers(control: true, option: true, shift: true)

    func testKeysWithNoModifierForm() {
        let none = KeyModifiers()
        for key in [KeyInput.escape, .enter, .backspace, .arrow(.up), .arrow(.left), .function(1), .function(12)] {
            XCTAssertEqual(modifiersSupported(for: key), none, "\(key)")
        }
    }

    func testTabSupportsShiftOnly() {
        XCTAssertEqual(modifiersSupported(for: .tab), KeyModifiers(shift: true))
    }

    func testLetterSupportsEverything() {
        XCTAssertEqual(modifiersSupported(for: .char("r")), all)
    }

    func testDigitHasNoControlOrShiftForm() {
        XCTAssertEqual(modifiersSupported(for: .char("5")), KeyModifiers(option: true))
    }

    func testPunctuationWithControlFormButNoCase() {
        XCTAssertEqual(modifiersSupported(for: .char("[")), KeyModifiers(control: true, option: true))
    }

    func testEszettHasNoSingleCharacterUpperCase() {
        XCTAssertEqual(modifiersSupported(for: .char("ß")), KeyModifiers(option: true))
    }

    /// The rule is exactly what `encodeKey` honours: a supported modifier changes the bytes,
    /// an unsupported one never does.
    func testRuleMatchesWhatEncodeKeyDoes() {
        let keys: [KeyInput] = [.escape, .enter, .backspace, .tab, .arrow(.down), .function(5),
                                .char("a"), .char("A"), .char("5"), .char("["), .char("ß"), .char(" ")]
        for key in keys {
            let supported = modifiersSupported(for: key)
            let base = encodeKey(key, modifiers: KeyModifiers(), applicationCursorKeys: false)
            for (name, single, flag) in [("control", KeyModifiers(control: true), supported.control),
                                         ("option", KeyModifiers(option: true), supported.option),
                                         ("shift", KeyModifiers(shift: true), supported.shift)] {
                let changed = encodeKey(key, modifiers: single, applicationCursorKeys: false) != base
                XCTAssertEqual(changed, flag, "\(name) on \(key)")
            }
        }
    }

    func testApplyKeepsUnsupportedArmed() {
        let r = applyModifiers(all, to: .arrow(.up))
        XCTAssertEqual(r.applied, KeyModifiers())
        XCTAssertEqual(r.kept, all)
    }

    func testApplyConsumesSupported() {
        let r = applyModifiers(KeyModifiers(shift: true), to: .tab)
        XCTAssertEqual(r.applied, KeyModifiers(shift: true))
        XCTAssertEqual(r.kept, KeyModifiers())
    }

    func testApplyDropsShiftWhenControlApplies() {
        let r = applyModifiers(KeyModifiers(control: true, shift: true), to: .char("c"))
        XCTAssertEqual(r.applied, KeyModifiers(control: true))
        XCTAssertEqual(r.kept, KeyModifiers(shift: true))
    }

    func testShiftEszettIsUnchangedNotTrapped() {
        XCTAssertEqual(encodeKey(.char("ß"), modifiers: KeyModifiers(shift: true), applicationCursorKeys: false),
                       Array("ß".utf8))
        XCTAssertEqual(encodeKey(.char("a"), modifiers: KeyModifiers(shift: true), applicationCursorKeys: false),
                       Array("A".utf8))
    }
}
