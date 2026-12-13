// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import SemicolynKit

final class BannerStackTests: XCTestCase {
    private func banner(_ id: String, priority: Int, text: String = "x", auto: TimeInterval? = nil,
                        severity: BannerSeverity = .warning) -> SessionBanner {
        SessionBanner(id: id, priority: priority, severity: severity, text: text, autoDismissAfter: auto)
    }

    // MARK: ordering and arbitration

    func testHigherPriorityIsFirstAndEqualPriorityKeepsPostingOrder() {
        var stack = BannerStack(maxVisible: 3)
        stack.post(banner("a", priority: 10))
        stack.post(banner("b", priority: 50))
        stack.post(banner("c", priority: 10))
        XCTAssertEqual(stack.visible.map(\.id), ["b", "a", "c"])
    }

    func testOnlyMaxVisibleShowAndTheRestWaitInLine() {
        var stack = BannerStack(maxVisible: 2)
        stack.post(banner("low", priority: 1))
        stack.post(banner("mid", priority: 5))
        stack.post(banner("high", priority: 9))
        XCTAssertEqual(stack.visible.map(\.id), ["high", "mid"])
        XCTAssertEqual(stack.queuedCount, 1)
        XCTAssertTrue(stack.contains(id: "low"), "a queued banner is kept, not dropped")
    }

    func testDefaultStackShowsTwoSoTheTmuxAndMoshBannersNeverShareAPlace() {
        var stack = BannerStack()
        stack.post(moshFallbackBanner(text: "mosh reason"))
        stack.post(degradeBanner(.tmuxNotFound)!)
        stack.post(sessionEndedBanner(.connectionLost(detail: nil)))
        XCTAssertEqual(stack.visible.map(\.id), [BannerSlot.sessionEnded, BannerSlot.moshFallback])
        XCTAssertEqual(stack.queuedCount, 1)
    }

    func testRemovingAVisibleBannerLetsTheQueuedOneIn() {
        var stack = BannerStack(maxVisible: 1)
        stack.post(banner("a", priority: 9))
        stack.post(banner("b", priority: 1))
        XCTAssertTrue(stack.remove(id: "a"))
        XCTAssertEqual(stack.visible.map(\.id), ["b"])
        XCTAssertFalse(stack.remove(id: "missing"))
    }

    func testPostingTheSameIdReplacesInPlace() {
        var stack = BannerStack()
        stack.post(banner("a", priority: 1, text: "first"))
        stack.post(banner("a", priority: 1, text: "second"))
        XCTAssertEqual(stack.visible.map(\.text), ["second"])
        XCTAssertEqual(stack.queuedCount, 0)
    }

    // MARK: auto-dismiss clock

    func testAutoDismissBoundaryIsInclusiveOfTheLimit() {
        var stack = BannerStack()
        stack.post(banner("a", priority: 1, auto: 4))
        stack.advance(now: 100)
        stack.advance(now: 103.999)
        XCTAssertTrue(stack.contains(id: "a"), "just under the limit is still up")
        stack.advance(now: 104)
        XCTAssertFalse(stack.contains(id: "a"), "at the limit it goes")
    }

    func testClockStartsWhenVisibleNotWhenPosted() {
        var stack = BannerStack(maxVisible: 1)
        stack.post(banner("blocker", priority: 9))
        stack.post(banner("late", priority: 1, auto: 4))
        stack.advance(now: 0)
        stack.advance(now: 3)
        stack.remove(id: "blocker")
        stack.advance(now: 3)          // promoted: its own clock starts here, not at 0
        stack.advance(now: 6.9)
        XCTAssertTrue(stack.contains(id: "late"))
        stack.advance(now: 7)
        XCTAssertFalse(stack.contains(id: "late"))
    }

    func testPushedBackBannerRestartsItsClock() {
        var stack = BannerStack(maxVisible: 1)
        stack.post(banner("a", priority: 1, auto: 10))
        stack.advance(now: 0)
        stack.post(banner("b", priority: 9))          // outranks a: a is queued
        stack.advance(now: 8)
        stack.remove(id: "b")
        stack.advance(now: 9)                          // a visible again, clock restarts here
        stack.advance(now: 18.9)
        XCTAssertTrue(stack.contains(id: "a"))
        stack.advance(now: 19)
        XCTAssertFalse(stack.contains(id: "a"))
    }

    func testBannerWithoutAutoDismissStaysForever() {
        var stack = BannerStack()
        stack.post(banner("a", priority: 1))
        stack.advance(now: 0)
        stack.advance(now: 1_000_000)
        XCTAssertTrue(stack.contains(id: "a"))
    }

    func testFailureBannerWithARealReasonOutlivesFourSeconds() {
        var stack = BannerStack()
        stack.post(moshFallbackBanner(text: moshFellBackToSSHText(detail: "Crypto failed")))
        stack.advance(now: 0)
        stack.advance(now: 60)
        XCTAssertTrue(stack.contains(id: BannerSlot.moshFallback))
    }

    func testNextDeadlineIsTheSoonestVisibleAutoDismiss() {
        var stack = BannerStack()
        XCTAssertNil(stack.nextDeadline)
        stack.post(banner("a", priority: 2, auto: 10))
        stack.post(banner("b", priority: 1, auto: 4))
        stack.post(banner("sticky", priority: 0))
        XCTAssertNil(stack.nextDeadline, "nothing shown yet, so no clock")
        stack.advance(now: 50)
        XCTAssertEqual(stack.nextDeadline, 54, "the sticky banner is queued and has no deadline")
    }

    // MARK: announcements

    func testAdvanceReportsEachBannerOnceWhenItBecomesVisible() {
        var stack = BannerStack()
        stack.post(banner("a", priority: 1, text: "A"))
        XCTAssertEqual(stack.advance(now: 0).map(\.id), ["a"])
        XCTAssertEqual(stack.advance(now: 1).map(\.id), [], "already announced")
    }

    func testChangedTextIsAnnouncedAgainButAMovedCounterIsNot() {
        var stack = BannerStack()
        var b = SessionBanner(id: "s", priority: 1, severity: .warning, text: "Reconnecting", lastSeenAt: 0)
        stack.post(b)
        stack.advance(now: 0)
        b.lastSeenAt = 5
        stack.post(b)
        XCTAssertEqual(stack.advance(now: 6).map(\.id), [], "only the counter moved")
        b.text = "Can't reach the server"
        stack.post(b)
        XCTAssertEqual(stack.advance(now: 7).map(\.text), ["Can't reach the server"])
    }

    func testQueuedBannerIsAnnouncedWhenItReachesTheScreen() {
        var stack = BannerStack(maxVisible: 1)
        stack.post(banner("a", priority: 9))
        stack.post(banner("b", priority: 1, text: "B"))
        XCTAssertEqual(stack.advance(now: 0).map(\.id), ["a"])
        stack.remove(id: "a")
        XCTAssertEqual(stack.advance(now: 1).map(\.id), ["b"])
    }

    // MARK: display text

    func testDisplayTextAddsTheLiveCounter() {
        let b = SessionBanner(id: "s", priority: 1, severity: .warning, text: "Reconnecting", lastSeenAt: 100)
        XCTAssertEqual(b.displayText(now: 112), "Reconnecting \u{00B7} last seen 12s ago")
        XCTAssertEqual(b.displayText(now: 180), "Reconnecting \u{00B7} last seen 1m 20s ago")
        XCTAssertEqual(b.announcement, "Reconnecting", "the counter is not read out")
    }

    func testDisplayTextWithoutACounterIsJustTheText() {
        let b = SessionBanner(id: "s", priority: 1, severity: .neutral, text: "Session ended")
        XCTAssertEqual(b.displayText(now: 5), "Session ended")
    }

    // MARK: review additions

    func testExpiryAndPromotionHappenInOneAdvance() {
        var stack = BannerStack(maxVisible: 1)
        stack.post(banner("first", priority: 9, auto: 4))
        stack.post(banner("second", priority: 1, text: "S", auto: 4))
        stack.advance(now: 0)
        let shown = stack.advance(now: 4)
        XCTAssertEqual(stack.visible.map(\.id), ["second"], "the queued one takes the freed place in the same call")
        XCTAssertEqual(shown.map(\.id), ["second"])
        XCTAssertEqual(stack.nextDeadline, 8, "its own clock starts when it is promoted")
    }

    func testDismissRefusesABannerThatCannotBeDismissed() {
        var stack = BannerStack()
        stack.post(sessionEndedBanner(.cleanExit))
        XCTAssertFalse(stack.dismiss(id: BannerSlot.sessionEnded))
        XCTAssertTrue(stack.contains(id: BannerSlot.sessionEnded))
        stack.post(banner("ok", priority: 1))
        XCTAssertTrue(stack.dismiss(id: "ok"))
        XCTAssertFalse(stack.dismiss(id: "ok"), "already gone")
        XCTAssertTrue(stack.remove(id: BannerSlot.sessionEnded), "programmatic removal still works")
    }

    func testIdenticalRepostRestartsATimedBannersClockWithoutAnnouncingAgain() {
        var stack = BannerStack()
        stack.post(banner("n", priority: 1, text: "Same", auto: 4))
        stack.advance(now: 0)
        stack.post(banner("n", priority: 1, text: "Same", auto: 4))
        XCTAssertEqual(stack.advance(now: 3), [], "no second announcement")
        stack.advance(now: 6.9)
        XCTAssertTrue(stack.contains(id: "n"), "clock restarted at 3, so it lasts to 7")
        stack.advance(now: 7)
        XCTAssertFalse(stack.contains(id: "n"))
    }

    func testTimedBannerThatWaitedLongerThanItsDurationInTheQueueIsDropped() {
        var stack = BannerStack(maxVisible: 1)
        stack.post(banner("blocker", priority: 9))
        stack.post(banner("stale", priority: 1, auto: 4))
        stack.advance(now: 0)
        XCTAssertEqual(stack.nextDeadline, 4, "the queue wait is scheduled")
        stack.advance(now: 3.9)
        XCTAssertTrue(stack.contains(id: "stale"))
        stack.advance(now: 4)
        XCTAssertFalse(stack.contains(id: "stale"), "stale by the time it could show")
    }

    func testQueuedStickyBannerNeverExpiresInTheQueue() {
        var stack = BannerStack(maxVisible: 1)
        stack.post(banner("blocker", priority: 9))
        stack.post(banner("sticky", priority: 1))
        stack.advance(now: 0)
        stack.advance(now: 100_000)
        XCTAssertTrue(stack.contains(id: "sticky"))
    }
}
