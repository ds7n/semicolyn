// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import SemicolynKit

final class CopyIndentTests: XCTestCase {
    func testClaudeCodeReplyLosesTwoSpaceIndent() {
        let copied = "cd ~/proj\n  git status\n  git log -1"
        XCTAssertEqual(trimContinuationIndent(copied), "cd ~/proj\ngit status\ngit log -1")
    }

    func testFirstLineIsNeverTouched() {
        XCTAssertEqual(trimContinuationIndent("  echo hi\n  echo there"), "  echo hi\necho there")
    }

    func testSingleLineUnchanged() {
        XCTAssertEqual(trimContinuationIndent("  ls -la"), "  ls -la")
    }

    // Boundary: one space (min - 1) and three spaces (max + 1) stay as they are.
    func testOneSpaceIndentKept() {
        XCTAssertEqual(trimContinuationIndent("a\n b"), "a\n b")
    }

    func testThreeSpaceIndentKept() {
        XCTAssertEqual(trimContinuationIndent("a\n   b"), "a\n   b")
    }

    func testFourSpaceCodeIndentKept() {
        let code = "if true; then\n    echo yes\nfi"
        XCTAssertEqual(trimContinuationIndent(code), code)
    }

    func testMixedLinesOnlyExactTwoTrimmed() {
        let copied = "for f in *; do\n      echo \"$f\"\n  done\n x"
        XCTAssertEqual(trimContinuationIndent(copied), "for f in *; do\n      echo \"$f\"\ndone\n x")
    }

    func testTabAfterTwoSpacesCountsAsNonSpace() {
        XCTAssertEqual(trimContinuationIndent("a\n  \tb"), "a\n\tb")
    }

    func testTrailingTwoSpacesWithNothingAfterKept() {
        XCTAssertEqual(trimContinuationIndent("a\n  "), "a\n  ")
    }

    func testBlankLinesBetweenParagraphsPreserved() {
        XCTAssertEqual(trimContinuationIndent("one\n\n  two"), "one\n\ntwo")
    }

    func testAlreadyCleanTextUnchanged() {
        let clean = "git add -A\ngit commit -m x\n"
        XCTAssertEqual(trimContinuationIndent(clean), clean)
    }

    func testNonASCIIContentSurvives() {
        XCTAssertEqual(trimContinuationIndent("⏺ héllo\n  wörld 👋"), "⏺ héllo\nwörld 👋")
    }

    func testEmptyString() {
        XCTAssertEqual(trimContinuationIndent(""), "")
    }
}
