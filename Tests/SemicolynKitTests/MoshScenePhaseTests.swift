// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import SemicolynKit

/// When a scene-phase change suspends a live Mosh session: on leaving the foreground,
/// except for a prompt the app raised itself or a session with no resume record yet.
final class MoshScenePhaseTests: XCTestCase {
    private func action(_ old: AppScenePhase, _ new: AppScenePhase,
                        prompt: Bool = false, record: Bool = true) -> MoshPhaseAction {
        moshPhaseAction(from: old, to: new, appRaisedPromptActive: prompt, resumeRecordSaved: record)
    }

    // MARK: - Leaving the foreground (no app prompt, resume record saved)

    // The app switcher / Control Center / a call: active -> inactive suspends (save early).
    func testActiveToInactiveSuspends() {
        XCTAssertEqual(action(.active, .inactive), .suspend)
    }

    func testInactiveToBackgroundSuspends() {
        XCTAssertEqual(action(.inactive, .background), .suspend)
    }

    func testActiveToBackgroundSuspends() {
        XCTAssertEqual(action(.active, .background), .suspend)
    }

    // MARK: - Not leaving

    func testReturningToActiveDoesNothing() {
        XCTAssertEqual(action(.inactive, .active), MoshPhaseAction.none)
        XCTAssertEqual(action(.background, .active), MoshPhaseAction.none)
    }

    // background -> inactive is the way back in, not out.
    func testBackgroundToInactiveDoesNothing() {
        XCTAssertEqual(action(.background, .inactive), MoshPhaseAction.none)
    }

    func testSamePhaseDoesNothing() {
        XCTAssertEqual(action(.active, .active), MoshPhaseAction.none)
        XCTAssertEqual(action(.inactive, .inactive), MoshPhaseAction.none)
    }

    // MARK: - App-raised prompt (Face ID for a key)

    // The prompt's own .inactive must not tear down the session it signs in for.
    func testAppRaisedPromptKeepsSessionRunningOnInactive() {
        XCTAssertEqual(action(.active, .inactive, prompt: true), .keepRunning(.appRaisedPrompt))
    }

    // Really leaving (to the background) still suspends, prompt or not.
    func testAppRaisedPromptStillSuspendsOnBackground() {
        XCTAssertEqual(action(.inactive, .background, prompt: true), .suspend)
        XCTAssertEqual(action(.active, .background, prompt: true), .suspend)
    }

    func testAppRaisedPromptOnReturnDoesNothing() {
        XCTAssertEqual(action(.inactive, .active, prompt: true), MoshPhaseAction.none)
    }

    // MARK: - No resume record yet (a first connect before its first frame)

    func testNoResumeRecordKeepsConnectRunningOnInactive() {
        XCTAssertEqual(action(.active, .inactive, record: false), .keepRunning(.noResumeRecord))
    }

    func testNoResumeRecordKeepsConnectRunningOnBackground() {
        XCTAssertEqual(action(.inactive, .background, record: false), .keepRunning(.noResumeRecord))
        XCTAssertEqual(action(.active, .background, record: false), .keepRunning(.noResumeRecord))
    }

    // No record wins over the prompt reason: there is nothing to come back to either way.
    func testNoResumeRecordWinsOverPrompt() {
        XCTAssertEqual(action(.active, .inactive, prompt: true, record: false), .keepRunning(.noResumeRecord))
    }

    func testNoResumeRecordNotLeavingDoesNothing() {
        XCTAssertEqual(action(.inactive, .active, record: false), MoshPhaseAction.none)
    }

    // A re-home of a saved session has its record before its own first frame: leaving
    // then still suspends (the record and saved state bring it back), while an app
    // prompt keeps it running as for any session.
    func testReHomeWithSavedRecordStillSuspendsBeforeItsFirstFrame() {
        XCTAssertEqual(action(.active, .inactive, record: true), .suspend)
        XCTAssertEqual(action(.inactive, .background, record: true), .suspend)
        XCTAssertEqual(action(.active, .inactive, prompt: true, record: true), .keepRunning(.appRaisedPrompt))
    }

    // MARK: - Log labels

    func testDescriptionsForTheDecisionLog() {
        XCTAssertEqual(MoshPhaseAction.none.description, "none")
        XCTAssertEqual(MoshPhaseAction.suspend.description, "suspend")
        XCTAssertEqual(MoshPhaseAction.keepRunning(.appRaisedPrompt).description, "keepRunning(appRaisedPrompt)")
        XCTAssertEqual(MoshPhaseAction.keepRunning(.noResumeRecord).description, "keepRunning(noResumeRecord)")
    }

    // MARK: - AppRaisedPromptCounter

    func testCounterStartsInactive() {
        let counter = AppRaisedPromptCounter()
        XCTAssertEqual(counter.open, 0)
        XCTAssertFalse(counter.isActive)
    }

    func testCounterActiveWhileAnyPromptOpen() {
        var counter = AppRaisedPromptCounter()
        counter.begin()
        XCTAssertEqual(counter.open, 1)
        XCTAssertTrue(counter.isActive)
        counter.begin()
        counter.end()
        XCTAssertEqual(counter.open, 1)
        XCTAssertTrue(counter.isActive)   // one still up
        counter.end()
        XCTAssertEqual(counter.open, 0)
        XCTAssertFalse(counter.isActive)
    }

    // An unmatched end never goes negative (which would hide the next prompt).
    func testCounterEndAtZeroStaysZero() {
        var counter = AppRaisedPromptCounter()
        counter.end()
        XCTAssertEqual(counter.open, 0)
        counter.begin()
        XCTAssertEqual(counter.open, 1)
        XCTAssertTrue(counter.isActive)
    }
}
