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

    /// A reply block dropped for size completes the OLDEST in-flight command with an
    /// empty error reply, so the next reply still goes to its own command.
    func testOversizedReplyCompletesItsCommandAsErrorAndKeepsOrder() throws {
        var c = readyClient()
        let layout = try c.send("list-panes").get()
        let sessionID = try c.send("display-message").get()
        let huge = "%begin 1 60 1\n" + String(repeating: "x\n", count: TmuxControlParser.maxBlockLines + 1)
        let out = c.feed(Array((huge + "%end 1 60 1\n%begin 1 61 1\n$3\n%end 1 61 1\n").utf8))
        XCTAssertEqual(out.completions, [
            TmuxControlCompletion(id: layout.id, command: "list-panes",
                                  reply: TmuxControlReply(number: 60, isError: true, lines: [])),
            TmuxControlCompletion(id: sessionID.id, command: "display-message",
                                  reply: TmuxControlReply(number: 61, isError: false, lines: ["$3"])),
        ])
        XCTAssertEqual(c.phase, .ready)
    }

    /// Before ready (or with nothing in flight) a dropped block completes nothing.
    func testOversizedBlockWithNothingInFlightCompletesNothing() {
        var c = readyClient()
        let huge = "%begin 1 62 1\n" + String(repeating: "x\n", count: TmuxControlParser.maxBlockLines + 1)
        XCTAssertEqual(c.feed(Array(huge.utf8)).completions, [])
        var attaching = TmuxControlClient()
        _ = attaching.channelOpened()
        XCTAssertEqual(attaching.feed(Array(huge.utf8)).completions, [])
        XCTAssertEqual(attaching.phase, .attaching)
    }

    /// An oversized flags-0 block (a user's hook, run by tmux on its own) answered no
    /// line: it does not use up the oldest command, whose own reply still reaches it.
    func testOversizedFlagsZeroBlockDoesNotTakeTheOldestCommand() throws {
        var c = readyClient()
        let layout = try c.send("list-panes -t =m:").get()
        let huge = "%begin 1 63 0\n" + String(repeating: "x\n", count: TmuxControlParser.maxBlockLines + 1)
        let out = c.feed(Array((huge + "%end 1 63 0\n%begin 1 64 1\n%2\n%end 1 64 1\n").utf8))
        XCTAssertEqual(out.completions, [
            TmuxControlCompletion(id: layout.id, command: "list-panes -t =m:",
                                  reply: TmuxControlReply(number: 64, isError: false, lines: ["%2"])),
        ])
    }

    /// An oversized block whose flags field can't be read still counts as the oldest
    /// command's reply (never lost to a format change), as a whole reply would.
    func testOversizedUnreadableFlagsBlockCompletesTheOldestCommand() throws {
        var c = readyClient()
        let layout = try c.send("list-panes -t =m:").get()
        let huge = "%begin 1 65\n" + String(repeating: "x\n", count: TmuxControlParser.maxBlockLines + 1)
        let out = c.feed(Array(huge.utf8))
        XCTAssertEqual(out.completions, [
            TmuxControlCompletion(id: layout.id, command: "list-panes -t =m:",
                                  reply: TmuxControlReply(number: 65, isError: true, lines: [], flags: -1)),
        ])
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

    // MARK: - blocks that are not one line's own reply

    private let scrollUp = ##"if-shell -F -t =m: "#{?alternate_on,#{pane_in_mode},1}" "copy-mode -e -t =m: ; send-keys -X -N 5 -t =m: scroll-up""##

    private func block(_ number: Int, flags: Int, _ lines: [String] = [], error: Bool = false) -> String {
        let head = "%begin 1 \(number) \(flags)\n"
        let body = lines.map { $0 + "\n" }.joined()
        return head + body + "%\(error ? "error" : "end") 1 \(number) \(flags)\n"
    }

    private func fence(_ id: Int) -> String { "\(TmuxControlClient.fenceTokenPrefix)\(id)" }

    func testNeedsFenceOnlyForIfShell() {
        XCTAssertTrue(TmuxControlClient.needsFence(scrollUp))
        XCTAssertTrue(TmuxControlClient.needsFence("if -F 1 next-window"))
        XCTAssertFalse(TmuxControlClient.needsFence("list-panes -t =m:"))
        XCTAssertFalse(TmuxControlClient.needsFence("if-shellx -F 1 next-window"))
        XCTAssertFalse(TmuxControlClient.needsFence("display-message -p if-shell"))
        XCTAssertFalse(TmuxControlClient.needsFence(""))
    }

    func testFencedLineIsFollowedByItsFence() throws {
        var c = readyClient()
        let sent = try c.send(scrollUp).get()
        XCTAssertEqual(sent.line, scrollUp + "\ndisplay-message -p semicolyn-ctl-fence-\(sent.id)\n")
    }

    /// The scroll's `if-shell` runs two commands, each answering with a flags-1 block of
    /// its own: they must not be taken for the next command's reply.
    func testIfShellChildBlocksDoNotShiftTheNextReply() throws {
        var c = readyClient()
        let scroll = try c.send(scrollUp).get()
        let layout = try c.send("list-panes -t =m:").get()
        let wire = block(70, flags: 1) + block(71, flags: 1) + block(72, flags: 1)
            + block(73, flags: 1, [fence(scroll.id)]) + block(74, flags: 1, ["%1 0 0 80 24 1 0 on bottom"])
        let out = c.feed(Array(wire.utf8))
        XCTAssertEqual(out.completions, [
            TmuxControlCompletion(id: scroll.id, command: scrollUp,
                                  reply: TmuxControlReply(number: 70, isError: false, lines: [])),
            TmuxControlCompletion(id: layout.id, command: "list-panes -t =m:",
                                  reply: TmuxControlReply(number: 74, isError: false,
                                                          lines: ["%1 0 0 80 24 1 0 on bottom"])),
        ])
    }

    /// The condition false and no else: the `if-shell` block alone, then the fence.
    func testIfShellWithNoChildBlocksStillMatches() throws {
        var c = readyClient()
        let scroll = try c.send(scrollUp).get()
        let next = try c.send("next-window -t =m").get()
        let wire = block(80, flags: 1) + block(81, flags: 1, [fence(scroll.id)]) + block(82, flags: 1, ["x"])
        let out = c.feed(Array(wire.utf8))
        XCTAssertEqual(out.completions.map(\.id), [scroll.id, next.id])
        XCTAssertEqual(out.completions.map(\.reply.number), [80, 82])
    }

    /// A user's `after-*` hook runs on this client's queue with flags 0: skipped.
    func testFlagsZeroHookBlockIsSkipped() throws {
        var c = readyClient()
        let split = try c.send("split-window -h -t =m:").get()
        let layout = try c.send("list-panes -t =m:").get()
        let wire = block(90, flags: 1) + block(91, flags: 0, ["hook output"]) + block(92, flags: 1, ["%2"])
        let out = c.feed(Array(wire.utf8))
        XCTAssertEqual(out.completions.map(\.id), [split.id, layout.id])
        XCTAssertEqual(out.completions.map(\.reply.lines), [[], ["%2"]])
    }

    /// A block whose flags field cannot be read still answers (never lost to a format change).
    func testUnreadableFlagsStillAnswers() throws {
        var c = readyClient()
        let sent = try c.send("next-window -t =m").get()
        let out = c.feed(Array("%begin 1 93\n%end 1 93\n".utf8))
        XCTAssertEqual(out.completions.map(\.id), [sent.id])
        XCTAssertEqual(out.completions.first?.reply.flags, -1)
    }

    /// The fence arrives but the fenced line's own reply never did: the line completes
    /// once, as an error, and the next line still gets its own reply.
    func testFenceWithoutReplyCompletesTheLineAsError() throws {
        var c = readyClient()
        let scroll = try c.send(scrollUp).get()
        let next = try c.send("next-window -t =m").get()
        let wire = block(100, flags: 1, [fence(scroll.id)]) + block(101, flags: 1)
        let out = c.feed(Array(wire.utf8))
        XCTAssertEqual(out.completions, [
            TmuxControlCompletion(id: scroll.id, command: scrollUp,
                                  reply: TmuxControlReply(number: 100, isError: true, lines: [])),
            TmuxControlCompletion(id: next.id, command: "next-window -t =m",
                                  reply: TmuxControlReply(number: 101, isError: false, lines: [])),
        ])
    }

    /// Two scroll steps: each line's children are dropped up to its own fence.
    func testTwoFencedLinesInARow() throws {
        var c = readyClient()
        let first = try c.send(scrollUp).get()
        let second = try c.send(scrollUp).get()
        let wire = block(110, flags: 1) + block(111, flags: 1) + block(112, flags: 1, [fence(first.id)])
            + block(113, flags: 1) + block(114, flags: 1) + block(115, flags: 1, [fence(second.id)])
        let out = c.feed(Array(wire.utf8))
        XCTAssertEqual(out.completions.map(\.id), [first.id, second.id])
        XCTAssertEqual(out.completions.map(\.reply.number), [110, 113])
        XCTAssertEqual(c.feed(Array(block(116, flags: 1).utf8)).completions, [])
    }

    /// A fence naming no line in flight is neither a reply nor a reason to drop one:
    /// it is ignored, and the next block answers the waiting line.
    func testUnknownFenceIsIgnored() throws {
        var c = readyClient()
        let sent = try c.send("next-window -t =m").get()
        let out = c.feed(Array((block(120, flags: 1, [fence(999)]) + block(121, flags: 1)).utf8))
        XCTAssertEqual(out.completions.map(\.id), [sent.id])
        XCTAssertEqual(out.completions.map(\.reply.number), [121])
    }

    /// A child block dropped for size is not the next line's reply either.
    func testOversizedChildBlockOfFencedLineIsDropped() throws {
        var c = readyClient()
        let scroll = try c.send(scrollUp).get()
        let next = try c.send("next-window -t =m").get()
        let huge = "%begin 1 131 1\n" + String(repeating: "x\n", count: TmuxControlParser.maxBlockLines + 1)
        let wire = block(130, flags: 1) + huge + "%end 1 131 1\n" + block(132, flags: 1, [fence(scroll.id)])
            + block(133, flags: 1)
        let out = c.feed(Array(wire.utf8))
        XCTAssertEqual(out.completions.map(\.id), [scroll.id, next.id])
        XCTAssertEqual(out.completions.map(\.reply.number), [130, 133])
        XCTAssertEqual(out.completions.map(\.reply.isError), [false, false])
    }
}
