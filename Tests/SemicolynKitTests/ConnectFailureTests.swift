// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import SemicolynKit

/// `describeConnectFailure`: raw SSH core errors become plain sentences with a next step.
final class ConnectFailureTests: XCTestCase {
    private func describe(_ kind: ConnectErrorKind, _ raw: String,
                          host: String = "example.com") -> ConnectFailure {
        describeConnectFailure(kind: kind, rawMessage: raw, host: host)
    }

    /// A `Transport` error, the common case.
    private func describe(_ raw: String, host: String = "example.com") -> ConnectFailure {
        describe(.transport, raw, host: host)
    }

    // MARK: Error kinds

    func testHostKeyRejectedIsPlainAndTellsTheNextStep() {
        let f = describe(.hostKeyRejected, "host key rejected by the trust delegate")
        XCTAssertEqual(f.cause, .hostKeyRejected)
        XCTAssertEqual(f.title, "Host key not trusted")
        XCTAssertTrue(f.message.contains("compare the fingerprint"), f.message)
    }

    func testTimeoutKind() {
        let f = describe(.timeout, "connection timed out")
        XCTAssertEqual(f.cause, .timeout)
        XCTAssertEqual(f.title, "Connection timed out")
        XCTAssertTrue(f.message.contains("Check the address and your network"), f.message)
    }

    func testCertificateMessagesAreSpecific() {
        let expired = describe(.certificateInvalid, "certificate invalid: certificate has expired")
        let future = describe(.certificateInvalid, "certificate is not yet valid")
        let mismatch = describe(.certificateInvalid, "certificate does not match the private key")
        let malformed = describe(.certificateInvalid, "malformed certificate: bad base64")
        let other = describe(.certificateInvalid, "something else")
        for f in [expired, future, mismatch, malformed, other] {
            XCTAssertEqual(f.cause, .certificateInvalid)
            XCTAssertEqual(f.title, "Certificate problem")
        }
        XCTAssertTrue(expired.message.contains("has expired"))
        XCTAssertTrue(future.message.contains("isn't valid yet"))
        XCTAssertTrue(mismatch.message.contains("doesn't belong to this key"))
        XCTAssertTrue(malformed.message.contains("couldn't be read"))
        XCTAssertTrue(other.message.contains("can't be used"))
    }

    // MARK: Transport messages

    func testDNSFailureOnBothPlatformsWordings() {
        for raw in ["failed to lookup address information: Name or service not known",
                    "failed to lookup address information: nodename nor servname provided, or not known",
                    "Temporary failure in name resolution"] {
            let f = describe(raw)
            XCTAssertEqual(f.cause, .dnsFailure, raw)
            XCTAssertEqual(f.title, "Can't find that server")
            XCTAssertNil(f.nextAction, "a public name has no Local Network hint")
        }
    }

    func testDNSFailureOnADotLocalNameMentionsLocalNetwork() {
        let f = describe("failed to lookup address information: nodename nor servname provided, or not known",
                         host: "nas.local")
        XCTAssertEqual(f.cause, .dnsFailure)
        XCTAssertEqual(f.nextAction, .openLocalNetworkSettings)
        XCTAssertTrue(f.message.contains("allowed to use your local network"), f.message)
    }

    func testConnectionRefused() {
        let f = describe("Connection refused (os error 61)")
        XCTAssertEqual(f.cause, .connectionRefused)
        XCTAssertEqual(f.title, "Connection refused")
        XCTAssertTrue(f.message.contains("Check the port number"), f.message)
        XCTAssertNil(f.nextAction)
    }

    func testRefusedOnAPrivateAddressIsStillJustRefused() {
        // A refusal means the network was reachable, so it is not a permission problem.
        let f = describe("Connection refused (os error 61)", host: "192.168.1.5")
        XCTAssertEqual(f.cause, .connectionRefused)
        XCTAssertNil(f.nextAction)
    }

    func testUnreachableOnAPublicHostHasNoLocalNetworkHint() {
        for raw in ["No route to host (os error 65)", "Network is unreachable (os error 51)",
                    "Host is down (os error 64)", "host is unreachable"] {
            let f = describe(raw, host: "203.0.113.9")
            XCTAssertEqual(f.cause, .unreachable, raw)
            XCTAssertEqual(f.title, "Can't reach the server")
            XCTAssertNil(f.nextAction)
        }
    }

    func testNoRouteToAPrivateAddressPointsAtLocalNetworkSettings() {
        for host in ["192.168.1.20", "10.0.0.5", "172.16.0.9", "169.254.1.1", "fe80::1", "[fd00::2]", "nas.local"] {
            let f = describe("No route to host (os error 65)", host: host)
            XCTAssertEqual(f.cause, .localNetworkDenied, host)
            XCTAssertEqual(f.nextAction, .openLocalNetworkSettings, host)
            XCTAssertTrue(f.message.contains("Local Network"), f.message)
        }
    }

    func testHostDownAndNetworkUnreachableOnPrivateAddressAlsoLocalNetwork() {
        XCTAssertEqual(describe("Host is down (os error 64)", host: "192.168.1.20").cause, .localNetworkDenied)
        XCTAssertEqual(describe("Network is unreachable (os error 51)", host: "10.1.1.1").cause, .localNetworkDenied)
    }

    func testTailscaleStyleAddressIsNotBlamedOnLocalNetwork() {
        XCTAssertEqual(describe("No route to host (os error 65)", host: "100.101.102.103").cause, .unreachable)
    }

    func testTimeoutWordingInATransportMessage() {
        XCTAssertEqual(describe("Operation timed out (os error 60)").cause, .timeout)
        XCTAssertEqual(describe("Connection timeout").cause, .timeout)
    }

    func testNoCommonAlgorithmWithOnlyTier3OfferedGoesToTheEditor() {
        let raw = "No common Kex algorithm - ours: [curve25519], theirs: [diffie-hellman-group14-sha1]"
        let f = describe(raw)
        XCTAssertEqual(f.cause, .noCommonAlgorithm)
        XCTAssertEqual(f.title, "Server needs older algorithms")
        XCTAssertEqual(f.nextAction, .openAlgorithmSettings)
        XCTAssertEqual(f.rawDetail, raw)
    }

    func testNoCommonAlgorithmUnsupportedOnlyHasNoToggle() {
        let raw = "No common Kex algorithm - ours: [curve25519], theirs: [diffie-hellman-group1-sha1]"
        let f = describe(raw)
        XCTAssertEqual(f.cause, .noCommonAlgorithm)
        XCTAssertNil(f.nextAction)
        XCTAssertEqual(f.rawDetail, raw)
    }

    func testNoCommonAlgorithmTier2OffersOneTap() {
        let f = describe("No common Cipher algorithm - ours: [a], theirs: [aes128-cbc]")
        XCTAssertEqual(f.nextAction, .allowOlderAlgorithms)
        XCTAssertTrue(f.message.contains("older security algorithms"), f.message)
    }

    func testUnparseableNoCommonFallsBackToTheLadder() {
        XCTAssertEqual(describe("no common algorithm").nextAction, .allowOlderAlgorithms)
    }

    func testOtherNoCommonKindsAreAlsoRecognised() {
        XCTAssertEqual(describe("No common Cipher algorithm - ours: [], theirs: []").cause, .noCommonAlgorithm)
        XCTAssertEqual(describe("No common Key algorithm - ours: [], theirs: []").cause, .noCommonAlgorithm)
        XCTAssertEqual(describe("Unknown algorithm").cause, .noCommonAlgorithm)
    }

    func testConnectionClosedWordings() {
        for raw in ["Connection reset by peer (os error 54)", "Connection closed by the remote side",
                    "Disconnected", "Broken pipe (os error 32)"] {
            XCTAssertEqual(describe(raw).cause, .connectionClosed, raw)
        }
    }

    func testUnknownErrorKeepsRawTextInDetailsOnly() {
        let raw = "Wrong server signature"
        let f = describe(.other, raw)
        XCTAssertEqual(f.cause, .unknown)
        XCTAssertEqual(f.title, "Couldn't connect")
        XCTAssertFalse(f.message.contains(raw))
        XCTAssertEqual(f.rawDetail, raw)
    }

    // MARK: Raw detail and summary

    func testRawDetailIsTheTrimmedOriginalAndNilWhenEmpty() {
        XCTAssertEqual(describe("  Connection refused (os error 61)\n").rawDetail, "Connection refused (os error 61)")
        XCTAssertNil(describe("   ").rawDetail)
    }

    func testSummaryJoinsTitleAndMessage() {
        let f = ConnectFailure(cause: .unknown, title: "T", message: "M")
        XCTAssertEqual(f.summary, "T. M")
    }

    func testPasswordProblemCauses() {
        let password = ConnectFailure(cause: .passwordRejected, title: "", message: "")
        let both = ConnectFailure(cause: .keyAndPasswordRejected, title: "", message: "")
        let needed = ConnectFailure(cause: .passwordNeeded, title: "", message: "")
        let key = ConnectFailure(cause: .keyRejected, title: "", message: "")
        let net = ConnectFailure(cause: .timeout, title: "", message: "")
        XCTAssertTrue(password.isPasswordProblem)
        XCTAssertTrue(both.isPasswordProblem)
        XCTAssertTrue(needed.isPasswordProblem)
        XCTAssertFalse(key.isPasswordProblem)
        XCTAssertFalse(net.isPasswordProblem)
    }
}

final class MoshSetupFailureTests: XCTestCase {
    func testCarriesTheSpecificReasonAndOffersSSHThisTime() {
        let f = moshSetupFailure(reason: moshServerMissingReason)
        XCTAssertEqual(f.cause, .moshUnavailable)
        XCTAssertEqual(f.title, "Mosh couldn't start")
        XCTAssertEqual(f.message, moshServerMissingReason)
        XCTAssertEqual(f.nextAction, .connectWithSSHThisTime)
        XCTAssertFalse(f.isPasswordProblem)
        XCTAssertFalse(f.message.contains("using SSH"))
    }

    func testUserUnsetFailureSaysWhatToDo() {
        let f = ConnectFailure.userUnset
        XCTAssertEqual(f.title, "No user set")
        XCTAssertEqual(f.message, "Set a user for this host, or in Connection Defaults, then try again.")
        XCTAssertNil(f.nextAction)
        XCTAssertFalse(f.isPasswordProblem)
    }
}
