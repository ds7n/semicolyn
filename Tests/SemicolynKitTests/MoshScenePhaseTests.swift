// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import SemicolynKit

/// When a scene-phase change suspends a live Mosh session: on leaving the foreground,
/// except for a prompt the app raised itself or a session with no first frame yet.
final class MoshScenePhaseTests: XCTestCase {
    private func action(_ old: AppScenePhase, _ new: AppScenePhase,
                        prompt: Bool = false, firstFrame: Bool = true) -> MoshPhaseAction {
        moshPhaseAction(from: old, to: new, appRaisedPromptActive: prompt, firstFrameSeen: firstFrame)
    }

    // MARK: - Leaving the foreground (no app prompt, first frame seen)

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

    // MARK: - No first frame yet (no resume record)

    func testNoFirstFrameKeepsConnectRunningOnInactive() {
        XCTAssertEqual(action(.active, .inactive, firstFrame: false), .keepRunning(.noFirstFrame))
    }

    func testNoFirstFrameKeepsConnectRunningOnBackground() {
        XCTAssertEqual(action(.inactive, .background, firstFrame: false), .keepRunning(.noFirstFrame))
    }

    // No first frame wins over the prompt reason: there is nothing to save either way.
    func testNoFirstFrameWinsOverPrompt() {
        XCTAssertEqual(action(.active, .inactive, prompt: true, firstFrame: false), .keepRunning(.noFirstFrame))
    }

    func testNoFirstFrameNotLeavingDoesNothing() {
        XCTAssertEqual(action(.inactive, .active, firstFrame: false), MoshPhaseAction.none)
    }

    // MARK: - Log labels

    func testDescriptionsForTheDecisionLog() {
        XCTAssertEqual(MoshPhaseAction.none.description, "none")
        XCTAssertEqual(MoshPhaseAction.suspend.description, "suspend")
        XCTAssertEqual(MoshPhaseAction.keepRunning(.appRaisedPrompt).description, "keepRunning(appRaisedPrompt)")
        XCTAssertEqual(MoshPhaseAction.keepRunning(.noFirstFrame).description, "keepRunning(noFirstFrame)")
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
