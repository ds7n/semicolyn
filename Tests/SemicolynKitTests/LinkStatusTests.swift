// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import SemicolynKit

final class LastSeenAgoTests: XCTestCase {
    func testFormatsSecondsMinutesAndHours() {
        let cases: [(TimeInterval, String)] = [
            (-5, "0s"), (0, "0s"), (4, "4s"), (59.9, "59s"),
            (60, "1m"), (80, "1m 20s"), (3599, "59m 59s"),
            (3600, "1h"), (3900, "1h 5m"), (7260, "2h 1m"),
        ]
        for (seconds, expected) in cases {
            XCTAssertEqual(lastSeenAgo(seconds), expected, "\(seconds)s")
        }
    }
}

final class LinkStatusTrackerTests: XCTestCase {
    func testHealthyLinkShowsNoBanner() {
        let t = LinkStatusTracker(now: 0)
        XCTAssertEqual(t.state, .healthy)
        XCTAssertNil(t.banner(transport: .mosh))
        XCTAssertNil(t.banner(transport: .ssh))
    }

    func testShortPathDropIsInvisibleAndTheBoundaryIsExact() {
        var t = LinkStatusTracker(now: 0, grace: 1.5)
        t.pathChanged(satisfied: false, now: 10)
        XCTAssertEqual(t.state, .healthy)
        XCTAssertEqual(t.nextDeadline, 11.5)
        t.tick(now: 11.499)
        XCTAssertNil(t.banner(transport: .mosh), "inside the grace: no banner")
        t.tick(now: 11.5)
        XCTAssertEqual(t.state, .reconnecting)
        XCTAssertNotNil(t.banner(transport: .mosh))
    }

    func testPathReturningInsideTheGraceNeverShowsAnything() {
        var t = LinkStatusTracker(now: 0)
        t.pathChanged(satisfied: false, now: 10)
        t.tick(now: 11)
        t.pathChanged(satisfied: true, now: 11.2)
        t.tick(now: 20)
        XCTAssertEqual(t.state, .healthy)
        XCTAssertNil(t.banner(transport: .mosh))
    }

    func testLastSeenIsTheLaterOfOutputAndPathAndALossDoesNotMoveIt() {
        var t = LinkStatusTracker(now: 0)
        t.heardFromServer(now: 40)
        t.pathChanged(satisfied: false, now: 50)
        XCTAssertEqual(t.lastHealthyAt, 40, "loss must not rewrite last seen")
        t.tick(now: 60)
        XCTAssertEqual(t.state, .reconnecting)
        let b = t.banner(transport: .mosh)
        XCTAssertEqual(b?.text, "Reconnecting")
        XCTAssertEqual(b?.severity, .warning)
        XCTAssertEqual(b?.displayText(now: 62), "Reconnecting \u{00B7} last seen 22s ago")
        XCTAssertEqual(b?.id, BannerSlot.connectionStatus)
    }

    func testPathReportBeforeAnyOutputAnchorsLastSeen() {
        var t = LinkStatusTracker(now: 0)
        t.pathChanged(satisfied: true, now: 5)
        XCTAssertEqual(t.lastHealthyAt, 5)
        t.pathChanged(satisfied: true, now: 3)
        XCTAssertEqual(t.lastHealthyAt, 5, "never moves backwards")
    }

    func testOnlyDisconnectIsOfferedBecauseRetryWouldDestroyASessionThatMayRoamBack() {
        for transport in [Transport.mosh, .ssh] {
            var t = LinkStatusTracker(now: 0)
            t.pathChanged(satisfied: false, now: 0)
            t.tick(now: 2)
            XCTAssertEqual(t.banner(transport: transport)?.actions.map(\.id), [BannerActionID.disconnect])
            t.tick(now: 31)
            XCTAssertEqual(t.state, .lost)
            XCTAssertEqual(t.banner(transport: transport)?.actions.map(\.id), [BannerActionID.disconnect])
        }
    }

    func testSSHWordingDoesNotClaimTheConnectionIsGone() {
        var t = LinkStatusTracker(now: 0)
        t.pathChanged(satisfied: false, now: 0)
        t.tick(now: 2)
        XCTAssertEqual(t.banner(transport: .ssh)?.text, "No network. Waiting to reconnect")
        t.tick(now: 31)
        XCTAssertEqual(t.banner(transport: .ssh)?.text, "No network. Waiting to reconnect")
        XCTAssertEqual(t.banner(transport: .mosh)?.text, "Can't reach the server")
        XCTAssertEqual(t.banner(transport: .mosh)?.severity, .error)
    }

    func testBecomesLostExactlyAtTheThreshold() {
        var t = LinkStatusTracker(now: 0, lostAfter: 30)
        t.pathChanged(satisfied: false, now: 100)
        t.tick(now: 101.6)
        XCTAssertEqual(t.nextDeadline, 130)
        t.tick(now: 129.999)
        XCTAssertEqual(t.state, .reconnecting)
        t.tick(now: 130)
        XCTAssertEqual(t.state, .lost)
        XCTAssertNil(t.nextDeadline)
    }

    func testPathReturningHidesTheBannerAtOnce() {
        var t = LinkStatusTracker(now: 0)
        t.pathChanged(satisfied: false, now: 10)
        t.tick(now: 50)
        t.pathChanged(satisfied: true, now: 60)
        XCTAssertEqual(t.state, .healthy)
        XCTAssertNil(t.banner(transport: .mosh))
        XCTAssertTrue(t.isPathSatisfied)
        XCTAssertEqual(t.lastHealthyAt, 60)
    }

    func testSwipeAwayHidesUntilTheStateChanges() {
        var t = LinkStatusTracker(now: 0)
        t.pathChanged(satisfied: false, now: 0)
        t.tick(now: 2)
        t.dismiss()
        XCTAssertNil(t.banner(transport: .mosh))
        t.tick(now: 10)
        XCTAssertNil(t.banner(transport: .mosh), "same state, still hidden")
        t.tick(now: 30)
        XCTAssertEqual(t.banner(transport: .mosh)?.text, "Can't reach the server", "state changed: it returns")
    }

    func testSwipeAwayDoesNotSurviveARecovery() {
        var t = LinkStatusTracker(now: 0)
        t.pathChanged(satisfied: false, now: 0)
        t.tick(now: 2)
        t.dismiss()
        t.pathChanged(satisfied: true, now: 5)
        t.pathChanged(satisfied: false, now: 9)
        t.tick(now: 11)
        XCTAssertEqual(t.banner(transport: .mosh)?.text, "Reconnecting", "a new outage is shown again")
    }

    func testRepeatedUnsatisfiedReportsDoNotRestartTheOutage() {
        var t = LinkStatusTracker(now: 0)
        t.pathChanged(satisfied: false, now: 10)
        t.pathChanged(satisfied: false, now: 25)
        t.tick(now: 40)
        XCTAssertEqual(t.state, .lost, "measured from the first loss at 10")
    }

    func testServerOutputWhileOfflineIsNotProofOfHealth() {
        var t = LinkStatusTracker(now: 0)
        t.pathChanged(satisfied: false, now: 10)
        t.heardFromServer(now: 20)
        XCTAssertEqual(t.lastHealthyAt, 0)
        XCTAssertFalse(t.isPathSatisfied)
    }

    func testServerOutputWhileOnlineMovesLastSeenForward() {
        var t = LinkStatusTracker(now: 0)
        t.heardFromServer(now: 33)
        XCTAssertEqual(t.lastHealthyAt, 33)
    }

    func testTickWhileHealthyDoesNothing() {
        var t = LinkStatusTracker(now: 0)
        t.tick(now: 10_000)
        XCTAssertEqual(t.state, .healthy)
    }
}
