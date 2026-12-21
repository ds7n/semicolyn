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

    // The strings the bridge really produces (older builds wrapped them).
    private let bridgeWrapped = "Mosh failed: Network exception: fake failure  - using SSH"
    private let bridgeGeneric = "Mosh connection failed  - using SSH"

    func testMoshNilReasonIsClean() {
        XCTAssertEqual(classifyMoshEnd(reason: nil), .cleanExit)
    }

    func testMoshEmptyReasonIsAFailureWithNoMessage() {
        XCTAssertEqual(classifyMoshEnd(reason: ""), .moshCrashed(reason: ""))
    }

    func testMoshReasonIsKeptSoTheCrashCanBeExplained() {
        XCTAssertEqual(classifyMoshEnd(reason: "Network exception: fake failure"),
                       .moshCrashed(reason: "Network exception: fake failure"))
    }

    func testNormalizerStripsTheBridgeWrapper() {
        XCTAssertEqual(normalizeMoshReason(bridgeWrapped), "Network exception: fake failure")
        XCTAssertNil(normalizeMoshReason(bridgeGeneric))
        XCTAssertNil(normalizeMoshReason(nil))
        XCTAssertNil(normalizeMoshReason(" \n"))
        XCTAssertEqual(normalizeMoshReason("Network exception: fake failure"), "Network exception: fake failure")
        XCTAssertEqual(classifyMoshEnd(reason: bridgeWrapped), .moshCrashed(reason: "Network exception: fake failure"))
    }

    func testBridgeWrapperNeverReachesTheBanners() {
        XCTAssertEqual(sessionEndedBanner(classifyMoshEnd(reason: bridgeWrapped)).text,
                       "Mosh stopped: Network exception: fake failure")
        XCTAssertEqual(sessionEndedBanner(classifyMoshEnd(reason: bridgeGeneric)).text, "Mosh stopped unexpectedly")
        XCTAssertEqual(sessionEndedBanner(classifyMoshEnd(reason: "")).text, "Mosh stopped unexpectedly")
        XCTAssertEqual(moshFellBackToSSHText(detail: bridgeWrapped),
                       "Mosh couldn't connect (Network exception: fake failure), so this session is using SSH. "
                       + "Check that UDP ports 60000 to 61000 are open on the server.")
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

    func testEndedThenStatusThenFallbackAreTheOrderOnScreen() {
        var stack = BannerStack(maxVisible: 10)
        stack.post(degradeBanner(.tmuxNotFound)!)
        stack.post(noticeBanner("n"))
        stack.post(lostSessionNotice(tmuxSessionName: nil))
        stack.post(moshFallbackBanner(text: "m"))
        stack.post(SessionBanner(id: BannerSlot.connectionStatus, priority: BannerSlot.connectionStatusPriority,
                                 severity: .warning, text: "s"))
        stack.post(sessionEndedBanner(.cleanExit))
        XCTAssertEqual(stack.visible.map(\.id), [BannerSlot.sessionEnded, BannerSlot.connectionStatus,
                                                  BannerSlot.moshFallback, BannerSlot.resumeNotice,
                                                  BannerSlot.tmuxDegraded, BannerSlot.notice])
    }
}

final class DegradeBannerTests: XCTestCase {
    func testTurningTmuxOffOnPurposeGetsNoBanner() {
        XCTAssertNil(degradeBanner(.optedOut))
    }

    func testNotFoundNamesTheFix() {
        let b = degradeBanner(.tmuxNotFound)
        XCTAssertEqual(b?.text, "tmux isn't installed on this host, so you're in a plain shell. "
                       + "Install tmux 3.2 or newer to get windows and panes.")
        XCTAssertEqual(b?.severity, .warning)
    }

    func testTooOldNamesTheVersion() {
        XCTAssertEqual(degradeBanner(.tooOld(TmuxVersion(major: 2, minor: 9)))?.text,
                       "tmux 2.9 is too old (3.2 or newer is needed), so you're in a plain shell.")
    }

    /// Just below the 3.2 floor (Debian 11's 3.1c): the banner names that version and
    /// the floor.
    func testTooOldJustBelowTheFloorNamesBoth() {
        XCTAssertEqual(degradeBanner(.tooOld(TmuxVersion(major: 3, minor: 1)))?.text,
                       "tmux 3.1 is too old (3.2 or newer is needed), so you're in a plain shell.")
    }

    func testCouldNotStartPointsAtTheSessionName() {
        XCTAssertEqual(degradeBanner(.couldNotStart)?.text,
                       "Couldn't start tmux. Check the session name in this host's settings. You're in a plain shell.")
    }

    func testFailureBannersWithAFixPersistUntilDismissed() {
        for reason in [DegradeReason.tmuxNotFound, .tooOld(TmuxVersion(major: 2, minor: 8)), .couldNotStart] {
            let b = degradeBanner(reason)
            XCTAssertNil(b?.autoDismissAfter, "\(reason)")
            XCTAssertEqual(b?.isDismissible, true, "\(reason)")
        }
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
        XCTAssertEqual(lostSessionNotice(tmuxSessionName: nil).severity, .warning)
        XCTAssertEqual(lostSessionNotice(tmuxSessionName: nil).autoDismissAfter, 15)
        // tmux kept the work: a neutral note, up long enough to read.
        let kept = lostSessionNotice(tmuxSessionName: "main")
        XCTAssertEqual(kept.text, "Reconnected to tmux session main.")
        XCTAssertEqual(kept.severity, .neutral)
        XCTAssertEqual(kept.autoDismissAfter ?? 0, 2 + 33.0 / 14, accuracy: 1e-9)   // 33 chars, read time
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
