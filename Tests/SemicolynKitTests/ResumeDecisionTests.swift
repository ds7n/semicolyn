// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import SemicolynKit

final class ResumeDecisionTests: XCTestCase {
    private func rec(_ t: Transport) -> ResumableSession {
        ResumableSession(sessionID: UUID(), hostID: UUID(), transport: t, host: "h", port: 1,
                         tmuxSessionName: nil, lastConnectedAt: Date(timeIntervalSince1970: 0))
    }

    func testNoRecordIsNone() {
        XCTAssertEqual(resumeDecision(record: nil, isWarm: true, secretPresent: true), .none)
        XCTAssertEqual(resumeDecision(record: nil, isWarm: false, secretPresent: false), .none)
    }

    func testRawAlwaysPrompts() {
        let r = rec(.ssh)
        XCTAssertEqual(resumeDecision(record: r, isWarm: true, secretPresent: false), .promptRaw(r))
        XCTAssertEqual(resumeDecision(record: r, isWarm: false, secretPresent: false), .promptRaw(r))
    }

    func testMoshWarmReforegrounds() {
        for t in [Transport.mosh] {
            XCTAssertEqual(resumeDecision(record: rec(t), isWarm: true, secretPresent: true), .reforeground)
            // warm does not need the secret (live transport self-reconnects):
            XCTAssertEqual(resumeDecision(record: rec(t), isWarm: true, secretPresent: false), .reforeground)
        }
    }

    func testMoshColdWithSecretReattaches() {
        for t in [Transport.mosh] {
            let r = rec(t)
            XCTAssertEqual(resumeDecision(record: r, isWarm: false, secretPresent: true), .coldReattach(r))
        }
    }

    func testMoshColdWithoutSecretIsNone() {
        for t in [Transport.mosh] {
            XCTAssertEqual(resumeDecision(record: rec(t), isWarm: false, secretPresent: false), .none)
        }
    }

    /// A record saved by an Eternal Terminal session (transport removed 2026-12) is
    /// never resumed, warm or cold, with or without its secret.
    func testRetiredETRecordIsNone() throws {
        let r = try legacyETRecord()
        XCTAssertTrue(r.isRetired)
        for warm in [true, false] {
            for secret in [true, false] {
                XCTAssertEqual(resumeDecision(record: r, isWarm: warm, secretPresent: secret), .none)
            }
        }
    }

    func testCurrentRecordsAreNotRetired() {
        XCTAssertFalse(rec(.ssh).isRetired)
        XCTAssertFalse(rec(.mosh).isRetired)
    }

    private func legacyETRecord() throws -> ResumableSession {
        let json = String(decoding: try JSONEncoder().encode(rec(.mosh)), as: UTF8.self)
        let legacy = json.replacingOccurrences(of: #""transport":"mosh""#, with: #""transport":"et""#)
        XCTAssertNotEqual(legacy, json)
        return try JSONDecoder().decode(ResumableSession.self, from: Data(legacy.utf8))
    }
}

final class ResumeTmuxSessionNameTests: XCTestCase {
    func testInstalledControllerKeepsTheName() {
        XCTAssertEqual(resumeTmuxSessionName("work", controllerInstalled: true, installPending: false), "work")
    }

    /// The device bug: a resume's first frame came before the rebuilt view mounted, so the
    /// controller was still pending when the record was captured.
    func testPendingInstallKeepsTheName() {
        XCTAssertEqual(resumeTmuxSessionName("work", controllerInstalled: false, installPending: true), "work")
    }

    func testBothKeepTheName() {
        XCTAssertEqual(resumeTmuxSessionName("main", controllerInstalled: true, installPending: true), "main")
    }

    /// No tmux (never chosen, or the probe found it missing and cleared both).
    func testNeitherRecordsNoName() {
        XCTAssertNil(resumeTmuxSessionName("work", controllerInstalled: false, installPending: false))
    }

    /// A name the launch could never use is not persisted, even with a controller.
    func testInvalidNameRecordsNoName() {
        XCTAssertNil(resumeTmuxSessionName("", controllerInstalled: true, installPending: true))
        XCTAssertNil(resumeTmuxSessionName("bad name;rm", controllerInstalled: true, installPending: false))
    }
}
