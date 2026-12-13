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

    func testLosingThePathStartsReconnectingAndAnchorsLastSeenAtThatMoment() {
        var t = LinkStatusTracker(now: 0)
        t.heardFromServer(now: 40)
        t.pathChanged(satisfied: false, now: 50)
        XCTAssertEqual(t.state, .reconnecting)
        XCTAssertEqual(t.lastHealthyAt, 50)
        let b = t.banner(transport: .mosh)
        XCTAssertEqual(b?.text, "Reconnecting")
        XCTAssertEqual(b?.severity, .warning)
        XCTAssertEqual(b?.displayText(now: 62), "Reconnecting \u{00B7} last seen 12s ago")
        XCTAssertEqual(b?.actions.map(\.id), [BannerActionID.disconnect])
        XCTAssertEqual(b?.id, BannerSlot.connectionStatus)
    }

    func testSSHWordingDiffersFromMosh() {
        var t = LinkStatusTracker(now: 0)
        t.pathChanged(satisfied: false, now: 1)
        XCTAssertEqual(t.banner(transport: .ssh)?.text, "Waiting for the network")
        t.tick(now: 31)
        XCTAssertEqual(t.banner(transport: .ssh)?.text, "Connection lost")
        XCTAssertEqual(t.banner(transport: .mosh)?.text, "Can't reach the server")
    }

    func testBecomesLostExactlyAtTheThreshold() {
        var t = LinkStatusTracker(now: 0, lostAfter: 30)
        t.pathChanged(satisfied: false, now: 100)
        t.tick(now: 129.999)
        XCTAssertEqual(t.state, .reconnecting)
        XCTAssertEqual(t.nextDeadline, 130)
        t.tick(now: 130)
        XCTAssertEqual(t.state, .lost)
        XCTAssertNil(t.nextDeadline)
    }

    func testLostBannerIsRedWithRetryAndDisconnect() {
        var t = LinkStatusTracker(now: 0)
        t.pathChanged(satisfied: false, now: 0)
        t.tick(now: 30)
        let b = t.banner(transport: .ssh)
        XCTAssertEqual(b?.severity, .error)
        XCTAssertEqual(b?.actions.map(\.id), [BannerActionID.retry, BannerActionID.disconnect])
        XCTAssertEqual(b?.actions.first?.isPrimary, true)
    }

    func testPathReturningHidesTheBannerAtOnce() {
        var t = LinkStatusTracker(now: 0)
        t.pathChanged(satisfied: false, now: 10)
        t.tick(now: 50)
        t.pathChanged(satisfied: true, now: 60)
        XCTAssertEqual(t.state, .healthy)
        XCTAssertNil(t.banner(transport: .mosh))
        XCTAssertEqual(t.lastHealthyAt, 60)
    }

    func testSwipeAwayHidesUntilTheStateChanges() {
        var t = LinkStatusTracker(now: 0)
        t.pathChanged(satisfied: false, now: 0)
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
        t.dismiss()
        t.pathChanged(satisfied: true, now: 5)
        t.pathChanged(satisfied: false, now: 9)
        XCTAssertEqual(t.banner(transport: .mosh)?.text, "Reconnecting", "a new outage is shown again")
    }

    func testRepeatedUnsatisfiedReportsDoNotRestartTheOutage() {
        var t = LinkStatusTracker(now: 0)
        t.pathChanged(satisfied: false, now: 10)
        t.pathChanged(satisfied: false, now: 25)
        XCTAssertEqual(t.lastHealthyAt, 10)
        t.tick(now: 40)
        XCTAssertEqual(t.state, .lost, "measured from the first loss at 10")
    }

    func testServerOutputWhileOfflineIsNotProofOfHealth() {
        var t = LinkStatusTracker(now: 0)
        t.pathChanged(satisfied: false, now: 10)
        t.heardFromServer(now: 20)
        XCTAssertEqual(t.lastHealthyAt, 10)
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
