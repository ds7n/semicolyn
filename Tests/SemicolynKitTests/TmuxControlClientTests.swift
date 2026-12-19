// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import SemicolynKit

final class TmuxControlClientTests: XCTestCase {
    private let probeReply = "%begin 1 30 1\n\(TmuxControlClient.readyToken)\n%end 1 30 1\n"

    private func readyClient() -> TmuxControlClient {
        var c = TmuxControlClient()
        _ = c.channelOpened()
        _ = c.feed(Array(probeReply.utf8))
        return c
    }

    func testStartsDisconnected() {
        XCTAssertEqual(TmuxControlClient().phase, .disconnected)
    }

    func testChannelOpenedReturnsProbeAndAttaches() {
        var c = TmuxControlClient()
        XCTAssertEqual(c.channelOpened(), "display-message -p semicolyn-ctl-ready\n")
        XCTAssertEqual(c.phase, .attaching)
    }

    func testAttachBlocksBeforeProbeDoNotMakeReady() {
        var c = TmuxControlClient()
        _ = c.channelOpened()
        let out = c.feed(Array("%begin 1 28 0\n%end 1 28 0\n%begin 1 29 1\nother\n%end 1 29 1\n".utf8))
        XCTAssertFalse(out.becameReady)
        XCTAssertEqual(c.phase, .attaching)
    }

    func testProbeReplyMakesReady() {
        var c = TmuxControlClient()
        _ = c.channelOpened()
        let out = c.feed(Array(probeReply.utf8))
        XCTAssertTrue(out.becameReady)
        XCTAssertEqual(c.phase, .ready)
    }

    func testErroredProbeDoesNotMakeReady() {
        var c = TmuxControlClient()
        _ = c.channelOpened()
        let out = c.feed(Array("%begin 1 30 1\n\(TmuxControlClient.readyToken)\n%error 1 30 1\n".utf8))
        XCTAssertFalse(out.becameReady)
        XCTAssertEqual(c.phase, .attaching)
    }

    func testSendBeforeReadyFailsNotReady() {
        var c = TmuxControlClient()
        _ = c.channelOpened()
        XCTAssertEqual(c.send("next-window").map { $0.line }, .failure(.notReady))
    }

    func testSendWhenReadyReturnsLineWithNewline() throws {
        var c = readyClient()
        let sent = try c.send("next-window -t m").get()
        XCTAssertEqual(sent.id, 1)
        XCTAssertEqual(sent.line, "next-window -t m\n")
    }

    func testRepliesMatchCommandsInOrder() throws {
        var c = readyClient()
        let a = try c.send("cmd-a").get()
        let b = try c.send("cmd-b").get()
        let out = c.feed(Array("%begin 1 31 1\n%end 1 31 1\n%begin 1 32 1\nboom\n%error 1 32 1\n".utf8))
        XCTAssertEqual(out.completions.map(\.id), [a.id, b.id])
        XCTAssertEqual(out.completions.map(\.command), ["cmd-a", "cmd-b"])
        XCTAssertEqual(out.completions.map(\.reply.isError), [false, true])
    }

    func testUnsolicitedReplyWhenNothingInFlightIsIgnored() {
        var c = readyClient()
        let out = c.feed(Array("%begin 1 40 0\n%end 1 40 0\n".utf8))
        XCTAssertEqual(out.completions, [])
    }

    func testNotificationsPassThrough() {
        var c = readyClient()
        let out = c.feed(Array("%session-window-changed $3 @5\n".utf8))
        XCTAssertEqual(out.notifications, [.sessionWindowChanged(sessionID: "$3", windowID: "@5")])
    }

    func testExitDisconnectsAndBlocksSends() {
        var c = readyClient()
        _ = try? c.send("cmd").get()
        let out = c.feed(Array("%exit detached\n".utf8))
        XCTAssertEqual(out.notifications, [.exit(reason: "detached")])
        XCTAssertEqual(c.phase, .disconnected)
        XCTAssertEqual(c.send("cmd").map { $0.line }, .failure(.notReady))
    }

    func testReopenAfterCloseNeedsNewProbe() {
        var c = readyClient()
        c.channelClosed()
        _ = c.channelOpened()
        XCTAssertEqual(c.phase, .attaching)
        XCTAssertEqual(c.send("cmd").map { $0.line }, .failure(.notReady))
    }

    func testCloseDropsInFlightSoLateReplyIsNotMisattributed() throws {
        var c = readyClient()
        _ = try c.send("old").get()
        c.channelClosed()
        _ = c.channelOpened()
        _ = c.feed(Array(probeReply.utf8))
        let fresh = try c.send("new").get()
        let out = c.feed(Array("%begin 1 50 1\n%end 1 50 1\n".utf8))
        XCTAssertEqual(out.completions.map(\.id), [fresh.id])
        XCTAssertEqual(out.completions.map(\.command), ["new"])
    }
}

final class TmuxWindowStepTests: XCTestCase {
    func testDeltaMapsToStep() {
        XCTAssertEqual(TmuxWindowStep(delta: 1), .next)
        XCTAssertEqual(TmuxWindowStep(delta: 0), .next)        // boundary
        XCTAssertEqual(TmuxWindowStep(delta: -1), .previous)   // boundary - 1
        XCTAssertEqual(TmuxWindowStep(delta: -5), .previous)
    }

    func testCommandTargetsTheSessionExactly() {
        XCTAssertEqual(TmuxWindowStep.next.command(session: "semicolyn-mobile-Xy7"), "next-window -t =semicolyn-mobile-Xy7")
        XCTAssertEqual(TmuxWindowStep.previous.command(session: "s"), "previous-window -t =s")
    }
}
