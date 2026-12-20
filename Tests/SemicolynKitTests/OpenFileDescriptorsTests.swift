// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import XCTest
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
@testable import SemicolynKit

/// The open-descriptor count logged at each Mosh suspend tracks real opens and closes.
final class OpenFileDescriptorsTests: XCTestCase {
    func testCountsAPipesTwoEndsAndTheirClose() {
        let before = openFileDescriptorCount()
        var fds: [Int32] = [0, 0]
        XCTAssertEqual(pipe(&fds), 0)
        XCTAssertEqual(openFileDescriptorCount(), before + 2)
        close(fds[0])
        close(fds[1])
        XCTAssertEqual(openFileDescriptorCount(), before)
    }

    // stdin/stdout/stderr are open in a test process, so the count is at least 3.
    func testCountsTheStandardDescriptors() {
        XCTAssertGreaterThanOrEqual(openFileDescriptorCount(), 3)
    }

    // Boundary: a scan limit of 0 probes nothing; 1 probes only descriptor 0.
    func testScanLimitBounds() {
        XCTAssertEqual(openFileDescriptorCount(scanLimit: 0), 0)
        XCTAssertEqual(openFileDescriptorCount(scanLimit: 1), fcntl(0, F_GETFD) != -1 ? 1 : 0)
    }
}
