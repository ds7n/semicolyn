// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import SemicolynKit

/// Phase 4e compact keybar: when a hardware keyboard is connected the bar shrinks
/// to the built-in widgets (Esc pill · Pad · Modifier · Tab), honoring each
/// fixed region's order and side, plus the "hide keybar with hardware keyboard" setting
/// (external-keyboard spec "Keybar behavior").
final class CompactKeybarTests: XCTestCase {
    // MARK: - compactKeybarSlots

    func testDefaultLayoutSplitsBuiltinsBySide() {
        let result = compactKeybarSlots(left: KeybarLayout.previousDefault.left, right: KeybarLayout.previousDefault.right)
        XCTAssertEqual(result.left, [.escPill, .modifier, .tab])
        XCTAssertEqual(result.right, [.pad])
    }

    func testPreservesUserOrderWithinEachSide() {
        let result = compactKeybarSlots(left: [.tab, .escPill], right: [.modifier, .pad])
        XCTAssertEqual(result.left, [.tab, .escPill])
        XCTAssertEqual(result.right, [.modifier, .pad])
    }

    func testDropsRemovedBuiltins() {
        let result = compactKeybarSlots(left: [.escPill], right: [.pad])
        XCTAssertEqual(result.left, [.escPill])
        XCTAssertEqual(result.right, [.pad])
    }

    func testExcludesNonBuiltinSlotsOnBothSides() {
        let result = compactKeybarSlots(left: [.escPill, .symbol("/")], right: [.fn, .pad])
        XCTAssertEqual(result.left, [.escPill])
        XCTAssertEqual(result.right, [.pad])
    }

    // MARK: - compactKeybarContent: F1 to F12 on a keyboard with no function row

    func testDefaultLayoutAddsFnToTheRightSideAheadOfPad() {
        let c = compactKeybarContent(layout: .previousDefault, fnEngaged: false)
        XCTAssertEqual(c.left, [.escPill, .modifier, .tab])
        XCTAssertEqual(c.right, [.fn, .pad])
        XCTAssertEqual(c.center, [])
    }

    func testEngagedFnShowsF1ToF12BetweenTheSides() {
        let c = compactKeybarContent(layout: .previousDefault, fnEngaged: true)
        XCTAssertEqual(c.center, (1...12).map { KeybarScrollItem.fkey($0) })
        XCTAssertEqual(c.center.count, 12)
        XCTAssertEqual(c.right, [.fn, .pad], "Fn stays so it can be toggled off")
    }

    func testFnFromTheLeftOrRightRegionAlsoCounts() {
        let left = KeybarLayout(left: [.escPill, .fn], middle: [], right: [.pad])
        XCTAssertEqual(compactKeybarContent(layout: left, fnEngaged: false).right, [.fn, .pad])
        let right = KeybarLayout(left: [.escPill], middle: [], right: [.pad, .fn])
        XCTAssertEqual(compactKeybarContent(layout: right, fnEngaged: false).right, [.fn, .pad])
    }

    /// A user who removed Fn from their bar gets no F-keys, engaged or not.
    func testNoFnOnTheBarMeansNoFnOnTheCompactBar() {
        let layout = KeybarLayout(left: [.escPill], middle: [.symbol("/")], right: [.pad])
        for engaged in [false, true] {
            let c = compactKeybarContent(layout: layout, fnEngaged: engaged)
            XCTAssertEqual(c.right, [.pad], "engaged=\(engaged)")
            XCTAssertEqual(c.center, [], "engaged=\(engaged)")
        }
    }

    func testCompactContentStillDropsOtherMiddleSlots() {
        let c = compactKeybarContent(layout: .previousDefault, fnEngaged: false)
        XCTAssertEqual(c.left, [.escPill, .modifier, .tab])
        XCTAssertEqual(c.right, [.fn, .pad])
    }

    // MARK: - hideKeybarWithHardwareKeyboard setting

    func testDefaultShowsKeybar() {
        XCTAssertFalse(KeybarSettings.default.hideKeybarWithHardwareKeyboard)
    }

    func testSettingRoundTrips() throws {
        var settings = KeybarSettings.default
        settings.hideKeybarWithHardwareKeyboard = true
        let data = try JSONEncoder().encode(settings)
        let decoded = try JSONDecoder().decode(KeybarSettings.self, from: data)
        XCTAssertTrue(decoded.hideKeybarWithHardwareKeyboard)
    }

    func testPreExistingBlobDefaultsToShown() throws {
        // A blob written before 4e has no key → keybar stays shown (false).
        let oldBlob = Data("""
        {"layout":{"locked":[{"kind":"escPill"},{"kind":"pad"}],"scroll":[]},
         "direction":"lockedLeft"}
        """.utf8)
        let decoded = try JSONDecoder().decode(KeybarSettings.self, from: oldBlob)
        XCTAssertFalse(decoded.hideKeybarWithHardwareKeyboard)
    }
}
