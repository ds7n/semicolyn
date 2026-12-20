// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import XCTest
import Foundation
#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
@testable import SemicolynKit

/// A saved session whose state-resume went unanswered: kept for at most one more resume
/// while its replacement has not got through, retired once the replacement connects or
/// the user leaves it.
final class ReplacedResumeRecordTests: XCTestCase {
    private func record(kept: Bool, at seconds: TimeInterval = 1_000) -> ResumableSession {
        ResumableSession(sessionID: UUID(), hostID: UUID(), transport: .mosh, host: "203.0.113.7", port: 60001,
                         tmuxSessionName: "work", tmuxMobileSessionName: "work-mobile-a1b2c3d4",
                         lastConnectedAt: Date(timeIntervalSince1970: seconds),
                         keptAfterUnansweredResume: kept)
    }

    // MARK: - at the replacement's start

    func testFirstUnansweredResumeKeepsTheSessionForOneMore() {
        XCTAssertEqual(unansweredResumeRecordAction(keptAfterUnansweredResume: false), .keepForOneMoreResume)
    }

    func testUnansweredAgainAfterBeingKeptRetires() {
        XCTAssertEqual(unansweredResumeRecordAction(keptAfterUnansweredResume: true), .retire)
    }

    /// The bound: replaying the launch loop (resume unanswered, replacement never gets
    /// through, relaunch) ends after exactly two resumes, never forever.
    func testAKeptSessionIsResumedExactlyOnceMore() {
        var current = record(kept: false)
        var resumes = 0
        var retired = false
        while !retired, resumes < 10 {
            resumes += 1
            switch unansweredResumeRecordAction(keptAfterUnansweredResume: current.keptAfterUnansweredResume) {
            case .keepForOneMoreResume: current = record(kept: true)
            case .retire: retired = true
            }
        }
        XCTAssertTrue(retired)
        XCTAssertEqual(resumes, 2)
    }

    // MARK: - when the replacement ends

    func testReplacementConnectedRetires() {
        XCTAssertTrue(replacedResumeRecordRetires(after: .connected))
    }

    /// Cancel, Close, the password form's Cancel, a dismissed sign-in, Disconnect.
    func testUserLeavingTheReplacementRetires() {
        XCTAssertTrue(replacedResumeRecordRetires(after: .userLeft))
    }

    /// A failure the user did not choose keeps the session for the next launch.
    func testFailureTheUserDidNotChooseKeeps() {
        XCTAssertFalse(replacedResumeRecordRetires(after: .failed))
    }

    // MARK: - the mark on the record

    func testMarkDefaultsToFalse() {
        let plain = ResumableSession(sessionID: UUID(), hostID: UUID(), transport: .mosh, host: "h", port: 1,
                                     tmuxSessionName: nil, lastConnectedAt: Date(timeIntervalSince1970: 0))
        XCTAssertFalse(plain.keptAfterUnansweredResume)
    }

    func testMarkRoundTripsThroughCodableAndTellsRecordsApart() throws {
        let marked = record(kept: true)
        let back = try JSONDecoder().decode(ResumableSession.self, from: JSONEncoder().encode(marked))
        XCTAssertEqual(back, marked)
        XCTAssertTrue(back.keptAfterUnansweredResume)
        let unmarked = ResumableSession(sessionID: marked.sessionID, hostID: marked.hostID, transport: .mosh,
                                        host: marked.host, port: marked.port,
                                        tmuxSessionName: marked.tmuxSessionName,
                                        tmuxMobileSessionName: marked.tmuxMobileSessionName,
                                        lastConnectedAt: marked.lastConnectedAt)
        XCTAssertNotEqual(unmarked, marked)
    }

    /// A record saved before the mark existed has no such key: it reads as unmarked.
    func testRecordWithoutTheKeyDecodesUnmarked() throws {
        let json = """
        {"sessionID":"6F0C4C1E-2B7A-4E43-9C3E-0D7B7B1E2A10","hostID":"0B1E6A4C-1D2E-4F30-8A9B-5C6D7E8F9A0B",\
        "transport":"mosh","host":"203.0.113.7","port":60001,"tmuxSessionName":"work","lastConnectedAt":0}
        """
        let decoded = try JSONDecoder().decode(ResumableSession.self, from: Data(json.utf8))
        XCTAssertFalse(decoded.keptAfterUnansweredResume)
        XCTAssertEqual(decoded.port, 60001)
        XCTAssertEqual(decoded.tmuxSessionName, "work")
    }

    /// Through the store, as the App writes it: marking keeps the secret, and the
    /// confirmed-alive capture (unmarked) clears the mark.
    func testStoreKeepsTheMarkAndTheSecretUntilRewritten() throws {
        let records = EncryptedRecordStore(backend: InMemoryBlobStore(), key: SymmetricKey(size: .bits256))
        let store = ResumableSessionStore(records: records, secrets: InMemorySecretStore(), hostExists: { _ in true })
        let original = record(kept: false)
        try store.upsert(original, secret: Data("mosh-key".utf8))
        let marked = ResumableSession(sessionID: original.sessionID, hostID: original.hostID, transport: .mosh,
                                      host: original.host, port: original.port,
                                      tmuxSessionName: original.tmuxSessionName,
                                      tmuxMobileSessionName: original.tmuxMobileSessionName,
                                      lastConnectedAt: original.lastConnectedAt,
                                      keptAfterUnansweredResume: true)
        try store.upsert(marked, secret: nil)
        XCTAssertEqual(store.record(sessionID: original.sessionID).value?.keptAfterUnansweredResume, true)
        XCTAssertEqual(store.secret(sessionID: original.sessionID), Data("mosh-key".utf8))
        try store.upsert(original, secret: nil)
        XCTAssertEqual(store.record(sessionID: original.sessionID).value?.keptAfterUnansweredResume, false)
    }
}
