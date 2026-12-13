// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import SemicolynKit

/// Gesture-key hints (KEYBAR-10), the flick bubble's room with the strip hidden
/// (KEYBAR-15) and the strip's eraser width (KEYBAR-6).
final class KeybarHintAndStripTests: XCTestCase {
    // MARK: - gestureKeyHint

    func testHintIsTheUppercasedInitialOfTheLabel() {
        XCTAssertEqual(gestureKeyHint(label: "deploy", fallback: "˄"), "D")
        XCTAssertEqual(gestureKeyHint(label: "Git status", fallback: "˄"), "G")
    }

    func testHintSkipsLeadingSpaces() {
        XCTAssertEqual(gestureKeyHint(label: "  ls", fallback: "˅"), "L")
    }

    func testHintFallsBackWhenThereIsNoLabel() {
        XCTAssertEqual(gestureKeyHint(label: nil, fallback: "˄"), "˄")
        XCTAssertEqual(gestureKeyHint(label: "", fallback: "˅"), "˅")
        XCTAssertEqual(gestureKeyHint(label: "   ", fallback: "˅"), "˅")
    }

    func testHintKeepsAWholeEmojiCluster() {
        XCTAssertEqual(gestureKeyHint(label: "🚀 go", fallback: "˄"), "🚀")
    }

    // MARK: - flickBubbleHeight

    /// Strip shown: the bubble is capped to the room above the key (the old behaviour).
    func testBubbleIsCappedToTheRoomAboveWhenTheStripIsShown() {
        XCTAssertEqual(flickBubbleHeight(keyHeight: 31, keyTop: 36, stripShown: true), 36)
        XCTAssertEqual(flickBubbleHeight(keyHeight: 31, keyTop: 100, stripShown: true), 43)
        XCTAssertEqual(flickBubbleHeight(keyHeight: 31, keyTop: 43, stripShown: true), 43, "boundary: exactly fits")
        XCTAssertEqual(flickBubbleHeight(keyHeight: 31, keyTop: 0, stripShown: true), 0)
    }

    /// Strip hidden: no room above the bar, but the bubble still draws at full size
    /// (over the terminal's edge): never collapsing to nothing.
    func testBubbleKeepsFullSizeWhenTheStripIsHidden() {
        XCTAssertEqual(flickBubbleHeight(keyHeight: 31, keyTop: 0, stripShown: false), 43)
        XCTAssertEqual(flickBubbleHeight(keyHeight: 40, keyTop: 2, stripShown: false), 52)
    }

    // MARK: - eraser width (KEYBAR-6)

    func testEraserIsAFullTouchTarget() {
        XCTAssertEqual(PredictorStripLayout.eraserWidth, 44)
    }

    func testSlotWidthReservesTheEraserOnlyWhileShown() {
        XCTAssertEqual(PredictorStripLayout.slotWidth(stripWidth: 400, eraserShown: true), 348)
        XCTAssertEqual(PredictorStripLayout.slotWidth(stripWidth: 400, eraserShown: false), 392)
    }

    /// Slot counts on real iPhone widths stay as they were: 3 on 393 and 402, 4 on 414, 430.
    func testSlotCountOnCommonIPhoneWidths() {
        func count(_ width: Double) -> Int {
            suggestionSlotCount(width: PredictorStripLayout.slotWidth(stripWidth: width, eraserShown: true))
        }
        XCTAssertEqual(count(375), 3)
        XCTAssertEqual(count(393), 3)
        XCTAssertEqual(count(402), 3)
        XCTAssertEqual(count(414), 4)
        XCTAssertEqual(count(430), 4)
        XCTAssertEqual(count(411.9), 3)
        XCTAssertEqual(count(412), 4)
    }
}
