// SPDX-FileCopyrightText: 2027 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
#if os(Linux)
import XCTest

/// Throwaway readiness spike: never merged. Runs the script beside this file.
final class ZZImageSpikeTests: XCTestCase {
    func testSpike() throws {
        let script = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("ZZImageSpike.sh").path
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/bash")
        p.arguments = [script]
        try p.run()
        p.waitUntilExit()
        XCTAssertEqual(p.terminationStatus, 0)
    }
}
#endif
