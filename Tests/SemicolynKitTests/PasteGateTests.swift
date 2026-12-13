// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import SemicolynKit

/// The predictor's L3 paste gate (never learn pasted text) must hold whether or not the
/// pasted bytes carry bracketed-paste markers: the App drives the gate itself through
/// `observePaste`, so a program with mode 2004 off (no markers) is still protected.
/// Security tier: both paths, multi-line, split words, and a typed word after the paste.
final class PasteGateTests: XCTestCase {
    private func typed(_ s: String) -> [UInt8] { Array(s.utf8) }

    /// The bytes the App would send for `text` with bracketed paste mode on or off.
    private func pasteBytes(_ text: String, bracketed: Bool) -> [UInt8] {
        bracketedPasteBytes(text, bracketed: bracketed)
    }

    // MARK: unbracketed path (no markers in the bytes)

    func testUnbracketedPasteOfWordsIsNeverCommitted() {
        var t = InputTokenTracker()
        let committed = t.observePaste(pasteBytes("hunter2 swordfish", bracketed: false))
        XCTAssertEqual(committed, [])
        XCTAssertEqual(t.droppedInPaste, 2)   // "hunter2" at the space, "swordfish" at the end
        XCTAssertEqual(t.current, "")
        XCTAssertFalse(t.withinPaste)
    }

    func testUnbracketedMultiLinePasteCommitsNothing() {
        var t = InputTokenTracker()
        let committed = t.observePaste(pasteBytes("one two\nthree four\n", bracketed: false))
        XCTAssertEqual(committed, [])
        XCTAssertEqual(t.droppedInPaste, 4)
    }

    func testUnbracketedPasteWithoutTheGateWouldBeLearned() {
        // Control: plain observe() on the same bytes (what happened before the gate drove
        // the tracker) commits the pasted words. Proves the tests above exercise the gate.
        var t = InputTokenTracker()
        let committed = t.observe(pasteBytes("hunter2 swordfish ", bracketed: false))
        XCTAssertEqual(committed.map(\.token), ["hunter2", "swordfish"])
    }

    // MARK: bracketed path (markers in the bytes)

    func testBracketedPasteIsNeverCommitted() {
        var t = InputTokenTracker()
        let committed = t.observePaste(pasteBytes("hunter2 swordfish\n", bracketed: true))
        XCTAssertEqual(committed, [])
        XCTAssertEqual(t.droppedInPaste, 2)
        XCTAssertFalse(t.withinPaste)
    }

    func testBracketedPasteGateHoldsWithoutTheMarkersToo() {
        // Mutation guard: if observePaste stopped calling beginPaste, the unbracketed
        // tests above fail; here the same text WITH markers must also stay unlearned.
        var t = InputTokenTracker()
        _ = t.observePaste(pasteBytes("secret", bracketed: true))
        XCTAssertEqual(t.droppedInPaste, 1)
    }

    // MARK: boundaries around the paste

    func testTypingAfterAPasteIsLearnedAgain() {
        var t = InputTokenTracker()
        _ = t.observePaste(pasteBytes("pasted", bracketed: false))
        let committed = t.observe(typed("ls "))
        XCTAssertEqual(committed.map(\.token), ["ls"])
        XCTAssertEqual(committed.first?.previous, nil)
    }

    func testTypedWordBeforeThePasteIsStillCommittedAtItsSpace() {
        var t = InputTokenTracker()
        let before = t.observe(typed("git "))
        XCTAssertEqual(before.map(\.token), ["git"])
        let during = t.observePaste(pasteBytes("secret-branch", bracketed: false))
        XCTAssertEqual(during, [])
        XCTAssertEqual(t.droppedInPaste, 1)
    }

    func testEmptyPasteDropsNothingAndLeavesGateClosed() {
        var t = InputTokenTracker()
        XCTAssertEqual(t.observePaste([]), [])
        XCTAssertEqual(t.droppedInPaste, 0)
        XCTAssertFalse(t.withinPaste)
    }

    func testBeginPasteSuppressesUntilEndPaste() {
        var t = InputTokenTracker()
        t.beginPaste()
        XCTAssertTrue(t.withinPaste)
        XCTAssertEqual(t.observe(typed("abc def")), [])
        XCTAssertEqual(t.droppedInPaste, 1)   // "abc" at the space; "def" still open
        t.endPaste()
        XCTAssertFalse(t.withinPaste)
        XCTAssertEqual(t.droppedInPaste, 2)   // "def" dropped at the end
        XCTAssertEqual(t.current, "")
    }

    func testEndPasteWithoutBeginIsANoOp() {
        var t = InputTokenTracker()
        _ = t.observe(typed("abc"))
        t.endPaste()
        XCTAssertEqual(t.current, "abc")
        XCTAssertEqual(t.droppedInPaste, 0)
    }

    func testPastedLineDoesNotYieldAnEditedLineToLearn() {
        var t = InputTokenTracker()
        _ = t.observePaste(pasteBytes("a b\n", bracketed: false))
        XCTAssertNil(t.editedLine?.beforeCursor)
    }
}
