// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import SemicolynKit

/// The Mosh bootstrap's bounds: its open deadline, exit wait and output cap.
final class MoshBootstrapLimitsTests: XCTestCase {
    func testLimits() {
        XCTAssertEqual(MoshBootstrapLimits.openSeconds, 10)
        XCTAssertEqual(MoshBootstrapLimits.exitSeconds, 2)
        XCTAssertEqual(MoshBootstrapLimits.captureBytes, 65_536)
    }

    // The "exec never ran" reason must not claim mosh-server is missing.
    func testNotRunReasonDiffersFromMissing() {
        XCTAssertNotEqual(moshBootstrapNotRunReason, moshServerMissingReason)
        XCTAssertFalse(moshBootstrapNotRunReason.contains("isn't installed"))
    }

    // MARK: - BoundedByteCapture

    func testUnderTheLimitKeepsEverything() {
        var capture = BoundedByteCapture(limit: 4)
        capture.append([1, 2, 3])
        XCTAssertEqual(capture.bytes, [1, 2, 3])
        XCTAssertEqual(capture.droppedCount, 0)
        XCTAssertFalse(capture.truncated)
    }

    // Boundary: exactly the limit is kept whole, nothing dropped.
    func testExactlyTheLimitIsNotTruncated() {
        var capture = BoundedByteCapture(limit: 4)
        capture.append([1, 2])
        capture.append([3, 4])
        XCTAssertEqual(capture.bytes, [1, 2, 3, 4])
        XCTAssertEqual(capture.droppedCount, 0)
        XCTAssertFalse(capture.truncated)
    }

    // Boundary: one past the limit drops exactly one byte (the last).
    func testOnePastTheLimitDropsOne() {
        var capture = BoundedByteCapture(limit: 4)
        capture.append([1, 2, 3, 4, 5])
        XCTAssertEqual(capture.bytes, [1, 2, 3, 4])
        XCTAssertEqual(capture.droppedCount, 1)
        XCTAssertTrue(capture.truncated)
    }

    // A chunk straddling the limit keeps its head; later chunks are dropped whole.
    func testStraddlingChunkThenMoreAreCounted() {
        var capture = BoundedByteCapture(limit: 3)
        capture.append([1, 2])
        capture.append([3, 4, 5])
        capture.append([6, 7])
        XCTAssertEqual(capture.bytes, [1, 2, 3])
        XCTAssertEqual(capture.droppedCount, 4)
    }

    func testEmptyChunkChangesNothing() {
        var capture = BoundedByteCapture(limit: 2)
        capture.append([])
        XCTAssertEqual(capture.bytes, [])
        XCTAssertEqual(capture.droppedCount, 0)
    }

    // Boundary: a zero limit keeps nothing.
    func testZeroLimitKeepsNothing() {
        var capture = BoundedByteCapture(limit: 0)
        capture.append([9, 9])
        XCTAssertEqual(capture.bytes, [])
        XCTAssertEqual(capture.droppedCount, 2)
        XCTAssertTrue(capture.truncated)
    }

    // Invalid: a negative limit is clamped to zero.
    func testNegativeLimitClampsToZero() {
        var capture = BoundedByteCapture(limit: -5)
        XCTAssertEqual(capture.limit, 0)
        capture.append([1])
        XCTAssertEqual(capture.bytes, [])
        XCTAssertEqual(capture.droppedCount, 1)
    }

    // The real cap: a flood past 64 KiB keeps exactly 64 KiB.
    func testBootstrapCapHoldsAFlood() {
        var capture = BoundedByteCapture(limit: MoshBootstrapLimits.captureBytes)
        let chunk = [UInt8](repeating: 0x41, count: 10_000)
        for _ in 0..<10 { capture.append(chunk) }
        XCTAssertEqual(capture.bytes.count, 65_536)
        XCTAssertEqual(capture.droppedCount, 100_000 - 65_536)
    }
}
