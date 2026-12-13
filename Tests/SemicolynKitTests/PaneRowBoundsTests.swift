// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import SemicolynKit

final class PaneRowBoundsTests: XCTestCase {
    /// "ab|cd" style rows: one String per column.
    private func row(_ s: String) -> [String] { s.map { String($0) } }
    private let bar = "\u{2502}"

    func testNoBorderSelectsTheWholeRow() {
        XCTAssertEqual(paneRowBounds(cells: row("abcdef"), col: 2).start, 0)
        XCTAssertEqual(paneRowBounds(cells: row("abcdef"), col: 2).end, 5)
    }

    func testTouchLeftOfTheBorderClampsToTheLeftPane() {
        let b = paneRowBounds(cells: row("ab\(bar)cd"), col: 1)
        XCTAssertEqual(b.start, 0)
        XCTAssertEqual(b.end, 1)
    }

    func testTouchRightOfTheBorderClampsToTheRightPane() {
        let b = paneRowBounds(cells: row("ab\(bar)cd"), col: 3)
        XCTAssertEqual(b.start, 3)
        XCTAssertEqual(b.end, 4)
    }

    func testMiddlePaneBetweenTwoBorders() {
        let b = paneRowBounds(cells: row("a\(bar)bc\(bar)d"), col: 2)
        XCTAssertEqual(b.start, 2)
        XCTAssertEqual(b.end, 3)
    }

    func testCellsNextToTheBorderBoundary() {
        // cols: a0 b1 |2 c3 d4. Col 1 is the last of the left pane, col 3 the first of the right.
        XCTAssertEqual(paneRowBounds(cells: row("ab\(bar)cd"), col: 1).end, 1)
        XCTAssertEqual(paneRowBounds(cells: row("ab\(bar)cd"), col: 3).start, 3)
    }

    func testTouchOnTheBorderSelectsOnlyThatCell() {
        let b = paneRowBounds(cells: row("ab\(bar)cd"), col: 2)
        XCTAssertEqual(b.start, 2)
        XCTAssertEqual(b.end, 2)
    }

    func testNearestBorderWinsWhenSeveralLieOnOneSide() {
        let b = paneRowBounds(cells: row("a\(bar)b\(bar)cd"), col: 4)
        XCTAssertEqual(b.start, 4)
        XCTAssertEqual(b.end, 5)
    }

    func testColumnPastTheRowIsClampedAndEmptyRowIsSafe() {
        let b = paneRowBounds(cells: row("ab\(bar)cd"), col: 99)
        XCTAssertEqual(b.start, 3)
        XCTAssertEqual(b.end, 4)
        let e = paneRowBounds(cells: [], col: 3)
        XCTAssertEqual(e.start, 3)
        XCTAssertEqual(e.end, 3)
    }

    func testOtherBoxGlyphsAreNotBorders() {
        // Horizontal rule and ASCII pipe are not tmux's vertical border.
        XCTAssertEqual(paneRowBounds(cells: row("ab\u{2500}cd"), col: 4).start, 0)
        XCTAssertEqual(paneRowBounds(cells: row("ab|cd"), col: 4).start, 0)
    }

    // Borders at the first and last columns (a pane of width 0 beside the grid edge).
    func testBorderAtColumnZero() {
        let r = row("\(bar)abc")
        XCTAssertEqual(paneRowBounds(cells: r, col: 2).start, 1)
        XCTAssertEqual(paneRowBounds(cells: r, col: 2).end, 3)
        XCTAssertEqual(paneRowBounds(cells: r, col: 0).start, 0)
        XCTAssertEqual(paneRowBounds(cells: r, col: 0).end, 0)
    }

    func testBorderAtLastColumn() {
        let r = row("abc\(bar)")
        XCTAssertEqual(paneRowBounds(cells: r, col: 1).start, 0)
        XCTAssertEqual(paneRowBounds(cells: r, col: 1).end, 2)
        XCTAssertEqual(paneRowBounds(cells: r, col: 3).start, 3)
        XCTAssertEqual(paneRowBounds(cells: r, col: 3).end, 3)
    }
}
