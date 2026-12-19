// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import SemicolynKit

final class TmuxControlParserTests: XCTestCase {
    private func feed(_ text: String, into parser: inout TmuxControlParser) -> [TmuxControlEvent] {
        parser.feed(Array(text.utf8))
    }

    private func parse(_ text: String) -> [TmuxControlEvent] {
        var p = TmuxControlParser()
        return feed(text, into: &p)
    }

    // --- replies ---
    func testSuccessBlockYieldsPayloadLines() {
        let events = parse("%begin 1700000000 12 1\nwin-a\nwin-b\n%end 1700000000 12 1\n")
        XCTAssertEqual(events, [.reply(TmuxControlReply(number: 12, isError: false, lines: ["win-a", "win-b"]))])
    }

    func testErrorBlockIsMarkedError() {
        let events = parse("%begin 1700000000 13 1\ncan't find window: 9\n%error 1700000000 13 1\n")
        XCTAssertEqual(events, [.reply(TmuxControlReply(number: 13, isError: true, lines: ["can't find window: 9"]))])
    }

    func testEmptyBlockHasNoLines() {
        XCTAssertEqual(parse("%begin 1 4 1\n%end 1 4 1\n"),
                       [.reply(TmuxControlReply(number: 4, isError: false, lines: []))])
    }

    /// Payload text starting with "%end" must not close the block: only the exact
    /// time/number/flags triple does.
    func testEndLookalikeInsidePayloadStaysPayload() {
        let events = parse("%begin 1 5 1\n%end 9 9 9\n%window-add @3\n%end 1 5 1\n")
        XCTAssertEqual(events, [.reply(TmuxControlReply(number: 5, isError: false,
                                                        lines: ["%end 9 9 9", "%window-add @3"]))])
    }

    // --- framing ---
    func testLineSplitAcrossChunksIsReassembled() {
        var p = TmuxControlParser()
        XCTAssertEqual(feed("%window-a", into: &p), [])
        XCTAssertEqual(feed("dd @7\n", into: &p), [.notification(.windowAdd(windowID: "@7"))])
    }

    func testTrailingCarriageReturnIsStripped() {
        XCTAssertEqual(parse("%window-close @2\r\n"), [.notification(.windowClose(windowID: "@2"))])
    }

    func testUnterminatedLineYieldsNothing() {
        XCTAssertEqual(parse("%window-add @1"), [])
    }

    func testNonPercentLineOutsideBlockIsIgnored() {
        XCTAssertEqual(parse("stray text\n%window-add @1\n"), [.notification(.windowAdd(windowID: "@1"))])
    }

    // --- notifications (one per partition) ---
    func testSessionWindowChanged() {
        XCTAssertEqual(parse("%session-window-changed $1 @4\n"),
                       [.notification(.sessionWindowChanged(sessionID: "$1", windowID: "@4"))])
    }

    func testSessionChangedKeepsNameWithSpaces() {
        XCTAssertEqual(parse("%session-changed $2 my session\n"),
                       [.notification(.sessionChanged(sessionID: "$2", name: "my session"))])
    }

    func testExitWithReason() {
        XCTAssertEqual(parse("%exit server exited\n"), [.notification(.exit(reason: "server exited"))])
    }

    func testExitWithoutReason() {
        XCTAssertEqual(parse("%exit\n"), [.notification(.exit(reason: nil))])
    }

    func testUnknownNotificationKeepsName() {
        XCTAssertEqual(parse("%layout-change @1 abcd,80x24,0,0,1\n"), [.notification(.other(name: "layout-change"))])
    }

    func testKnownNotificationMissingArgumentFallsBackToOther() {
        XCTAssertEqual(parse("%session-window-changed $1\n"), [.notification(.other(name: "session-window-changed"))])
    }

    // --- line length boundary (BVA) ---
    func testLineAtLimitIsKept() {
        let payload = String(repeating: "x", count: TmuxControlParser.maxLineBytes)
        let events = parse("%begin 1 1 1\n" + payload + "\n%end 1 1 1\n")
        XCTAssertEqual(events, [.reply(TmuxControlReply(number: 1, isError: false, lines: [payload]))])
    }

    func testLineOverLimitIsDroppedAndParsingResumes() {
        let payload = String(repeating: "x", count: TmuxControlParser.maxLineBytes + 1)
        let events = parse(payload + "\n%window-add @9\n")
        XCTAssertEqual(events, [.overflow, .notification(.windowAdd(windowID: "@9"))])
    }
}
