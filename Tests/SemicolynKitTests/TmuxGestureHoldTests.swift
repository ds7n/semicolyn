// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import SemicolynKit

/// Gestures held while the control connection reconnects: released in order within
/// the hold, dropped after it, bounded in size.
final class TmuxGestureHoldTests: XCTestCase {
    func testConstants() {
        XCTAssertEqual(TmuxGestureHold<Int>.holdSeconds, 2)
        XCTAssertEqual(TmuxGestureHold<Int>.capacity, 8)
    }

    func testReleaseReturnsHeldGesturesInOrderAndEmpties() {
        var hold = TmuxGestureHold<String>()
        hold.hold("next", at: 10)
        hold.hold("zoom", at: 10.5)
        XCTAssertEqual(hold.count, 2)
        XCTAssertEqual(hold.release(at: 11), ["next", "zoom"])
        XCTAssertEqual(hold.count, 0)
        XCTAssertEqual(hold.release(at: 11), [])
    }

    /// Boundary: exactly `holdSeconds` old still runs; a hair past it does not.
    func testReleaseHonorsTheHoldBoundary() {
        var hold = TmuxGestureHold<String>()
        hold.hold("old", at: 10)
        hold.hold("new", at: 10.5)
        XCTAssertEqual(hold.release(at: 12), ["old", "new"])          // 2.0 s: max
        hold.hold("old", at: 10)
        hold.hold("new", at: 10.5)
        XCTAssertEqual(hold.release(at: 12.001), ["new"])             // 2.001 s: max + 1
    }

    func testExpireDropsOnlyStaleGestures() {
        var hold = TmuxGestureHold<String>()
        hold.hold("a", at: 0)
        hold.hold("b", at: 1)
        XCTAssertEqual(hold.expire(at: 2), 0)
        XCTAssertEqual(hold.expire(at: 2.5), 1)
        XCTAssertEqual(hold.count, 1)
        XCTAssertEqual(hold.release(at: 2.5), ["b"])
        XCTAssertEqual(hold.expire(at: 100), 0)                        // empty
    }

    /// At capacity nothing is dropped; one past it drops the OLDEST.
    func testCapacityDropsTheOldest() {
        var hold = TmuxGestureHold<Int>()
        for i in 1...8 { XCTAssertEqual(hold.hold(i, at: 0), 0) }
        XCTAssertEqual(hold.count, 8)
        XCTAssertEqual(hold.hold(9, at: 0), 1)
        XCTAssertEqual(hold.release(at: 0), Array(2...9))
    }

    func testClearReportsWhatWasDropped() {
        var hold = TmuxGestureHold<Int>()
        hold.hold(1, at: 0)
        hold.hold(2, at: 0)
        XCTAssertEqual(hold.clear(), 2)
        XCTAssertEqual(hold.count, 0)
        XCTAssertEqual(hold.clear(), 0)
    }
}
