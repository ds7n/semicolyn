// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import SemicolynKit

final class TmuxControlRecoveryTests: XCTestCase {
    private let tooOldTail = "usage: attach-session [-dErx] [-c working-directory] [-f flags] [-t target-session]\n"

    // MARK: - deadlines

    func testDeadlineValues() {
        XCTAssertEqual(TmuxControlDeadlines.readySeconds, 10)
        XCTAssertEqual(TmuxControlDeadlines.replySeconds, 6)
    }

    // MARK: - reply check (boundary at replySeconds)

    func testReplyCheckIdleWithNothingWaiting() {
        XCTAssertEqual(tmuxControlReplyCheck(oldestSentAt: nil, now: 100), .idle)
    }

    func testReplyCheckJustSentWaitsTheWholeDeadline() {
        XCTAssertEqual(tmuxControlReplyCheck(oldestSentAt: 100, now: 100), .wait(seconds: 6))
    }

    func testReplyCheckJustBeforeDeadlineWaitsTheRest() {
        XCTAssertEqual(tmuxControlReplyCheck(oldestSentAt: 100, now: 105.5), .wait(seconds: 0.5))
    }

    func testReplyCheckAtDeadlineIsOverdue() {
        XCTAssertEqual(tmuxControlReplyCheck(oldestSentAt: 100, now: 106), .overdue)
    }

    func testReplyCheckPastDeadlineIsOverdue() {
        XCTAssertEqual(tmuxControlReplyCheck(oldestSentAt: 100, now: 107), .overdue)
    }

    // MARK: - attach unsupported (tmux < 3.2)

    func testUsageErrorMeansAttachUnsupported() {
        XCTAssertTrue(tmuxControlAttachUnsupported(stderrTail: tooOldTail))
    }

    func testOtherAttachFailuresAreNotUnsupported() {
        XCTAssertFalse(tmuxControlAttachUnsupported(stderrTail: "can't find session: =main\n"))
        XCTAssertFalse(tmuxControlAttachUnsupported(stderrTail: "no server running on /tmp/tmux-1000/default\n"))
        XCTAssertFalse(tmuxControlAttachUnsupported(stderrTail: ""))
        XCTAssertFalse(tmuxControlAttachUnsupported(stderrTail: nil))
    }

    // MARK: - restart policy: backoff and cap

    func testFreshPolicyRetriesAfterOneSecond() {
        var policy = TmuxControlRestartPolicy()
        XCTAssertEqual(policy.noteLoss(.readyTimeout), .retry(afterSeconds: 1))
        XCTAssertNil(policy.unavailable)
    }

    /// Backoff 1, 2, 3, 3, 3 s while attempts are left; the loss after the fifth
    /// attempt gives up for good.
    func testBackoffThenGiveUpAtTheCap() {
        var policy = TmuxControlRestartPolicy()
        var delays: [TmuxControlRestartPolicy.Decision] = []
        delays.append(policy.noteLoss(.closed(exitStatus: 0, stderrTail: nil)))
        for _ in 1...TmuxControlRestartPolicy.maxAttempts {
            XCTAssertTrue(policy.beginAttempt())
            delays.append(policy.noteLoss(.closed(exitStatus: 1, stderrTail: nil)))
        }
        XCTAssertEqual(delays, [
            .retry(afterSeconds: 1), .retry(afterSeconds: 2), .retry(afterSeconds: 3),
            .retry(afterSeconds: 3), .retry(afterSeconds: 3), .giveUp(.retriesExhausted),
        ])
        XCTAssertEqual(policy.attempts, 5)
        XCTAssertEqual(policy.unavailable, .retriesExhausted)
    }

    func testBeginAttemptAllowsExactlyMaxAttempts() {
        var policy = TmuxControlRestartPolicy()
        for n in 1...TmuxControlRestartPolicy.maxAttempts {
            XCTAssertTrue(policy.beginAttempt(), "attempt \(n)")
            XCTAssertEqual(policy.attempts, n)
        }
        XCTAssertFalse(policy.beginAttempt())
        XCTAssertEqual(policy.attempts, TmuxControlRestartPolicy.maxAttempts)
    }

    func testMaxAttemptsIsFive() {
        XCTAssertEqual(TmuxControlRestartPolicy.maxAttempts, 5)
    }

    /// Below the cap a loss still retries; at it the same loss gives up.
    func testLossJustBelowAndAtTheCap() {
        var below = TmuxControlRestartPolicy()
        for _ in 1..<TmuxControlRestartPolicy.maxAttempts { _ = below.beginAttempt() }
        XCTAssertEqual(below.noteLoss(.openFailed), .retry(afterSeconds: 3))
        var at = below
        _ = at.beginAttempt()
        XCTAssertEqual(at.noteLoss(.openFailed), .giveUp(.retriesExhausted))
    }

    // MARK: - restart policy: losses no retry can fix

    func testSignInFailureGivesUpAtOnce() {
        var refused = TmuxControlRestartPolicy()
        XCTAssertEqual(refused.noteLoss(.signInFailed(cancelled: false)), .giveUp(.signInFailed))
        var cancelled = TmuxControlRestartPolicy()
        XCTAssertEqual(cancelled.noteLoss(.signInFailed(cancelled: true)), .giveUp(.signInFailed))
        XCTAssertEqual(cancelled.attempts, 0)
    }

    func testUnknownAppSessionGivesUpAtOnce() {
        var policy = TmuxControlRestartPolicy()
        XCTAssertEqual(policy.noteLoss(.appSessionUnknown), .giveUp(.appSessionUnknown))
        XCTAssertEqual(policy.unavailable, .appSessionUnknown)
    }

    func testUsageErrorCloseGivesUpAsTooOld() {
        var policy = TmuxControlRestartPolicy()
        XCTAssertEqual(policy.noteLoss(.closed(exitStatus: 1, stderrTail: tooOldTail)), .giveUp(.tmuxTooOld))
    }

    func testOtherCloseWithStderrRetries() {
        var policy = TmuxControlRestartPolicy()
        XCTAssertEqual(policy.noteLoss(.closed(exitStatus: 1, stderrTail: "can't find session: =main\n")),
                       .retry(afterSeconds: 1))
    }

    func testEveryRecoverableLossRetries() {
        for loss: TmuxControlLoss in [.closed(exitStatus: nil, stderrTail: nil), .openFailed, .readyTimeout, .replyTimeout] {
            var policy = TmuxControlRestartPolicy()
            XCTAssertEqual(policy.noteLoss(loss), .retry(afterSeconds: 1), "\(loss)")
        }
    }

    // MARK: - restart policy: after giving up

    /// The give-up is said once: later losses and attempts do nothing.
    func testAfterGiveUpLossesAreIgnoredAndAttemptsRefused() {
        var policy = TmuxControlRestartPolicy()
        XCTAssertEqual(policy.noteLoss(.appSessionUnknown), .giveUp(.appSessionUnknown))
        XCTAssertEqual(policy.noteLoss(.readyTimeout), .ignore)
        XCTAssertEqual(policy.noteLoss(.signInFailed(cancelled: false)), .ignore)
        XCTAssertFalse(policy.beginAttempt())
        XCTAssertEqual(policy.attempts, 0)
        XCTAssertEqual(policy.unavailable, .appSessionUnknown)
    }

    func testNoteReadyClearsStreakAndGiveUp() {
        var policy = TmuxControlRestartPolicy()
        _ = policy.beginAttempt(); _ = policy.beginAttempt()
        _ = policy.noteLoss(.signInFailed(cancelled: false))
        policy.noteReady()
        XCTAssertEqual(policy.attempts, 0)
        XCTAssertNil(policy.unavailable)
        XCTAssertEqual(policy.noteLoss(.readyTimeout), .retry(afterSeconds: 1))
    }

    func testResetGivesAFullSetOfAttemptsAgain() {
        var policy = TmuxControlRestartPolicy()
        for _ in 1...TmuxControlRestartPolicy.maxAttempts { _ = policy.beginAttempt() }
        XCTAssertEqual(policy.noteLoss(.readyTimeout), .giveUp(.retriesExhausted))
        policy.reset()
        XCTAssertEqual(policy.attempts, 0)
        XCTAssertNil(policy.unavailable)
        XCTAssertTrue(policy.beginAttempt())
    }

    /// No reconnect makes an old tmux new: `reset` keeps that give-up (and its notice
    /// is not repeated).
    func testResetKeepsTooOld() {
        var policy = TmuxControlRestartPolicy()
        _ = policy.noteLoss(.closed(exitStatus: 1, stderrTail: tooOldTail))
        policy.reset()
        XCTAssertEqual(policy.unavailable, .tmuxTooOld)
        XCTAssertFalse(policy.beginAttempt())
        XCTAssertEqual(policy.noteLoss(.readyTimeout), .ignore)
    }

    // MARK: - restart policy: foreground edge

    /// A foreground blip mid-streak changes nothing: the streak keeps its count, so the
    /// cap still ends it after the same number of attempts.
    func testForegroundMidStreakKeepsTheStreak() {
        var policy = TmuxControlRestartPolicy()
        for _ in 1...3 { _ = policy.beginAttempt() }
        XCTAssertFalse(policy.noteForeground())
        XCTAssertEqual(policy.attempts, 3)
        XCTAssertNil(policy.unavailable)
    }

    /// At the cap but not yet given up (the last attempt still running): not a give-up,
    /// so no new attempts.
    func testForegroundAtTheCapBeforeGiveUpAddsNoAttempts() {
        var policy = TmuxControlRestartPolicy()
        for _ in 1...TmuxControlRestartPolicy.maxAttempts { _ = policy.beginAttempt() }
        XCTAssertFalse(policy.noteForeground())
        XCTAssertFalse(policy.beginAttempt())
        XCTAssertEqual(policy.attempts, 5)
    }

    func testForegroundOnAFreshPolicyDoesNothing() {
        var policy = TmuxControlRestartPolicy()
        XCTAssertFalse(policy.noteForeground())
        XCTAssertEqual(policy.attempts, 0)
        XCTAssertNil(policy.unavailable)
    }

    /// After giving up (any reason a retry can't fix, or the cap), the foreground starts
    /// over: a full set of attempts, and a loss retries again.
    func testForegroundAfterGiveUpStartsOver() {
        let losses: [TmuxControlLoss] = [.signInFailed(cancelled: false), .signInFailed(cancelled: true),
                                         .appSessionUnknown]
        for loss in losses {
            var policy = TmuxControlRestartPolicy()
            _ = policy.noteLoss(loss)
            XCTAssertTrue(policy.noteForeground(), "\(loss)")
            XCTAssertNil(policy.unavailable, "\(loss)")
            XCTAssertEqual(policy.noteLoss(.readyTimeout), .retry(afterSeconds: 1), "\(loss)")
        }
        var exhausted = TmuxControlRestartPolicy()
        for _ in 1...TmuxControlRestartPolicy.maxAttempts { _ = exhausted.beginAttempt() }
        XCTAssertEqual(exhausted.noteLoss(.openFailed), .giveUp(.retriesExhausted))
        XCTAssertTrue(exhausted.noteForeground())
        XCTAssertEqual(exhausted.attempts, 0)
        XCTAssertNil(exhausted.unavailable)
        for n in 1...TmuxControlRestartPolicy.maxAttempts { XCTAssertTrue(exhausted.beginAttempt(), "attempt \(n)") }
        XCTAssertFalse(exhausted.beginAttempt())
    }

    /// A second foreground right after the first is a blip: nothing more to start over.
    func testSecondForegroundAfterStartingOverDoesNothing() {
        var policy = TmuxControlRestartPolicy()
        _ = policy.noteLoss(.appSessionUnknown)
        XCTAssertTrue(policy.noteForeground())
        _ = policy.beginAttempt()
        XCTAssertFalse(policy.noteForeground())
        XCTAssertEqual(policy.attempts, 1)
    }

    /// No foreground makes an old tmux new.
    func testForegroundKeepsTooOld() {
        var policy = TmuxControlRestartPolicy()
        _ = policy.noteLoss(.closed(exitStatus: 1, stderrTail: tooOldTail))
        XCTAssertFalse(policy.noteForeground())
        XCTAssertEqual(policy.unavailable, .tmuxTooOld)
        XCTAssertFalse(policy.beginAttempt())
    }

    // MARK: - notice

    func testNoticeCopyPerReason() {
        XCTAssertEqual(tmuxGesturesUnavailableNotice(.retriesExhausted),
                       "Can't reach tmux, so gestures are off for now.")
        XCTAssertEqual(tmuxGesturesUnavailableNotice(.signInFailed),
                       "Couldn't sign in for tmux gestures, so they're off for now.")
        XCTAssertEqual(tmuxGesturesUnavailableNotice(.appSessionUnknown),
                       "Couldn't tell which tmux session is this app's, so gestures are off.")
        XCTAssertEqual(tmuxGesturesUnavailableNotice(.tmuxTooOld),
                       "Gestures need tmux 3.2 or newer on this host.")
    }

    // MARK: - network path change

    private func path(_ satisfied: Bool, _ interface: String?) -> NetworkPathSnapshot {
        NetworkPathSnapshot(satisfied: satisfied, primaryInterface: interface)
    }

    func testFirstPathReportNeverRestarts() {
        XCTAssertFalse(tmuxControlShouldRestart(afterPathChangeFrom: nil, to: path(true, "en0")))
    }

    func testNetworkComingBackRestarts() {
        XCTAssertTrue(tmuxControlShouldRestart(afterPathChangeFrom: path(false, nil), to: path(true, "en0")))
    }

    func testInterfaceChangeRestarts() {
        XCTAssertTrue(tmuxControlShouldRestart(afterPathChangeFrom: path(true, "en0"), to: path(true, "pdp_ip0")))
    }

    func testSamePathDoesNotRestart() {
        XCTAssertFalse(tmuxControlShouldRestart(afterPathChangeFrom: path(true, "en0"), to: path(true, "en0")))
    }

    func testLosingTheNetworkDoesNotRestart() {
        XCTAssertFalse(tmuxControlShouldRestart(afterPathChangeFrom: path(true, "en0"), to: path(false, nil)))
        XCTAssertFalse(tmuxControlShouldRestart(afterPathChangeFrom: path(false, nil), to: path(false, nil)))
    }
}
