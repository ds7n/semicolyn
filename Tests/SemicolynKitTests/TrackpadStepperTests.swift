// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import SemicolynKit

/// The space-bar trackpad stepper. Velocities in comments are the smoothed
/// values (newest sample weighted 0.5); every slow move below stays under the
/// 80 pt/s gain threshold, so its gain is exactly 1.
final class TrackpadStepperTests: XCTestCase {

    /// A stepper that has begun at (0,0,t=0) and left the dead zone with
    /// (10,0,t=0.1) on the horizontal axis. Smoothed velocity afterwards: 50.
    private func armed(speed: Double = 1.0, allowsVertical: Bool = false) -> TrackpadStepper {
        var s = TrackpadStepper(speed: speed)
        s.begin(x: 0, y: 0, t: 0)
        XCTAssertEqual(s.move(x: 10, y: 0, t: 0.1, allowsVertical: allowsVertical), .none)
        return s
    }

    // MARK: TrackpadSpeed.clamped

    func testSpeedClampedInsideRangeIsUnchanged() {
        XCTAssertEqual(TrackpadSpeed.clamped(1.3), 1.3)
    }
    func testSpeedClampedBoundaries() {
        XCTAssertEqual(TrackpadSpeed.clamped(0.5), 0.5)
        XCTAssertEqual(TrackpadSpeed.clamped(0.49), 0.5)
        XCTAssertEqual(TrackpadSpeed.clamped(2.0), 2.0)
        XCTAssertEqual(TrackpadSpeed.clamped(2.01), 2.0)
    }
    func testSpeedClampedNonFiniteFallsBackToDefault() {
        XCTAssertEqual(TrackpadSpeed.clamped(.nan), 1.0)
        XCTAssertEqual(TrackpadSpeed.clamped(.infinity), 1.0)
        XCTAssertEqual(TrackpadSpeed.clamped(-.infinity), 1.0)
    }

    // MARK: TrackpadSpeed.resolve / shouldTick

    func testResolveMissingSettingIsDefaultNotSlowest() {
        XCTAssertEqual(TrackpadSpeed.resolve(stored: nil), 1.0)
    }
    func testResolveStoredValueIsClamped() {
        XCTAssertEqual(TrackpadSpeed.resolve(stored: 1.5), 1.5)
        XCTAssertEqual(TrackpadSpeed.resolve(stored: 0), 0.5)
        XCTAssertEqual(TrackpadSpeed.resolve(stored: 9), 2.0)
    }
    func testFirstTickAlwaysPlays() {
        XCTAssertTrue(TrackpadSpeed.shouldTick(now: 0, lastTick: nil))
    }
    func testTickThrottleBoundary() {
        XCTAssertFalse(TrackpadSpeed.shouldTick(now: 1.029, lastTick: 1.0))
        XCTAssertTrue(TrackpadSpeed.shouldTick(now: 1.03, lastTick: 1.0))
    }

    // MARK: gain(forVelocity:)

    func testGainIsOneAtOrBelowSlowVelocity() {
        XCTAssertEqual(TrackpadStepper.gain(forVelocity: 0), 1)
        XCTAssertEqual(TrackpadStepper.gain(forVelocity: 80), 1)
    }
    func testGainRisesJustAboveSlowVelocity() {
        let g = TrackpadStepper.gain(forVelocity: 81)
        XCTAssertEqual(g, 1 + 3 * (1.0 / 620.0), accuracy: 1e-12)
    }
    func testGainIsLinearAtMidpoint() {
        XCTAssertEqual(TrackpadStepper.gain(forVelocity: 390), 2.5, accuracy: 1e-12)
    }
    func testGainCapsAtMaxGain() {
        XCTAssertEqual(TrackpadStepper.gain(forVelocity: 699), 1 + 3 * (619.0 / 620.0), accuracy: 1e-12)
        XCTAssertEqual(TrackpadStepper.gain(forVelocity: 700), 4)
        XCTAssertEqual(TrackpadStepper.gain(forVelocity: 5000), 4)
    }

    // MARK: Lifecycle

    func testMoveBeforeBeginIsNone() {
        var s = TrackpadStepper()
        XCTAssertEqual(s.move(x: 500, y: 0, t: 1, allowsVertical: true), .none)
    }
    func testMoveAfterEndIsNone() {
        var s = armed()
        s.end()
        XCTAssertEqual(s.move(x: 200, y: 0, t: 1.1, allowsVertical: false), .none)
    }
    func testBeginResetsTheDeadZone() {
        var s = armed()
        XCTAssertEqual(s.move(x: 24, y: 0, t: 1.1, allowsVertical: false), TrackpadSteps(cols: 1, rows: 0))
        s.begin(x: 100, y: 0, t: 5)
        // 7pt from the new start point: back inside the dead zone.
        XCTAssertEqual(s.move(x: 107, y: 0, t: 6, allowsVertical: false), .none)
    }

    // MARK: Dead zone (BVA at 10pt)

    func testJustInsideDeadZoneSwallowsTheNextMove() {
        var s = TrackpadStepper()
        s.begin(x: 0, y: 0, t: 0)
        XCTAssertEqual(s.move(x: 9.9, y: 0, t: 0.1, allowsVertical: false), .none)
        // This move is the one that leaves the dead zone, so its 14pt do not count.
        XCTAssertEqual(s.move(x: 23.9, y: 0, t: 1.1, allowsVertical: false), .none)
    }
    func testAtDeadZoneEdgeTheNextMoveSteps() {
        var s = TrackpadStepper()
        s.begin(x: 0, y: 0, t: 0)
        XCTAssertEqual(s.move(x: 10, y: 0, t: 0.1, allowsVertical: false), .none)
        // v = 0.5*14 + 0.5*50 = 32 -> gain 1 -> 14/14 = 1 cell.
        XCTAssertEqual(s.move(x: 24, y: 0, t: 1.1, allowsVertical: false), TrackpadSteps(cols: 1, rows: 0))
    }
    func testDeadZoneIsMeasuredAsDistanceNotPerAxis() {
        var s = TrackpadStepper()
        s.begin(x: 0, y: 0, t: 0)
        // (6, 8) is exactly 10pt away although neither axis reaches 10.
        XCTAssertEqual(s.move(x: 6, y: 8, t: 0.1, allowsVertical: false), .none)
        XCTAssertEqual(s.move(x: 20, y: 8, t: 1.1, allowsVertical: false), TrackpadSteps(cols: 1, rows: 0))
    }

    // MARK: Remainder carry and reversal

    func testRemainderCarriesAcrossUpdates() {
        var s = armed()
        // Each 7pt slow move is half a cell.
        XCTAssertEqual(s.move(x: 17, y: 0, t: 1.1, allowsVertical: false).cols, 0)
        XCTAssertEqual(s.move(x: 24, y: 0, t: 2.1, allowsVertical: false).cols, 1)
        XCTAssertEqual(s.move(x: 31, y: 0, t: 3.1, allowsVertical: false).cols, 0)
        XCTAssertEqual(s.move(x: 38, y: 0, t: 4.1, allowsVertical: false).cols, 1)
    }
    func testLeftMovementGivesNegativeCols() {
        var s = armed()
        XCTAssertEqual(s.move(x: -4, y: 0, t: 1.1, allowsVertical: false), TrackpadSteps(cols: -1, rows: 0))
    }
    func testReversalDiscardsTheOldFraction() {
        var s = armed()
        XCTAssertEqual(s.move(x: 17, y: 0, t: 1.1, allowsVertical: false).cols, 0)  // +0.5 held
        XCTAssertEqual(s.move(x: 10, y: 0, t: 2.1, allowsVertical: false).cols, 0)  // reversed: -0.5
        // Had +0.5 been kept, the total would be -0.5 here and no step would fire.
        XCTAssertEqual(s.move(x: 3, y: 0, t: 3.1, allowsVertical: false).cols, -1)
    }

    // MARK: Velocity gain and speed setting

    func testSlowSlideIsOneCellPer14Points() {
        var s = armed()
        // v = 0.5*70 + 0.5*50 = 60 -> gain 1 -> 70/14 = 5.
        XCTAssertEqual(s.move(x: 80, y: 0, t: 1.1, allowsVertical: false), TrackpadSteps(cols: 5, rows: 0))
    }
    func testFastSlideUsesMaxGain() {
        var s = armed()
        // 70pt in 10ms: v = 0.5*7000 + 0.5*50 = 3525 -> gain 4 -> 280/14 = 20.
        XCTAssertEqual(s.move(x: 80, y: 0, t: 0.11, allowsVertical: false), TrackpadSteps(cols: 20, rows: 0))
    }
    func testSpeedSettingMultipliesTheGain() {
        var fast = armed(speed: 2.0)
        XCTAssertEqual(fast.move(x: 80, y: 0, t: 1.1, allowsVertical: false).cols, 10)
        var slow = armed(speed: 0.5)
        XCTAssertEqual(slow.move(x: 80, y: 0, t: 1.1, allowsVertical: false).cols, 2)   // 2.5, 0.5 carried
        XCTAssertEqual(slow.move(x: 87, y: 0, t: 2.1, allowsVertical: false).cols, 0)   // 0.75
        XCTAssertEqual(slow.move(x: 101, y: 0, t: 3.1, allowsVertical: false).cols, 1)  // 1.25
    }
    func testOutOfRangeSpeedIsClamped() {
        var s = armed(speed: 5.0)
        XCTAssertEqual(s.move(x: 80, y: 0, t: 1.1, allowsVertical: false).cols, 10)    // as 2.0
    }

    // MARK: Axis lock

    func testVerticalIsIgnoredWhenNotAllowed() {
        var s = TrackpadStepper()
        s.begin(x: 0, y: 0, t: 0)
        XCTAssertEqual(s.move(x: 0, y: 10, t: 0.1, allowsVertical: false), .none)
        XCTAssertEqual(s.move(x: 0, y: 110, t: 1.1, allowsVertical: false), .none)
        // Still live horizontally: v = 0.5*14 + 0.5*75 = 44.5 -> 1 cell.
        XCTAssertEqual(s.move(x: 14, y: 110, t: 2.1, allowsVertical: false), TrackpadSteps(cols: 1, rows: 0))
    }
    func testVerticalLeavingTheDeadZoneLocksRows() {
        var s = TrackpadStepper()
        s.begin(x: 0, y: 0, t: 0)
        XCTAssertEqual(s.move(x: 0, y: 10, t: 0.1, allowsVertical: true), .none)
        // v = 0.5*24 + 0.5*50 = 37 -> gain 1 -> 24/24 = 1 row down.
        XCTAssertEqual(s.move(x: 0, y: 34, t: 1.1, allowsVertical: true), TrackpadSteps(cols: 0, rows: 1))
        XCTAssertEqual(s.move(x: 0, y: 10, t: 2.1, allowsVertical: true), TrackpadSteps(cols: 0, rows: -1))
    }
    func testSmallWobbleNeverSendsRows() {
        var s = armed(allowsVertical: true)
        var cols = 0
        var x = 10.0, y = 0.0, t = 0.1
        for _ in 0..<6 {
            x += 7; y += 5; t += 1
            let step = s.move(x: x, y: y, t: t, allowsVertical: true)
            XCTAssertEqual(step.rows, 0)
            cols += step.cols
        }
        XCTAssertEqual(cols, 3)
    }
    func testPerpendicularTravelUnderSwitchDistanceKeepsTheAxis() {
        var s = armed(allowsVertical: true)
        XCTAssertEqual(s.move(x: 10, y: 20, t: 1.1, allowsVertical: true), .none)
        XCTAssertEqual(s.move(x: 24, y: 20, t: 2.1, allowsVertical: true), TrackpadSteps(cols: 1, rows: 0))
    }
    func testPerpendicularTravelAtSwitchDistanceSwitchesTheAxis() {
        var s = armed(allowsVertical: true)
        // 30pt straight down: switches to rows; 30/24 = 1.25 -> 1 row.
        XCTAssertEqual(s.move(x: 10, y: 30, t: 1.1, allowsVertical: true), TrackpadSteps(cols: 0, rows: 1))
    }
}
