// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import SemicolynKit

/// Settings → Keybar as one list: dragging a key past a region title moves it there.
final class KeybarEditorRowsTests: XCTestCase {
    // Rows: 0 title L, 1 esc, 2 tab, 3 add L, 4 title M, 5 "-", 6 "|", 7 add M,
    //       8 title R, 9 pad, 10 modifier, 11 add R
    private let layout = KeybarLayout(left: [.escPill, .tab],
                                      middle: [.symbol("-"), .symbol("|")],
                                      right: [.pad, .modifier])

    func testRowsListEachRegionsTitleKeysAndAdd() {
        XCTAssertEqual(layout.editorRows, [
            .title(.left), .key(.escPill, .left), .key(.tab, .left), .add(.left),
            .title(.middle), .key(.symbol("-"), .middle), .key(.symbol("|"), .middle), .add(.middle),
            .title(.right), .key(.pad, .right), .key(.modifier, .right), .add(.right),
        ])
    }

    func testOnlyKeysAreMovable() {
        XCTAssertTrue(KeybarEditorRow.key(.tab, .left).isMovable)
        XCTAssertFalse(KeybarEditorRow.title(.left).isMovable)
        XCTAssertFalse(KeybarEditorRow.add(.left).isMovable)
    }

    func testDraggingAMiddleKeyBelowTheRightTitleMovesItRight() throws {
        let moved = try XCTUnwrap(layout.movingEditorRows(fromOffsets: [5], toOffset: 9))
        XCTAssertEqual(moved, KeybarLayout(left: [.escPill, .tab], middle: [.symbol("|")],
                                           right: [.symbol("-"), .pad, .modifier]))
    }

    func testDraggingTheModifierUpIntoTheLeftRegion() throws {
        let moved = try XCTUnwrap(layout.movingEditorRows(fromOffsets: [10], toOffset: 1))
        XCTAssertEqual(moved, KeybarLayout(left: [.modifier, .escPill, .tab],
                                           middle: [.symbol("-"), .symbol("|")], right: [.pad]))
    }

    func testDroppingJustAboveATitleStaysInTheRegionAbove() throws {
        // Tab dropped at index 4 (before the middle title): still left, after its Add row.
        let moved = try XCTUnwrap(layout.movingEditorRows(fromOffsets: [2], toOffset: 4))
        XCTAssertEqual(moved, layout)
    }

    func testReorderWithinARegion() throws {
        let moved = try XCTUnwrap(layout.movingEditorRows(fromOffsets: [6], toOffset: 5))
        XCTAssertEqual(moved.middle, [.symbol("|"), .symbol("-")])
    }

    func testEscIntoTheMiddleIsRefused() {
        XCTAssertNil(layout.movingEditorRows(fromOffsets: [1], toOffset: 5))
    }

    func testPadIntoTheMiddleIsRefused() {
        XCTAssertNil(layout.movingEditorRows(fromOffsets: [9], toOffset: 6))
    }

    func testAKeyAboveTheFirstTitleIsRefused() {
        XCTAssertNil(layout.movingEditorRows(fromOffsets: [2], toOffset: 0))
    }

    func testMovingATitleOrAddRowIsRefused() {
        XCTAssertNil(layout.movingEditorRows(fromOffsets: [4], toOffset: 0))
        XCTAssertNil(layout.movingEditorRows(fromOffsets: [3], toOffset: 9))
    }

    func testOutOfRangeSourceIsRefused() {
        XCTAssertNil(layout.movingEditorRows(fromOffsets: [99], toOffset: 0))
    }
}
