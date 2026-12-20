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
    /// The count is process-wide, so another thread of the test process opening or
    /// closing a descriptor between two counts would shift one pass. Each pass must see
    /// exactly +2 after the pipe opens and exactly the starting count after it closes;
    /// the test needs one clean pass in `passes`, so only a shift on every pass fails it.
    /// A count that misses real opens or closes (or counts them twice) fails every pass.
    func testCountsAPipesTwoEndsAndTheirClose() {
        let passes = 5
        var seen: [String] = []
        for _ in 0..<passes {
            let before = openFileDescriptorCount()
            var fds: [Int32] = [-1, -1]
            guard pipe(&fds) == 0 else { return XCTFail("pipe failed errno=\(errno)") }
            let opened = openFileDescriptorCount() - before
            close(fds[0])
            close(fds[1])
            let closed = openFileDescriptorCount() - before
            if opened == 2 && closed == 0 { return }
            seen.append("opened=\(opened) closed=\(closed)")
        }
        XCTFail("no pass saw exactly +2 then +0: \(seen)")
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
