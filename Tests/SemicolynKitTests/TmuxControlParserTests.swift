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

    func testBlockFlagsAreRead() {
        XCTAssertEqual(parse("%begin 1 6 0\nx\n%end 1 6 0\n"),
                       [.reply(TmuxControlReply(number: 6, isError: false, lines: ["x"], flags: 0))])
        XCTAssertEqual(parse("%begin 1 7 1\n%error 1 7 1\n"),
                       [.reply(TmuxControlReply(number: 7, isError: true, lines: [], flags: 1))])
    }

    func testMissingOrUnreadableFlagsAreMinusOne() {
        XCTAssertEqual(parse("%begin 1 9\n%end 1 9\n"),
                       [.reply(TmuxControlReply(number: 9, isError: false, lines: [], flags: -1))])
        XCTAssertEqual(parse("%begin 1 10 z\n%end 1 10 z\n"),
                       [.reply(TmuxControlReply(number: 10, isError: false, lines: [], flags: -1))])
    }

    /// Only flags 0 (tmux ran it on its own) is not an answer to a line the client wrote.
    func testAnswersClientLineByFlags() {
        XCTAssertFalse(TmuxControlReply(number: 1, isError: false, lines: [], flags: 0).answersClientLine)
        XCTAssertTrue(TmuxControlReply(number: 1, isError: false, lines: [], flags: 1).answersClientLine)
        XCTAssertTrue(TmuxControlReply(number: 1, isError: false, lines: [], flags: -1).answersClientLine)
    }

    func testEmptyBlockHasNoLines() {
        XCTAssertEqual(parse("%begin 1 4 1\n%end 1 4 1\n"),
                       [.reply(TmuxControlReply(number: 4, isError: false, lines: []))])
    }

    /// Payload text starting with "%end" must not close the block: only the exact
    /// time/number/flags triple does. A notification line in the block (`%window-add`)
    /// is not payload: it is dropped (tmux < 3.8 could interleave one).
    func testEndLookalikeInsidePayloadStaysPayload() {
        let events = parse("%begin 1 5 1\n%end 9 9 9\n%window-add @3\n%end 1 5 1\n")
        XCTAssertEqual(events, [.reply(TmuxControlReply(number: 5, isError: false,
                                                        lines: ["%end 9 9 9"]))])
    }

    // --- notifications inside a block (tmux < 3.8) ---

    /// A notification ahead of the session id no longer passes for the reply's first
    /// line; one with no arguments (`%sessions-changed`) is dropped too.
    func testNotificationInsideBlockIsDroppedFromReply() {
        let events = parse("%begin 1 6 1\n%session-window-changed $1 @2\n$7\n%sessions-changed\n%end 1 6 1\n")
        XCTAssertEqual(events, [.reply(TmuxControlReply(number: 6, isError: false, lines: ["$7"]))])
    }

    /// `%exit` inside a block is a notification name too: dropped, and the block still
    /// ends at its own `%end` (it does not end the block or the parse).
    func testExitInsideBlockIsDroppedAndBlockStillEnds() {
        let events = parse("%begin 1 7 1\n%exit\nx\n%end 1 7 1\n%window-add @4\n")
        XCTAssertEqual(events, [.reply(TmuxControlReply(number: 7, isError: false, lines: ["x"])),
                                .notification(.windowAdd(windowID: "@4"))])
    }

    /// `list-panes` payload starts with a pane id (`%0`), which is not a notification
    /// name: it stays, as does an unknown `%word` and a name only sharing a prefix.
    func testPaneIDAndUnknownPercentLinesStayPayload() {
        let lines = ["%0 0 0 80 24 1 0 on bottom", "%window-addx @1", "%begin 2 2 2", "%windows @1"]
        let events = parse("%begin 1 8 1\n" + lines.joined(separator: "\n") + "\n%end 1 8 1\n")
        XCTAssertEqual(events, [.reply(TmuxControlReply(number: 8, isError: false, lines: lines))])
    }

    func testEveryTmuxNotificationNameIsKnown() {
        XCTAssertEqual(TmuxControlParser.notificationNames.count, 25)
        for name in ["session-window-changed", "window-add", "window-close", "session-changed", "exit",
                     "output", "layout-change", "sessions-changed", "client-session-changed"] {
            XCTAssertTrue(TmuxControlParser.notificationNames.contains(name), name)
        }
    }

    // --- block size caps (BVA with small injected limits, then the defaults) ---

    func testBlockAtLineLimitIsKept() {
        var p = TmuxControlParser(maxBlockLines: 3, maxBlockBytes: 100)
        XCTAssertEqual(feed("%begin 1 9 1\na\nb\nc\n%end 1 9 1\n", into: &p),
                       [.reply(TmuxControlReply(number: 9, isError: false, lines: ["a", "b", "c"]))])
    }

    /// One line past the cap ends the block as `.blockOverflow`; the parser is back at
    /// top level, so the block's late `%end` is a stray notification and a following
    /// notification parses normally.
    func testBlockOverLineLimitOverflowsAndParsingResumes() {
        var p = TmuxControlParser(maxBlockLines: 3, maxBlockBytes: 100)
        XCTAssertEqual(feed("%begin 1 9 1\na\nb\nc\nd\n%end 1 9 1\n%window-add @9\n", into: &p),
                       [.blockOverflow(number: 9, flags: 1), .notification(.other(name: "end")),
                        .notification(.windowAdd(windowID: "@9"))])
    }

    /// An unmatched `%begin` no longer swallows the rest of the stream: at the cap it
    /// is dropped, and the next block parses as its own reply.
    func testUnterminatedBlockRecoversAtTheCap() {
        var p = TmuxControlParser(maxBlockLines: 2, maxBlockBytes: 100)
        let stream = "%begin 1 10 1\nx\ny\nz\n%begin 1 11 1\nok\n%end 1 11 1\n"
        XCTAssertEqual(feed(stream, into: &p),
                       [.blockOverflow(number: 10, flags: 1),
                        .reply(TmuxControlReply(number: 11, isError: false, lines: ["ok"]))])
    }

    /// The overflow carries its `%begin` flags, read like a reply's: 0 (a block tmux ran
    /// on its own), and -1 when the field is missing or not a number.
    func testBlockOverflowCarriesTheBeginFlags() {
        var hook = TmuxControlParser(maxBlockLines: 1, maxBlockBytes: 100)
        XCTAssertEqual(feed("%begin 1 20 0\na\nb\n", into: &hook), [.blockOverflow(number: 20, flags: 0)])
        var missing = TmuxControlParser(maxBlockLines: 1, maxBlockBytes: 100)
        XCTAssertEqual(feed("%begin 1 21\na\nb\n", into: &missing), [.blockOverflow(number: 21, flags: -1)])
        var unreadable = TmuxControlParser(maxBlockLines: 1, maxBlockBytes: 100)
        XCTAssertEqual(feed("%begin 1 22 z\na\nb\n", into: &unreadable), [.blockOverflow(number: 22, flags: -1)])
    }

    func testBlockAtByteLimitIsKept() {
        var p = TmuxControlParser(maxBlockLines: 100, maxBlockBytes: 10)
        XCTAssertEqual(feed("%begin 1 12 1\n12345\n12345\n%end 1 12 1\n", into: &p),
                       [.reply(TmuxControlReply(number: 12, isError: false, lines: ["12345", "12345"]))])
    }

    func testBlockOverByteLimitOverflows() {
        var p = TmuxControlParser(maxBlockLines: 100, maxBlockBytes: 10)
        XCTAssertEqual(feed("%begin 1 13 1\n12345\n123456\n%end 1 13 1\n", into: &p),
                       [.blockOverflow(number: 13, flags: 1), .notification(.other(name: "end"))])
    }

    /// Bytes are counted per line without its terminator (the stripped CR included).
    func testByteLimitExcludesLineTerminators() {
        var p = TmuxControlParser(maxBlockLines: 100, maxBlockBytes: 4)
        XCTAssertEqual(feed("%begin 1 14 1\nab\r\ncd\r\n%end 1 14 1\r\n", into: &p),
                       [.reply(TmuxControlReply(number: 14, isError: false, lines: ["ab", "cd"]))])
    }

    /// Dropped notification lines do not count toward the cap.
    func testDroppedNotificationsDoNotCountTowardTheCap() {
        var p = TmuxControlParser(maxBlockLines: 1, maxBlockBytes: 100)
        XCTAssertEqual(feed("%begin 1 15 1\n%window-add @1\n%window-close @1\nonly\n%end 1 15 1\n", into: &p),
                       [.reply(TmuxControlReply(number: 15, isError: false, lines: ["only"]))])
    }

    func testDefaultBlockLimits() {
        XCTAssertEqual(TmuxControlParser.maxBlockLines, 10_000)
        XCTAssertEqual(TmuxControlParser.maxBlockBytes, 4_194_304)
        XCTAssertGreaterThanOrEqual(TmuxControlParser.maxBlockBytes, TmuxControlParser.maxLineBytes)
    }

    /// The default parser keeps exactly `maxBlockLines` lines and overflows at one more.
    func testDefaultParserLineCap() {
        let atCap = String(repeating: "x\n", count: TmuxControlParser.maxBlockLines)
        guard case .reply(let reply)? = parse("%begin 1 16 1\n" + atCap + "%end 1 16 1\n").first else {
            return XCTFail("expected a reply")
        }
        XCTAssertEqual(reply.lines.count, 10_000)
        XCTAssertEqual(parse("%begin 1 17 1\n" + atCap + "x\n").first, .blockOverflow(number: 17, flags: 1))
    }

    /// The default parser keeps a block of exactly `maxBlockBytes` (four longest lines)
    /// and overflows at one byte more.
    func testDefaultParserByteCap() {
        let longest = String(repeating: "y", count: TmuxControlParser.maxLineBytes)
        let fourLongest = Array(repeating: longest, count: 4).joined(separator: "\n") + "\n"
        var p = TmuxControlParser()
        guard case .reply(let reply)? = feed("%begin 1 18 1\n" + fourLongest + "%end 1 18 1\n", into: &p).first else {
            return XCTFail("expected a reply")
        }
        XCTAssertEqual(reply.lines.map(\.utf8.count), [1 << 20, 1 << 20, 1 << 20, 1 << 20])
        XCTAssertEqual(feed("%begin 1 19 1\n" + fourLongest + "z\n", into: &p), [.blockOverflow(number: 19, flags: 1)])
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
