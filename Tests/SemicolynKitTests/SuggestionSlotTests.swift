// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import SemicolynKit

final class SuggestionSlotTests: XCTestCase {
    func testSlotCountBoundary() {
        XCTAssertEqual(suggestionSlotCount(width: 359.9), 3)
        XCTAssertEqual(suggestionSlotCount(width: 360), 4)
        XCTAssertEqual(suggestionSlotCount(width: 360.1), 4)
        XCTAssertEqual(suggestionSlotCount(width: 300), 3)
        XCTAssertEqual(suggestionSlotCount(width: 1000), 4)
        XCTAssertEqual(suggestionSlotCount(width: 0), 3)
    }

    // MARK: - Flexible slot widths

    private func assertWidths(_ actual: [Double], _ expected: [Double],
                              file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(actual.count, expected.count, "count", file: file, line: line)
        for (a, e) in zip(actual, expected) {
            XCTAssertEqual(a, e, accuracy: 1e-6, "\(actual) vs \(expected)", file: file, line: line)
        }
    }

    /// Every word fits its equal share (the widest exactly at the share): equal slots.
    func testAllWordsFitKeepsEqualSlots() {
        assertWidths(suggestionSlotWidths(ideal: [60, 80, 100], count: 3, available: 300),
                     [100, 100, 100])
    }

    /// Just past the share: the long word takes its natural width and the leftover is
    /// shared equally, so it is not truncated.
    func testJustOverTheShareBorrowsFromNeighbours() {
        let left = (300 - 240.5) / 3
        assertWidths(suggestionSlotWidths(ideal: [60, 80, 100.5], count: 3, available: 300),
                     [60 + left, 80 + left, 100.5 + left])
    }

    /// A short word never drops below the 44 pt touch target while a long word borrows.
    func testShortWordsKeepTheTouchTargetFloor() {
        let left = (300.0 - 238) / 3
        assertWidths(suggestionSlotWidths(ideal: [20, 150, 30], count: 3, available: 300),
                     [44 + left, 150 + left, 44 + left])
    }

    /// The needs exceed the strip: the narrow word keeps its width, the two wide ones are
    /// capped at one common width, and the strip is exactly filled.
    func testOverflowCapsTheWidestAtOneWidth() {
        let widths = suggestionSlotWidths(ideal: [200, 150, 60], count: 3, available: 300)
        assertWidths(widths, [120, 120, 60])
        XCTAssertEqual(widths.reduce(0, +), 300, accuracy: 1e-9)
    }

    /// Empty slots need nothing, so a lone long word uses their room.
    func testEmptySlotsDonateTheirWidth() {
        let left = 50.0 / 3
        assertWidths(suggestionSlotWidths(ideal: [250], count: 3, available: 300),
                     [250 + left, left, left])
        assertWidths(suggestionSlotWidths(ideal: [400, 50], count: 3, available: 300),
                     [250, 50, 0])
    }

    /// On a strip too narrow for the floor, the floor shrinks to the equal share.
    func testFloorNeverExceedsTheShare() {
        assertWidths(suggestionSlotWidths(ideal: [10, 10, 100], count: 3, available: 120),
                     [40, 40, 40])
    }

    func testFourSlotsSumToTheStripInEveryBranch() {
        for ideal in [[50.0, 60, 70, 80], [50, 60, 70, 140], [300, 200, 100, 90], [10]] {
            let widths = suggestionSlotWidths(ideal: ideal, count: 4, available: 400)
            XCTAssertEqual(widths.count, 4, "\(ideal)")
            XCTAssertEqual(widths.reduce(0, +), 400, accuracy: 1e-9, "\(ideal)")
        }
    }

    func testGarbageInputIsDefensive() {
        assertWidths(suggestionSlotWidths(ideal: [10], count: 3, available: 0), [0, 0, 0])
        assertWidths(suggestionSlotWidths(ideal: [10], count: 3, available: .nan), [0, 0, 0])
        XCTAssertEqual(suggestionSlotWidths(ideal: [], count: 0, available: 300), [])
        // More words than slots: the count rises to the words.
        assertWidths(suggestionSlotWidths(ideal: [10, 10, 10], count: 2, available: 300),
                     [100, 100, 100])
        // Non-finite ideals count as 0, so they take the floor.
        let left = (300.0 - 238) / 3
        assertWidths(suggestionSlotWidths(ideal: [.nan, 150, .infinity], count: 3, available: 300),
                     [44 + left, 150 + left, 44 + left])
    }

    func testStaleTapIgnored() {
        // Slot 1 now holds a different word than the one pressed.
        XCTAssertNil(acceptedSuggestionIndex(pressed: "grep", index: 1, current: ["git", "make"]))
        // Same word still in the touched slot.
        XCTAssertEqual(acceptedSuggestionIndex(pressed: "make", index: 1, current: ["git", "make"]), 1)
        // Slot vanished (index out of range), and an empty list.
        XCTAssertNil(acceptedSuggestionIndex(pressed: "git", index: 3, current: ["git"]))
        XCTAssertNil(acceptedSuggestionIndex(pressed: "git", index: 0, current: []))
    }
}
