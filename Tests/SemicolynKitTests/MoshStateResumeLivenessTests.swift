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
        XCTAssertEqual(MoshStateResumeLiveness.clientOwnChunks, 2)
    }

    // Silence on a steady network: dead after the first window.
    func testNoOutputOnSteadyNetworkIsDead() {
        XCTAssertEqual(moshStateResumeLivenessVerdict(outputChunksSinceFirstFrame: 0, networkChanged: false,
                                                      extensionsUsed: 0),
                       .dead)
    }

    // Only mosh-client's restore output: not the server.
    func testRestoreOutputAloneIsDead() {
        XCTAssertEqual(moshStateResumeLivenessVerdict(outputChunksSinceFirstFrame: 1, networkChanged: false,
                                                      extensionsUsed: 0),
                       .dead)
    }

    // Boundary (at clientOwnChunks): the restore output plus the repaint mosh-client draws
    // itself for Ctrl-^ Ctrl-L is what a dead server leaves; it earns no extension.
    func testRestoreOutputAndForcedRepaintAreDead() {
        XCTAssertEqual(moshStateResumeLivenessVerdict(outputChunksSinceFirstFrame: 2, networkChanged: false,
                                                      extensionsUsed: 0),
                       .dead)
    }

    // Boundary (one past clientOwnChunks): the first chunk beyond mosh-client's own is a
    // sign of life.
    func testFirstChunkBeyondClientOwnExtends() {
        XCTAssertEqual(moshStateResumeLivenessVerdict(outputChunksSinceFirstFrame: 3, networkChanged: false,
                                                      extensionsUsed: 0),
                       .extend)
    }

    func testManyChunksExtend() {
        XCTAssertEqual(moshStateResumeLivenessVerdict(outputChunksSinceFirstFrame: 14, networkChanged: false,
                                                      extensionsUsed: 0),
                       .extend)
    }

    // A network that changed or had to be waited for extends, with or without output.
    func testNetworkChangeExtends() {
        XCTAssertEqual(moshStateResumeLivenessVerdict(outputChunksSinceFirstFrame: 0, networkChanged: true,
                                                      extensionsUsed: 0),
                       .extend)
        XCTAssertEqual(moshStateResumeLivenessVerdict(outputChunksSinceFirstFrame: 2, networkChanged: true,
                                                      extensionsUsed: 0),
                       .extend)
    }

    // Bounded: after the one extension, even a sign of life is dead (eventually connects).
    func testSecondWindowIsAlwaysTheLast() {
        XCTAssertEqual(moshStateResumeLivenessVerdict(outputChunksSinceFirstFrame: 5, networkChanged: true,
                                                      extensionsUsed: 1),
                       .dead)
        XCTAssertEqual(moshStateResumeLivenessVerdict(outputChunksSinceFirstFrame: 0, networkChanged: false,
                                                      extensionsUsed: 1),
                       .dead)
    }

    // Beyond the cap (a defensive input) stays dead.
    func testPastTheCapIsDead() {
        XCTAssertEqual(moshStateResumeLivenessVerdict(outputChunksSinceFirstFrame: 7, networkChanged: true,
                                                      extensionsUsed: 2),
                       .dead)
    }

    // A negative chunk count (defensive) is no sign of life, even at the extreme.
    func testNegativeChunkCountIsNoSignOfLife() {
        XCTAssertEqual(moshStateResumeLivenessVerdict(outputChunksSinceFirstFrame: -1, networkChanged: false,
                                                      extensionsUsed: 0),
                       .dead)
        XCTAssertEqual(moshStateResumeLivenessVerdict(outputChunksSinceFirstFrame: Int.min, networkChanged: false,
                                                      extensionsUsed: 0),
                       .dead)
    }
}
