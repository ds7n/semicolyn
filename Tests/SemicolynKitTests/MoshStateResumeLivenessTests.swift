// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import SemicolynKit

/// The state-resume liveness verdict at the end of a window with no repaint: one more
/// window for a sign of life, else replace the session.
final class MoshStateResumeLivenessTests: XCTestCase {
    func testTimingConstants() {
        XCTAssertEqual(MoshStateResumeLiveness.windowSeconds, 4)
        XCTAssertEqual(MoshStateResumeLiveness.maxExtensions, 1)
    }

    // Silence on a steady network: dead after the first window (as before).
    func testSilenceOnSteadyNetworkIsDead() {
        XCTAssertEqual(moshStateResumeLivenessVerdict(laterOutputChunks: 0, networkChanged: false, extensionsUsed: 0),
                       .dead)
    }

    // Boundary: one later chunk is a sign of life.
    func testOneLaterChunkExtends() {
        XCTAssertEqual(moshStateResumeLivenessVerdict(laterOutputChunks: 1, networkChanged: false, extensionsUsed: 0),
                       .extend)
    }

    func testManyLaterChunksExtend() {
        XCTAssertEqual(moshStateResumeLivenessVerdict(laterOutputChunks: 12, networkChanged: false, extensionsUsed: 0),
                       .extend)
    }

    // A network that changed or had to be waited for (the old +4 s path wait) extends.
    func testNetworkChangeExtends() {
        XCTAssertEqual(moshStateResumeLivenessVerdict(laterOutputChunks: 0, networkChanged: true, extensionsUsed: 0),
                       .extend)
    }

    // Bounded: after the one extension, even a sign of life is dead (eventually connects).
    func testSecondWindowIsAlwaysTheLast() {
        XCTAssertEqual(moshStateResumeLivenessVerdict(laterOutputChunks: 3, networkChanged: true, extensionsUsed: 1),
                       .dead)
        XCTAssertEqual(moshStateResumeLivenessVerdict(laterOutputChunks: 0, networkChanged: false, extensionsUsed: 1),
                       .dead)
    }

    // Beyond the cap (a defensive input) stays dead.
    func testPastTheCapIsDead() {
        XCTAssertEqual(moshStateResumeLivenessVerdict(laterOutputChunks: 5, networkChanged: true, extensionsUsed: 2),
                       .dead)
    }

    // A negative chunk count (defensive) is no sign of life.
    func testNegativeChunkCountIsNoSignOfLife() {
        XCTAssertEqual(moshStateResumeLivenessVerdict(laterOutputChunks: -1, networkChanged: false, extensionsUsed: 0),
                       .dead)
    }
}
