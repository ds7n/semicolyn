// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import SemicolynKit

final class SessionEndClassificationTests: XCTestCase {
    func testExitStatusZeroIsACleanExit() {
        XCTAssertEqual(classifySSHExit(exitStatus: 0, signal: nil, error: nil), .cleanExit)
    }

    func testNonZeroExitStatusIsNotAConnectionProblem() {
        XCTAssertEqual(classifySSHExit(exitStatus: 1, signal: nil, error: nil), .exitedWithStatus(1))
        XCTAssertEqual(classifySSHExit(exitStatus: 255, signal: nil, error: nil), .exitedWithStatus(255))
    }

    func testSignalIsReported() {
        XCTAssertEqual(classifySSHExit(exitStatus: nil, signal: "KILL", error: nil), .killedBySignal("KILL"))
    }

    func testTransportErrorWinsOverAnythingElse() {
        XCTAssertEqual(classifySSHExit(exitStatus: 0, signal: "TERM", error: "broken pipe"),
                       .connectionLost(detail: "broken pipe"))
    }

    func testClosedWithNoStatusAtAllMeansTheLinkWentAway() {
        XCTAssertEqual(classifySSHExit(exitStatus: nil, signal: nil, error: nil), .connectionLost(detail: nil))
    }

    func testEmptyErrorAndSignalStringsAreIgnored() {
        XCTAssertEqual(classifySSHExit(exitStatus: 0, signal: "", error: ""), .cleanExit)
    }

    func testMoshNoReasonIsClean() {
        XCTAssertEqual(classifyMoshEnd(reason: nil), .cleanExit)
        XCTAssertEqual(classifyMoshEnd(reason: "  \n"), .cleanExit)
    }

    func testMoshReasonIsKeptSoTheCrashCanBeExplained() {
        XCTAssertEqual(classifyMoshEnd(reason: " Network error \n"), .moshCrashed(reason: "Network error"))
    }
}

final class SessionEndedBannerTests: XCTestCase {
    func testCleanExitIsNeutralAndNotAnAlarm() {
        let b = sessionEndedBanner(.cleanExit)
        XCTAssertEqual(b.text, "Session ended")
        XCTAssertEqual(b.severity, .neutral)
    }

    func testNonZeroExitIsStillNeutral() {
        let b = sessionEndedBanner(.exitedWithStatus(2))
        XCTAssertEqual(b.text, "Session ended (exit 2)")
        XCTAssertEqual(b.severity, .neutral)
    }

    func testSignalIsAWarning() {
        let b = sessionEndedBanner(.killedBySignal("HUP"))
        XCTAssertEqual(b.text, "Session ended by signal HUP")
        XCTAssertEqual(b.severity, .warning)
    }

    func testLostConnectionIsRed() {
        let b = sessionEndedBanner(.connectionLost(detail: "secret internals"))
        XCTAssertEqual(b.text, "Connection lost")
        XCTAssertEqual(b.severity, .error)
    }

    func testMoshCrashShowsTheCapturedReason() {
        let b = sessionEndedBanner(.moshCrashed(reason: "Network error: bad key"))
        XCTAssertEqual(b.text, "Mosh stopped: Network error: bad key")
        XCTAssertEqual(b.severity, .error)
    }

    func testVeryLongMoshReasonIsCapped() {
        let b = sessionEndedBanner(.moshCrashed(reason: String(repeating: "x", count: 500)))
        XCTAssertEqual(b.text, "Mosh stopped: " + String(repeating: "x", count: 200) + "...")
    }

    func testEveryEndedBannerPersistsAndOffersReconnectAndClose() {
        let kinds: [SessionEndKind] = [.cleanExit, .exitedWithStatus(1), .killedBySignal("KILL"),
                                       .connectionLost(detail: nil), .moshCrashed(reason: "x")]
        for kind in kinds {
            let b = sessionEndedBanner(kind)
            XCTAssertFalse(b.isDismissible, "\(kind)")
            XCTAssertNil(b.autoDismissAfter, "\(kind)")
            XCTAssertEqual(b.actions.map(\.id), [BannerActionID.reconnect, BannerActionID.close], "\(kind)")
            XCTAssertEqual(b.priority, BannerSlot.sessionEndedPriority, "\(kind)")
        }
    }

    func testEndedOutranksEveryOtherBanner() {
        XCTAssertGreaterThan(BannerSlot.sessionEndedPriority, BannerSlot.connectionStatusPriority)
        XCTAssertGreaterThan(BannerSlot.connectionStatusPriority, BannerSlot.moshFallbackPriority)
        XCTAssertGreaterThan(BannerSlot.moshFallbackPriority, BannerSlot.resumeNoticePriority)
        XCTAssertGreaterThan(BannerSlot.resumeNoticePriority, BannerSlot.tmuxDegradedPriority)
    }
}

final class DegradeBannerTests: XCTestCase {
    func testTurningTmuxOffOnPurposeGetsNoBanner() {
        XCTAssertNil(degradeBanner(.optedOut))
    }

    func testNotFoundNamesTheFix() {
        let b = degradeBanner(.tmuxNotFound)
        XCTAssertEqual(b?.text, "tmux isn't installed on this host, so you're in a plain shell. "
                       + "Install tmux 3.0 or newer to get windows and panes.")
        XCTAssertEqual(b?.severity, .warning)
    }

    func testTooOldNamesTheVersion() {
        XCTAssertEqual(degradeBanner(.tooOld(TmuxVersion(major: 2, minor: 9)))?.text,
                       "tmux 2.9 is too old (3.0 or newer is needed), so you're in a plain shell.")
    }

    func testCouldNotStartPointsAtTheSessionName() {
        XCTAssertEqual(degradeBanner(.couldNotStart)?.text,
                       "Couldn't start tmux. Check the session name in this host's settings. You're in a plain shell.")
    }

    func testStaysLongerThanFourSecondsAndCanBeDismissed() {
        let b = degradeBanner(.tmuxNotFound)
        XCTAssertEqual(b?.autoDismissAfter, 10)
        XCTAssertEqual(b?.isDismissible, true)
    }
}

final class OtherBannerTests: XCTestCase {
    func testMoshFallbackCarriesItsReasonUntilDismissed() {
        let b = moshFallbackBanner(text: "why")
        XCTAssertEqual(b.text, "why")
        XCTAssertNil(b.autoDismissAfter)
        XCTAssertTrue(b.isDismissible)
        XCTAssertEqual(b.id, BannerSlot.moshFallback)
    }

    func testLostSessionNoticeSaysWhatHappenedAndWhetherTmuxKeptTheWork() {
        XCTAssertEqual(lostSessionNotice(tmuxSessionName: nil).text,
                       "Your previous session was no longer running, so this is a new one. "
                       + "Anything that was running in it is gone.")
        XCTAssertEqual(lostSessionNotice(tmuxSessionName: "main").text,
                       "Your previous session was no longer running, so this is a new connection. "
                       + "It reattached your tmux session.")
        XCTAssertEqual(lostSessionNotice(tmuxSessionName: nil).autoDismissAfter, 15)
    }
}

final class NoticeBannerTests: XCTestCase {
    func testShortNoticeStaysAtLeastFourSeconds() {
        XCTAssertEqual(noticeSeconds(for: ""), 4)
        XCTAssertEqual(noticeSeconds(for: "Copied"), 4)
    }

    func testLongNoticeGetsTimeToReadAndIsCapped() {
        // 140 characters: 2 + 140/14 = 12, exactly the cap.
        XCTAssertEqual(noticeSeconds(for: String(repeating: "a", count: 140)), 12)
        XCTAssertEqual(noticeSeconds(for: String(repeating: "a", count: 1000)), 12)
        // 98 characters: 2 + 7 = 9.
        XCTAssertEqual(noticeSeconds(for: String(repeating: "a", count: 98)), 9)
    }

    func testTwoSentenceHostKeyNoteOutlastsTheOldTwoAndAHalfSeconds() {
        let text = "This server's key changed since you last connected. It was not trusted."
        XCTAssertGreaterThan(noticeSeconds(for: text), 2.5)
    }

    func testNoticeBannerIsNeutralDismissibleAndTimed() {
        let b = noticeBanner("Copied")
        XCTAssertEqual(b.id, BannerSlot.notice)
        XCTAssertEqual(b.severity, .neutral)
        XCTAssertTrue(b.isDismissible)
        XCTAssertEqual(b.autoDismissAfter, 4)
        XCTAssertEqual(b.text, "Copied")
    }
}
