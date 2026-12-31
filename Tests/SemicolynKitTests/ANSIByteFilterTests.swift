// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import SemicolynKit

final class ANSIByteFilterTests: XCTestCase {
    func b(_ s: String) -> [UInt8] { Array(s.utf8) }

    func testStripsSequences() {
        var f = ANSIByteFilter()
        XCTAssertEqual(f.filter(b("a\u{1b}[1;32mb\u{1b}]0;title\u{07}c\u{1b}(Bd")), b("abcd"))
    }

    func testSequenceSplitAcrossChunks() {
        var f = ANSIByteFilter()
        XCTAssertEqual(f.filter(b("x\u{1b}[3")), b("x"))
        XCTAssertEqual(f.filter(b("1my")), b("y"))
    }

    func testUnterminatedOSCEndsAtNewline() {
        var f = ANSIByteFilter()
        XCTAssertEqual(f.filter([0x1b, UInt8(ascii: "]")] + Array(repeating: UInt8(ascii: "a"), count: 600) + b("\nz")), b("\nz"))
    }

    func testControlByteAbortsCSI() {
        var f = ANSIByteFilter()
        XCTAssertEqual(f.filter(b("\u{1b}[12\rok")), b("\rok"))
    }

    func testOSCEndsAtStringTerminator() {
        var f = ANSIByteFilter()
        XCTAssertEqual(f.filter(b("a\u{1b}]0;t\u{1b}\\b")), b("ab"))
    }

    func testDCSAndOtherStringSequencesEndAtBEL() {
        for intro in ["P", "X", "^", "_"] {
            var f = ANSIByteFilter()
            XCTAssertEqual(f.filter(b("a\u{1b}\(intro)payload\u{07}b")), b("ab"), "intro \(intro)")
        }
    }

    func testEscapeWithIntermediateAndFinal() {
        var f = ANSIByteFilter()
        // ESC ( B charset select, ESC = keypad mode (no intermediate), ESC # 8.
        XCTAssertEqual(f.filter(b("1\u{1b}(B2\u{1b}=3\u{1b}#84")), b("1234"))
    }

    func testEscapeSplitBetweenEscAndFinal() {
        var f = ANSIByteFilter()
        XCTAssertEqual(f.filter(b("a\u{1b}")), b("a"))
        XCTAssertEqual(f.filter(b("(Bb")), b("b"))
    }

    func testPlainAndUTF8BytesPassThrough() {
        var f = ANSIByteFilter()
        let input = b("héllo ❯ world\r\n")
        XCTAssertEqual(f.filter(input), input)
    }

    func testStateIsEquatableAndReturnsToGround() {
        var f = ANSIByteFilter()
        _ = f.filter(b("\u{1b}[1m"))
        XCTAssertEqual(f, ANSIByteFilter())
        _ = f.filter(b("\u{1b}["))
        XCTAssertNotEqual(f, ANSIByteFilter())
    }

    func testJumpMarkerReplacesOnlyCursorMoves() {
        var f = ANSIByteFilter()
        // Position, forward, column, row, repeat, restore cursor.
        XCTAssertEqual(f.filter(b("a\u{1b}[2;3Hb\u{1b}[Cc\u{1b}[7Gd\u{1b}[4de\u{1b}[3bf\u{1b}8g"),
                                jumpMarker: UInt8(ascii: "|")), b("a|b|c|d|e|f|g"))
        // Color, erase, cursor visibility, save cursor: the text stays contiguous.
        XCTAssertEqual(f.filter(b("a\u{1b}[1mb\u{1b}[Kc\u{1b}[?25ld\u{1b}[4Xe\u{1b}7f"),
                                jumpMarker: UInt8(ascii: "|")), b("abcdef"))
        // Without a marker nothing replaces a move.
        XCTAssertEqual(f.filter(b("a\u{1b}[2;3Hb")), b("ab"))
    }

    func testJumpMarkerForPrivateModesThatMoveTheCursor() {
        let bar = UInt8(ascii: "|")
        for mode in ["3", "6", "47", "1047", "1048", "1049", "25;1049", "1049;25"] {
            for final in ["h", "l"] {
                var f = ANSIByteFilter()
                XCTAssertEqual(f.filter(b("a\u{1b}[?\(mode)\(final)b"), jumpMarker: bar), b("a|b"), mode + final)
            }
        }
        // Visibility, bracketed paste, near misses, and the same number without `?`.
        for seq in ["?25l", "?25h", "?2004h", "?12l", "?104l", "?10490l", "?1;2004h", "6l", "4h"] {
            var f = ANSIByteFilter()
            XCTAssertEqual(f.filter(b("a\u{1b}[\(seq)b"), jumpMarker: bar), b("ab"), seq)
        }
    }

    func testPrivateModeSplitAcrossChunksStillMarksTheJump() {
        var f = ANSIByteFilter()
        XCTAssertEqual(f.filter(b("a\u{1b}[?10"), jumpMarker: UInt8(ascii: "|")), b("a"))
        XCTAssertEqual(f.filter(b("49lb"), jumpMarker: UInt8(ascii: "|")), b("|b"))
        XCTAssertEqual(f, ANSIByteFilter())
    }

    func testJumpMarkerForLineInsertDeleteAndScroll() {
        var f = ANSIByteFilter()
        XCTAssertEqual(f.filter(b("a\u{1b}[Lb\u{1b}[2Mc\u{1b}[Sd\u{1b}[Te"),
                                jumpMarker: UInt8(ascii: "|")), b("a|b|c|d|e"))
    }

    func testEmptyInput() {
        var f = ANSIByteFilter()
        XCTAssertEqual(f.filter([]), [])
    }

    func testESCInsideOpenStringStartsFreshSequence() {
        var f = ANSIByteFilter()
        XCTAssertEqual(f.filter(b("\u{1b}]x\u{1b}[31my")), b("y"))
        var g = ANSIByteFilter()
        XCTAssertEqual(g.filter(b("\u{1b}]0;t\u{1b}[31mPassword: ")), b("Password: "))
    }

    func testStringTerminatorsUnchanged() {
        var f = ANSIByteFilter()
        XCTAssertEqual(f.filter(b("\u{1b}]t\u{1b}\\a\u{1b}]t\u{07}b\u{1b}]t\nc")), b("ab\nc"))
    }
}
