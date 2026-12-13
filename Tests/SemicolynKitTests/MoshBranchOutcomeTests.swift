// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import SemicolynKit

final class MoshBranchOutcomeTests: XCTestCase {
    // Valid: enabled + clean handoff → mosh with exact port/key.
    func testEnabledValidHandoffIsMosh() {
        let out = "MOSH CONNECT 60001 x5HdELy8n2XkX9pO4dO2Zw"
        XCTAssertEqual(moshBranchOutcome(stdout: out, enabled: true),
                       .mosh(port: 60001, key: "x5HdELy8n2XkX9pO4dO2Zw"))
    }

    // Valid: handoff amid banner chatter still parses.
    func testHandoffAmidChatterIsMosh() {
        let out = "Last login: Tue\nMOSH CONNECT 60002 KEYKEYKEYKEY\nbye"
        XCTAssertEqual(moshBranchOutcome(stdout: out, enabled: true),
                       .mosh(port: 60002, key: "KEYKEYKEYKEY"))
    }

    // Invalid: disabled → fallback with the disabled reason even if a line parsed.
    func testDisabledIsFallbackDisabledReason() {
        let out = "MOSH CONNECT 60001 KEYKEYKEYKEY"
        XCTAssertEqual(moshBranchOutcome(stdout: out, enabled: false),
                       .fallback(reason: "Mosh is turned off for this host."))
    }

    // Invalid: no MOSH CONNECT line → mosh-server-not-found fallback.
    func testNoConnectLineIsNotFoundFallback() {
        XCTAssertEqual(moshBranchOutcome(stdout: "mosh-server: command not found", enabled: true),
                       .fallback(reason: moshServerMissingReason))
    }

    // Boundary: empty stdout (bootstrap timeout is passed as "") → not-found fallback.
    func testEmptyStdoutIsNotFoundFallback() {
        XCTAssertEqual(moshBranchOutcome(stdout: "", enabled: true),
                       .fallback(reason: moshServerMissingReason))
    }

    // Invalid: malformed line (non-numeric port) → parse-failure fallback.
    func testMalformedLineIsParseFallback() {
        XCTAssertEqual(moshBranchOutcome(stdout: "MOSH CONNECT abc KEY", enabled: true),
                       .fallback(reason: moshServerUnreadableReason))
    }

    // The pre-handoff reasons end up on a failure screen with no SSH fallback behind
    // them, so none may claim SSH is in use, and the common one names the fix.
    func testReasonsNeverClaimAnSSHFallbackAndNameTheFix() {
        for reason in [moshServerMissingReason, moshServerUnreadableReason,
                       moshUnresolvedReason(hostName: "box.example")] {
            XCTAssertFalse(reason.contains("using SSH"), reason)
        }
        XCTAssertTrue(moshServerMissingReason.contains("Install mosh"))
        XCTAssertTrue(moshServerMissingReason.contains("Server path"))
        XCTAssertEqual(moshUnresolvedReason(hostName: "box.example"),
                       "semicolyn couldn't find an address for box.example to start Mosh. Check the host name.")
    }

    // The mid-session fallback really does use SSH, and says what to check.
    func testFellBackToSSHTextCarriesMoshsOwnDetailAndTheUDPHint() {
        XCTAssertEqual(moshFellBackToSSHText(detail: "Mosh failed: Network exception: Crypto failed  - using SSH"),
                       "Mosh couldn't connect (Network exception: Crypto failed), so this session is using SSH. "
                       + "Check that UDP ports 60000 to 61000 are open on the server.")
        // Boundary: no detail, and a blank one, leave out the parentheses.
        let plain = "Mosh couldn't connect, so this session is using SSH. "
            + "Check that UDP ports 60000 to 61000 are open on the server."
        XCTAssertEqual(moshFellBackToSSHText(detail: nil), plain)
        XCTAssertEqual(moshFellBackToSSHText(detail: "Mosh connection failed  - using SSH"), plain)
        XCTAssertEqual(moshFellBackToSSHText(detail: ""), plain)
        XCTAssertEqual(moshFellBackToSSHText(detail: "  \n"), plain)
    }
}
