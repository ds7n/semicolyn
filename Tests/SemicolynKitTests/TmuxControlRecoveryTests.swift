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

    /// tmux 3.0 and 3.1 have no `attach -f` and print a control client's parse error
    /// to stdout, with the pre-3.2 usage text (no `[-f flags]`).
    private let preThreeTwoStdout = "usage: attach-session [-dErx] [-c working-directory] [-t target-session]\n"

    func testUsageErrorOnPreReadyStdoutMeansAttachUnsupported() {
        XCTAssertTrue(tmuxControlAttachUnsupported(stderrTail: nil, preReadyOutput: preThreeTwoStdout))
        XCTAssertTrue(tmuxControlAttachUnsupported(stderrTail: "", preReadyOutput: preThreeTwoStdout))
    }

    func testUsageErrorInsideAReplyBlockOnStdoutCounts() {
        let wrapped = "%begin 1700000000 1 0\n" + preThreeTwoStdout + "%error 1700000000 1 0\n"
        XCTAssertTrue(tmuxControlAttachUnsupported(stderrTail: nil, preReadyOutput: wrapped))
    }

    func testUsageErrorWithCRLFOnStdoutCounts() {
        XCTAssertTrue(tmuxControlAttachUnsupported(
            stderrTail: nil, preReadyOutput: "usage: attach-session [-dErx] [-t target-session]\r\n"))
    }

    func testOtherPreReadyStdoutIsNotUnsupported() {
        let probe = "%begin 1700000000 1 1\nsemicolyn-ctl-ready\n%end 1700000000 1 1\n%session-changed $1 main\n"
        XCTAssertFalse(tmuxControlAttachUnsupported(stderrTail: nil, preReadyOutput: probe))
        XCTAssertFalse(tmuxControlAttachUnsupported(stderrTail: nil, preReadyOutput: "can't find session: =main\n"))
        XCTAssertFalse(tmuxControlAttachUnsupported(stderrTail: nil, preReadyOutput: ""))
        XCTAssertFalse(tmuxControlAttachUnsupported(stderrTail: nil, preReadyOutput: nil))
    }

    func testUsageTextNotAtLineStartIsNotUnsupported() {
        // A notification that merely carries the words (a renamed window) is not the error.
        XCTAssertFalse(tmuxControlAttachUnsupported(
            stderrTail: nil, preReadyOutput: "%window-renamed @1 usage: attach-session\n"))
        XCTAssertFalse(tmuxControlAttachUnsupported(
            stderrTail: "tmux: usage: attach-session\n", preReadyOutput: nil))
    }

    func testUsageErrorForAnotherCommandIsNotUnsupported() {
        XCTAssertFalse(tmuxControlAttachUnsupported(
            stderrTail: nil, preReadyOutput: "usage: display-message [-aIpv] [-c target-client]\n"))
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

    func testUsageErrorOnPreReadyStdoutGivesUpAsTooOld() {
        var policy = TmuxControlRestartPolicy()
        let loss = TmuxControlLoss.closed(exitStatus: 1, stderrTail: nil, preReadyOutput: preThreeTwoStdout)
        XCTAssertEqual(policy.noteLoss(loss), .giveUp(.tmuxTooOld))
        XCTAssertEqual(policy.unavailable, .tmuxTooOld)
    }

    func testCloseWithOnlyProbeOutputBeforeReadyRetries() {
        var policy = TmuxControlRestartPolicy()
        let loss = TmuxControlLoss.closed(exitStatus: 0, stderrTail: nil, preReadyOutput: "%exit\n")
        XCTAssertEqual(policy.noteLoss(loss), .retry(afterSeconds: 1))
        XCTAssertNil(policy.unavailable)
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

    // MARK: - restart policy: gestures after giving up

    /// A policy whose reconnects ran out (`retriesExhausted`).
    private func exhaustedPolicy() -> TmuxControlRestartPolicy {
        var policy = TmuxControlRestartPolicy()
        for _ in 1...TmuxControlRestartPolicy.maxAttempts { _ = policy.beginAttempt() }
        XCTAssertEqual(policy.noteLoss(.openFailed), .giveUp(.retriesExhausted))
        return policy
    }

    func testGestureRetrySecondsIsThirty() {
        XCTAssertEqual(TmuxControlRestartPolicy.gestureRetrySeconds, 30)
    }

    /// While the channel may still recover, a gesture's attempt is an ordinary one: it
    /// counts toward the cap and is refused at it.
    func testGestureAttemptBeforeGiveUpCountsTowardTheCap() {
        var policy = TmuxControlRestartPolicy()
        for n in 1...TmuxControlRestartPolicy.maxAttempts {
            XCTAssertTrue(policy.beginGestureAttempt(now: Double(n)), "attempt \(n)")
            XCTAssertEqual(policy.attempts, n)
        }
        XCTAssertFalse(policy.beginGestureAttempt(now: 100))
        XCTAssertEqual(policy.attempts, 5)
        XCTAssertNil(policy.lastGestureAttemptAt)
    }

    /// After the reconnects ran out, a gesture forces one attempt at once, then at most
    /// one per 30 s: refused just under 30 s after the last, allowed at exactly 30 s.
    func testGestureAfterRetriesExhaustedForcesOneAttemptPerThirtySeconds() {
        var policy = exhaustedPolicy()
        XCTAssertTrue(policy.beginGestureAttempt(now: 100))
        XCTAssertEqual(policy.lastGestureAttemptAt, 100)
        XCTAssertFalse(policy.beginGestureAttempt(now: 100))
        XCTAssertFalse(policy.beginGestureAttempt(now: 129.999))
        XCTAssertEqual(policy.lastGestureAttemptAt, 100)
        XCTAssertTrue(policy.beginGestureAttempt(now: 130))
        XCTAssertEqual(policy.lastGestureAttemptAt, 130)
        XCTAssertFalse(policy.beginGestureAttempt(now: 159.5))
        XCTAssertTrue(policy.beginGestureAttempt(now: 160.001))
        // Still given up, and the streak count is untouched: only a ready ends it.
        XCTAssertEqual(policy.unavailable, .retriesExhausted)
        XCTAssertEqual(policy.attempts, 5)
        XCTAssertFalse(policy.beginAttempt())
    }

    /// Any other give-up never lets a gesture force an attempt, however long it waits.
    func testGestureNeverForcesAnAttemptAfterOtherGiveUps() {
        let losses: [(TmuxControlLoss, TmuxControlUnavailableReason)] = [
            (.signInFailed(cancelled: false), .signInFailed),
            (.signInFailed(cancelled: true), .signInFailed),
            (.appSessionUnknown, .appSessionUnknown),
            (.closed(exitStatus: 1, stderrTail: tooOldTail), .tmuxTooOld),
        ]
        for (loss, reason) in losses {
            var policy = TmuxControlRestartPolicy()
            XCTAssertEqual(policy.noteLoss(loss), .giveUp(reason), "\(loss)")
            XCTAssertFalse(policy.beginGestureAttempt(now: 0), "\(loss)")
            XCTAssertFalse(policy.beginGestureAttempt(now: 10_000), "\(loss)")
            XCTAssertNil(policy.lastGestureAttemptAt, "\(loss)")
            XCTAssertEqual(policy.attempts, 0, "\(loss)")
        }
    }

    /// A forced attempt that fails says nothing new and keeps the 30 s spacing.
    func testForcedAttemptFailureIsIgnored() {
        var policy = exhaustedPolicy()
        XCTAssertTrue(policy.beginGestureAttempt(now: 100))
        XCTAssertEqual(policy.noteLoss(.openFailed), .ignore)
        XCTAssertEqual(policy.noteLoss(.readyTimeout), .ignore)
        XCTAssertEqual(policy.unavailable, .retriesExhausted)
        XCTAssertFalse(policy.beginGestureAttempt(now: 129.9))
        XCTAssertTrue(policy.beginGestureAttempt(now: 130))
    }

    /// A forced attempt whose sign-in is refused or cancelled, or that finds the app
    /// session unknown or tmux too old, ends the forced attempts (no notice: `.ignore`),
    /// so a refused credential or a cancelled prompt is never tried again every 30 s.
    func testForcedAttemptUnrecoverableLossEndsForcedAttempts() {
        let losses: [(TmuxControlLoss, TmuxControlUnavailableReason)] = [
            (.signInFailed(cancelled: false), .signInFailed),
            (.signInFailed(cancelled: true), .signInFailed),
            (.appSessionUnknown, .appSessionUnknown),
            (.closed(exitStatus: 1, stderrTail: tooOldTail), .tmuxTooOld),
        ]
        for (loss, reason) in losses {
            var policy = exhaustedPolicy()
            XCTAssertTrue(policy.beginGestureAttempt(now: 100), "\(loss)")
            XCTAssertEqual(policy.noteLoss(loss), .ignore, "\(loss)")
            XCTAssertEqual(policy.unavailable, reason, "\(loss)")
            XCTAssertFalse(policy.beginGestureAttempt(now: 1_000), "\(loss)")
        }
    }

    /// A forced attempt that reaches ready brings gestures back with a full set of
    /// attempts, and a later give-up lets the first gesture force an attempt at once.
    func testForcedAttemptReadyBringsGesturesBack() {
        var policy = exhaustedPolicy()
        XCTAssertTrue(policy.beginGestureAttempt(now: 100))
        policy.noteReady()
        XCTAssertNil(policy.unavailable)
        XCTAssertEqual(policy.attempts, 0)
        XCTAssertNil(policy.lastGestureAttemptAt)
        XCTAssertEqual(policy.noteLoss(.readyTimeout), .retry(afterSeconds: 1))
        for _ in 1...TmuxControlRestartPolicy.maxAttempts { XCTAssertTrue(policy.beginAttempt()) }
        XCTAssertEqual(policy.noteLoss(.openFailed), .giveUp(.retriesExhausted))
        XCTAssertTrue(policy.beginGestureAttempt(now: 101))
        XCTAssertEqual(policy.lastGestureAttemptAt, 101)
    }

    /// Starting over (network path, foreground) forgets the last forced attempt.
    func testResetForgetsTheLastForcedAttempt() {
        var policy = exhaustedPolicy()
        XCTAssertTrue(policy.beginGestureAttempt(now: 100))
        policy.reset()
        XCTAssertNil(policy.lastGestureAttemptAt)
        XCTAssertNil(policy.unavailable)
        XCTAssertEqual(policy.attempts, 0)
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
