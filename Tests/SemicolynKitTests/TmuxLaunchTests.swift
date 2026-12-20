// Tests/SemicolynKitTests/TmuxLaunchTests.swift
// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import SemicolynKit

final class TmuxLaunchTests: XCTestCase {
    func testParseVersionVariants() {
        XCTAssertEqual(parseTmuxVersion("tmux 3.3a"), TmuxVersion(major: 3, minor: 3))
        XCTAssertEqual(parseTmuxVersion("tmux 3.4\n"), TmuxVersion(major: 3, minor: 4))
        XCTAssertEqual(parseTmuxVersion("tmux 2.9"), TmuxVersion(major: 2, minor: 9))
        XCTAssertEqual(parseTmuxVersion("tmux next-3.5"), TmuxVersion(major: 3, minor: 5))
        XCTAssertNil(parseTmuxVersion("bash: tmux: command not found"))
        XCTAssertNil(parseTmuxVersion(""))
    }

    /// The floor is 3.2: the control channel's `attach -f no-output,ignore-size` needs it.
    func testMeetsMinimumVersionBoundary() {
        XCTAssertEqual(minimumTmuxVersion, TmuxVersion(major: 3, minor: 2))
        XCTAssertFalse(tmuxMeetsMinimumVersion(TmuxVersion(major: 3, minor: 1)))  // max below floor
        XCTAssertTrue(tmuxMeetsMinimumVersion(TmuxVersion(major: 3, minor: 2)))   // exact floor
        XCTAssertTrue(tmuxMeetsMinimumVersion(TmuxVersion(major: 3, minor: 3)))   // floor + 1
        XCTAssertFalse(tmuxMeetsMinimumVersion(TmuxVersion(major: 3, minor: 0)))  // the old floor
        XCTAssertFalse(tmuxMeetsMinimumVersion(TmuxVersion(major: 2, minor: 9)))
        XCTAssertTrue(tmuxMeetsMinimumVersion(TmuxVersion(major: 4, minor: 0)))   // next major
        XCTAssertFalse(tmuxMeetsMinimumVersion(TmuxVersion(major: 1, minor: 9)))
    }

    /// The LTS spellings around the floor (Debian 11 ships 3.1c, Ubuntu 22.04 3.2a): the
    /// patch letter is ignored, so 3.1c is below and 3.2a meets it.
    func testPatchLetterFormsAroundTheFloor() {
        XCTAssertEqual(parseTmuxVersion("tmux 3.1c"), TmuxVersion(major: 3, minor: 1))
        XCTAssertEqual(parseTmuxVersion("tmux 3.2a"), TmuxVersion(major: 3, minor: 2))
        XCTAssertEqual(tmuxLaunchDecision(useTmux: true, versionProbe: "tmux 3.1c\n"),
                       .degrade(.tooOld(TmuxVersion(major: 3, minor: 1))))
        XCTAssertEqual(tmuxLaunchDecision(useTmux: true, versionProbe: "tmux 3.2a\n"), .attach)
        XCTAssertEqual(tmuxLaunchDecision(useTmux: true, versionProbe: "tmux 3.0a"),
                       .degrade(.tooOld(TmuxVersion(major: 3, minor: 0))))
    }

    func testLaunchDecisionPartitions() {
        XCTAssertEqual(tmuxLaunchDecision(useTmux: false, versionProbe: "tmux 3.3a"), .degrade(.optedOut))
        XCTAssertEqual(tmuxLaunchDecision(useTmux: true, versionProbe: nil), .degrade(.tmuxNotFound))
        XCTAssertEqual(tmuxLaunchDecision(useTmux: true, versionProbe: "command not found"), .degrade(.tmuxNotFound))
        XCTAssertEqual(tmuxLaunchDecision(useTmux: true, versionProbe: "tmux 2.9"),
                       .degrade(.tooOld(TmuxVersion(major: 2, minor: 9))))
        XCTAssertEqual(tmuxLaunchDecision(useTmux: true, versionProbe: "tmux 3.0"),
                       .degrade(.tooOld(TmuxVersion(major: 3, minor: 0))))
        XCTAssertEqual(tmuxLaunchDecision(useTmux: true, versionProbe: "tmux 3.2"), .attach)
    }

    /// Mosh launches tmux without a pre-probe, so only a version that was read and is
    /// below the floor gives a plain terminal; no probe or no version leaves the launch
    /// (its own missing-tmux handling runs), unlike SSH's `.tmuxNotFound`.
    func testMoshLaunchDecisionPartitions() {
        XCTAssertEqual(moshTmuxLaunchDecision(useTmux: false, versionProbe: "tmux 3.4"), .degrade(.optedOut))
        XCTAssertEqual(moshTmuxLaunchDecision(useTmux: true, versionProbe: nil), .attach)
        XCTAssertEqual(moshTmuxLaunchDecision(useTmux: true, versionProbe: ""), .attach)
        XCTAssertEqual(moshTmuxLaunchDecision(useTmux: true, versionProbe: "sh: tmux: not found"), .attach)
        XCTAssertEqual(moshTmuxLaunchDecision(useTmux: true, versionProbe: "tmux 3.1c"),
                       .degrade(.tooOld(TmuxVersion(major: 3, minor: 1))))      // max below floor
        XCTAssertEqual(moshTmuxLaunchDecision(useTmux: true, versionProbe: "tmux 3.2a"), .attach)   // floor
        XCTAssertEqual(moshTmuxLaunchDecision(useTmux: true, versionProbe: "tmux 3.0a"),
                       .degrade(.tooOld(TmuxVersion(major: 3, minor: 0))))
        XCTAssertEqual(moshTmuxLaunchDecision(useTmux: true, versionProbe: "tmux next-3.5"), .attach)
    }

    // MARK: - tmux -V probe capture

    func testVersionProbeCapIsOneKiB() {
        XCTAssertEqual(tmuxVersionProbeCaptureBytes, 1024)
    }

    /// A server that keeps printing after the answer: exactly the cap is kept, the rest
    /// is counted as dropped, and the version at the head still decides the launch.
    func testVersionProbeCapHoldsAFloodAndKeepsTheAnswer() {
        var capture = BoundedByteCapture(limit: tmuxVersionProbeCaptureBytes)
        capture.append(Array("tmux 3.4\n".utf8))
        capture.append([UInt8](repeating: 0x41, count: 5_000))
        XCTAssertEqual(capture.bytes.count, 1_024)
        XCTAssertEqual(capture.droppedCount, 9 + 5_000 - 1_024)
        let kept = String(decoding: capture.bytes, as: UTF8.self)
        XCTAssertEqual(tmuxLaunchDecision(useTmux: true, versionProbe: kept), .attach)
    }

    /// Boundary: a version line that ends exactly at the cap is kept whole; one that
    /// starts past it is not seen (no version: SSH degrades, as for no tmux).
    func testVersionProbeCapBoundary() {
        let line = Array("tmux 3.1\n".utf8)
        var atCap = BoundedByteCapture(limit: tmuxVersionProbeCaptureBytes)
        atCap.append([UInt8](repeating: 0x20, count: 1_024 - line.count))
        atCap.append(line)
        XCTAssertFalse(atCap.truncated)
        XCTAssertEqual(tmuxLaunchDecision(useTmux: true, versionProbe: String(decoding: atCap.bytes, as: UTF8.self)),
                       .degrade(.tooOld(TmuxVersion(major: 3, minor: 1))))
        var pastCap = BoundedByteCapture(limit: tmuxVersionProbeCaptureBytes)
        pastCap.append([UInt8](repeating: 0x20, count: 1_024))
        pastCap.append(line)
        XCTAssertEqual(pastCap.droppedCount, line.count)
        XCTAssertEqual(tmuxLaunchDecision(useTmux: true, versionProbe: String(decoding: pastCap.bytes, as: UTF8.self)),
                       .degrade(.tmuxNotFound))
    }
}
