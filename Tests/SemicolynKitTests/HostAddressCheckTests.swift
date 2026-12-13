// Tests/SemicolynKitTests/HostAddressCheckTests.swift
// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import SemicolynKit

final class HostAddressCheckTests: XCTestCase {
    // MARK: Plain addresses (valid)

    func testPlainNamesAndAddressesAreValid() {
        for ok in ["example.com", "web-1.internal", "my_host", "192.168.1.10", "localhost", "bücher.example",
                   "  example.com  ", "example.com\n"] {
            XCTAssertEqual(checkHostAddress(ok), .valid, ok)
        }
    }

    func testEmptyAndBlankAreEmpty() {
        XCTAssertEqual(checkHostAddress(""), .empty)
        XCTAssertEqual(checkHostAddress("   \n"), .empty)
    }

    // MARK: Bare IPv6 must never be mangled (the C30 case)

    func testBareIPv6IsValidAndNotSplit() {
        for v6 in ["fe80::1", "::1", "2001:db8::8a2e:370:7334", "fe80::1%en0", "::ffff:192.0.2.1"] {
            XCTAssertEqual(checkHostAddress(v6), .valid, v6)
        }
    }

    func testBracketedIPv6WithPortIsSplitIntoParts() {
        XCTAssertEqual(checkHostAddress("[fe80::1]:2222"),
                       .movable(HostAddressParts(user: nil, host: "fe80::1", port: 2222)))
        XCTAssertEqual(checkHostAddress("[::1]"),
                       .movable(HostAddressParts(user: nil, host: "::1", port: nil)))
    }

    func testBareIPv6WithJunkIsInvalid() {
        XCTAssertEqual(checkHostAddress("fe80::zz"), .invalid(.badCharacters))
    }

    // MARK: Connection strings

    func testSingleColonIsHostAndPort() {
        XCTAssertEqual(checkHostAddress("example.com:2222"),
                       .movable(HostAddressParts(user: nil, host: "example.com", port: 2222)))
    }

    func testUserPrefixIsMoved() {
        XCTAssertEqual(checkHostAddress("alice@example.com"),
                       .movable(HostAddressParts(user: "alice", host: "example.com", port: nil)))
        XCTAssertEqual(checkHostAddress("alice@example.com:22"),
                       .movable(HostAddressParts(user: "alice", host: "example.com", port: 22)))
        XCTAssertEqual(checkHostAddress("alice@fe80::1"),
                       .movable(HostAddressParts(user: "alice", host: "fe80::1", port: nil)))
    }

    func testSSHSchemeIsStrippedAndPathDropped() {
        XCTAssertEqual(checkHostAddress("ssh://bob@example.com:2200/some/path"),
                       .movable(HostAddressParts(user: "bob", host: "example.com", port: 2200)))
        XCTAssertEqual(checkHostAddress("SSH://example.com"),
                       .movable(HostAddressParts(user: nil, host: "example.com", port: nil)))
    }

    // MARK: Port boundaries

    func testPortBoundaries() {
        XCTAssertEqual(checkHostAddress("h:1"), .movable(HostAddressParts(host: "h", port: 1)))
        XCTAssertEqual(checkHostAddress("h:65535"), .movable(HostAddressParts(host: "h", port: 65535)))
        XCTAssertEqual(checkHostAddress("h:0"), .invalid(.invalidPort))
        XCTAssertEqual(checkHostAddress("h:65536"), .invalid(.invalidPort))
        XCTAssertEqual(checkHostAddress("h:"), .invalid(.invalidPort))
        XCTAssertEqual(checkHostAddress("h:22a"), .invalid(.invalidPort))
        XCTAssertEqual(checkHostAddress("[::1]:99999"), .invalid(.invalidPort))
    }

    // MARK: Invalid

    func testInvalidShapes() {
        XCTAssertEqual(checkHostAddress("my host"), .invalid(.containsSpaces))
        XCTAssertEqual(checkHostAddress("host/dir"), .invalid(.containsPath))
        XCTAssertEqual(checkHostAddress("ho$t"), .invalid(.badCharacters))
        XCTAssertEqual(checkHostAddress("a,b"), .invalid(.badCharacters))
        XCTAssertEqual(checkHostAddress(":22"), .invalid(.missingHost))
        XCTAssertEqual(checkHostAddress("alice@"), .invalid(.missingHost))
        XCTAssertEqual(checkHostAddress("[::1"), .invalid(.badCharacters))
        XCTAssertEqual(checkHostAddress("[::1]x"), .invalid(.badCharacters))
    }

    func testHostNameLengthBoundary() {
        let label = String(repeating: "a", count: 63)
        let ok = [label, label, label, String(repeating: "b", count: 61)].joined(separator: ".")
        XCTAssertEqual(ok.count, 253)
        XCTAssertEqual(checkHostAddress(ok), .valid)
        XCTAssertEqual(checkHostAddress(ok + "c"), .invalid(.badCharacters))
    }

    func testInternationalNamesWithCombiningMarksAndJoinersAreValid() {
        for name in ["क्षत्रिय.example", "น้ำ.example", "a\u{200C}b.example", "ไทย.ไทย", "मुंबई.भारत"] {
            XCTAssertEqual(checkHostAddress(name), .valid, name)
        }
    }

    func testIllegalCharactersAreStillRejected() {
        for bad in ["a\u{0007}b", "a\\b", "a?b", "a#b", "a<b>", "a'b", "a|b", "a%b", "a!b"] {
            XCTAssertEqual(checkHostAddress(bad), .invalid(.badCharacters), bad)
        }
    }

    func testMessagesArePlainAndDistinct() {
        XCTAssertEqual(HostAddressCheck.invalid(.invalidPort).message,
                       "The port after the colon must be a number from 1 to 65535.")
        XCTAssertEqual(HostAddressCheck.movable(HostAddressParts(host: "h")).message,
                       "Enter just the address here. The user and port go in their own fields.")
        XCTAssertNil(HostAddressCheck.valid.message)
        XCTAssertNil(HostAddressCheck.empty.message)
    }

    // MARK: Ports and UDP ranges

    func testPortProblemBoundaries() {
        XCTAssertNil(portProblem(nil))
        XCTAssertNil(portProblem(1))
        XCTAssertNil(portProblem(65535))
        let message = "A port must be a number from 1 to 65535."
        XCTAssertEqual(portProblem(0), message)
        XCTAssertEqual(portProblem(65536), message)
        XCTAssertEqual(portProblem(-1), message)
    }

    func testUDPRangeBoundaries() {
        XCTAssertNil(udpPortRangeProblem(nil))
        XCTAssertNil(udpPortRangeProblem([0, 0]))
        XCTAssertNil(udpPortRangeProblem([60000, 61000]))
        XCTAssertNil(udpPortRangeProblem([1, 65535]))
        XCTAssertNil(udpPortRangeProblem([5000, 5000]))
    }

    func testOneSidedUDPRangeNeedsBoth() {
        XCTAssertEqual(udpPortRangeProblem([60000, 0]), .needsBoth)
        XCTAssertEqual(udpPortRangeProblem([0, 61000]), .needsBoth)
        XCTAssertEqual(udpPortRangeProblem([60000]), .needsBoth)
    }

    func testUDPRangeOutOfRangeAndReversed() {
        XCTAssertEqual(udpPortRangeProblem([1, 65536]), .outOfRange)
        XCTAssertEqual(udpPortRangeProblem([-1, 5]), .outOfRange)
        XCTAssertEqual(udpPortRangeProblem([61000, 60000]), .reversed)
        XCTAssertEqual(UDPPortRangeProblem.needsBoth.message, "Fill in both ends of the range, or clear both.")
    }
}
