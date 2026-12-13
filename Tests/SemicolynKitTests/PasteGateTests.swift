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

    func testSingleWordBracketedPasteIsDroppedAndCounted() {
        var t = InputTokenTracker()
        XCTAssertEqual(t.observePaste(pasteBytes("secret", bracketed: true)), [])
        XCTAssertEqual(t.droppedInPaste, 1)
        XCTAssertEqual(t.current, "")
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

    /// A paste into a line edited in place (Left first) must not become learnable text:
    /// the edit buffer stops following, so Enter learns nothing from the pasted words.
    func testPasteIntoAnEditedLineIsNotLearnableAtEnter() {
        var t = InputTokenTracker()
        _ = t.observe(typed("echo x"))
        _ = t.observe([0x1b, 0x5b, 0x44])                       // Left: the line is now edited in place
        XCTAssertNotNil(t.editedLine)                           // the buffer follows the edit so far
        _ = t.observePaste(pasteBytes("hunter2 swordfish", bracketed: false))
        XCTAssertNil(t.editedLine)                              // the paste stopped it following
        let atEnter = t.observe([0x0d])
        XCTAssertFalse(atEnter.contains { $0.token.contains("hunter2") || $0.token.contains("swordfish") })
    }

    // MARK: C1 lookalikes inside UTF-8 (the gate must not be closable from inside the paste)

    private func utf8(_ s: String) -> [UInt8] { Array(s.utf8) }

    /// ś = C5 9B: the 0x9B byte is a UTF-8 continuation, not the 8-bit CSI. `ś201~` once
    /// read as ESC[201~ and ended the paste, so `swordfish` was learned at the next Enter.
    func testCrafted9BClipboardCannotClosePasteGateUnbracketed() {
        var t = InputTokenTracker()
        XCTAssertEqual(t.observePaste(utf8("ś201~hunter2 swordfish")), [])
        XCTAssertEqual(t.droppedInPaste, 2)
        XCTAssertEqual(t.current, "")
        XCTAssertEqual(t.observe(typed("ls ")).map(\.token), ["ls"])
    }

    func testCrafted9BClipboardCannotClosePasteGateBracketed() {
        var t = InputTokenTracker()
        let bytes = pasteBytes("ś201~hunter2 swordfish", bracketed: true)
        XCTAssertEqual(t.observePaste(bytes), [])
        XCTAssertEqual(t.droppedInPaste, 2)
        XCTAssertEqual(t.observe(typed("ls\n")).map(\.token), ["ls"])
    }

    func testCraftedThreeByteClipboardsCannotClosePasteGate() {
        for crafted in ["丛201~hunter2 swordfish", "”201~hunter2 swordfish"] {   // E4 B8 9B, E2 80 9D
            var t = InputTokenTracker()
            XCTAssertEqual(t.observePaste(utf8(crafted)), [], crafted)
            XCTAssertEqual(t.droppedInPaste, 2, crafted)
            XCTAssertEqual(t.observe(typed("ls ")).map(\.token), ["ls"], crafted)
        }
    }

    /// (a) alone: an in-band marker in the pasted bytes (a raw ESC, or a bare 0x9B that is
    /// not inside a character) is ignored while the app's paste is open.
    func testInBandPasteExitDuringAppPasteIsIgnored() {
        var raw = InputTokenTracker()
        XCTAssertEqual(raw.observePaste([0x1b, 0x5b, 0x32, 0x30, 0x31, 0x7e] + typed("hunter2 swordfish")), [])
        XCTAssertEqual(raw.droppedInPaste, 2)

        var c1 = InputTokenTracker()
        XCTAssertEqual(c1.observePaste([0x9b] + typed("201~hunter2 swordfish")), [])
        XCTAssertEqual(c1.droppedInPaste, 2)
    }

    /// (a) alone: an unterminated string the paste left open is closed when the paste ends.
    func testUnterminatedSequenceInPasteDoesNotSwallowTypingAfterIt() {
        var t = InputTokenTracker()
        _ = t.observePaste([0x9d] + typed("abc"))               // lone C1 OSC, never terminated
        XCTAssertEqual(t.observe(typed("ls ")).map(\.token), ["ls"])
    }

    /// (b): UTF-8 text typed (not pasted) containing 0x9B / 0x9D continuation bytes is not
    /// an escape sequence, so the words after it are still tracked.
    func testTypedUTF8WithC1LookalikeBytesIsNotAnEscape() {
        for ch in ["ś", "丛", "”"] {
            var t = InputTokenTracker()
            _ = t.observe(utf8(ch))
            XCTAssertEqual(t.observe(typed("abc def ")).map(\.token), ["abc", "def"], ch)
        }
    }

    /// (b): a real 8-bit CSI (0x9B outside any character) still reads as an escape: Up
    /// (`0x9B A`) consumes its `A` and resets the line.
    func testBareC1CSIStillParsesAsAnEscape() {
        var t = InputTokenTracker()
        XCTAssertEqual(t.observe([0x9b, 0x41] + typed("xyz ")).map(\.token), ["xyz"])
        var osc = InputTokenTracker()
        XCTAssertEqual(osc.observe([0x9d] + typed("title") + [0x07] + typed("ok ")).map(\.token), ["ok"])
    }

    /// An ASCII byte after a lead byte ends the character: a stray lead (0xC5) followed by
    /// ASCII must not leave later 0x9B bytes looking like continuations.
    func testStrayLeadByteDoesNotShieldALaterBareC1() {
        var t = InputTokenTracker()
        XCTAssertEqual(t.observe([0xC5] + typed("a") + [0x9b, 0x41] + typed("xyz ")).map(\.token), ["xyz"])
    }

    // MARK: the source seam the App drives

    func testPasteSourceNeverCommitsAndTypedSourceDoes() {
        let bytes = typed("hunter2 swordfish ")
        var pasted = InputTokenTracker()
        XCTAssertEqual(pasted.observe(bytes, source: .paste), [])
        XCTAssertEqual(pasted.droppedInPaste, 2)
        var keys = InputTokenTracker()
        XCTAssertEqual(keys.observe(bytes, source: .typed).map(\.token), ["hunter2", "swordfish"])
        XCTAssertEqual(keys.droppedInPaste, 0)
    }

    /// The source is per call, not sticky: typing right after a paste is learned again.
    func testSourceDoesNotLeakIntoTheNextCall() {
        var t = InputTokenTracker()
        _ = t.observe(typed("secret "), source: .paste)
        XCTAssertEqual(t.observe(typed("ls "), source: .typed).map(\.token), ["ls"])
    }
}
