// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import SemicolynKit

final class FontSizeReadoutTests: XCTestCase {
    func testWholeSizeAndGrid() {
        XCTAssertEqual(fontSizeReadout(points: 14, cols: 80, rows: 24), "14 pt · 80×24")
    }

    // A live pinch is fractional; the pill shows the whole point the pinch would commit.
    func testFractionalSizeShowsTheCommittedWholePoint() {
        XCTAssertEqual(fontSizeReadout(points: 13.4, cols: 90, rows: 30), "13 pt · 90×30")
        XCTAssertEqual(fontSizeReadout(points: 13.6, cols: 90, rows: 30), "14 pt · 90×30")
    }

    // BVA: the saved size is clamped to 7...24, so the pill never promises an unsavable size.
    func testSizeIsClampedToTheSettingsRange() {
        XCTAssertEqual(fontSizeReadout(points: 6.4, cols: 10, rows: 5), "7 pt · 10×5")
        XCTAssertEqual(fontSizeReadout(points: 7, cols: 10, rows: 5), "7 pt · 10×5")
        XCTAssertEqual(fontSizeReadout(points: 24, cols: 10, rows: 5), "24 pt · 10×5")
        XCTAssertEqual(fontSizeReadout(points: 40, cols: 10, rows: 5), "24 pt · 10×5")
    }

    func testNegativeGridClampsToZero() {
        XCTAssertEqual(fontSizeReadout(points: 12, cols: -1, rows: -3), "12 pt · 0×0")
    }
}
