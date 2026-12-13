// Tests/SemicolynKitTests/HostFormEndpointValidationTests.swift
// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import SemicolynKit

/// `validateHostForm`'s address, port and Mosh UDP range hard blocks.
final class HostFormEndpointValidationTests: XCTestCase {
    private func kinds(_ host: SemicolynKit.Host, defaults: Defaults = Defaults()) -> [ValidationIssue.Kind] {
        validateHostForm(host, others: [], defaults: defaults, passwordRefResolves: true).map(\.kind)
    }

    private func host(_ address: String, port: Inherited<Int> = .inherit) -> SemicolynKit.Host {
        Host(id: UUID(), label: "h", hostName: address, user: .explicit("u"), port: port)
    }

    func testPlainAddressAndBareIPv6HaveNoAddressIssue() {
        XCTAssertEqual(kinds(host("example.com")), [])
        XCTAssertEqual(kinds(host("fe80::1")), [])
    }

    func testUserAtHostIsABlockWithTheParts() {
        XCTAssertEqual(kinds(host("alice@example.com:2222")),
                       [.addressHasExtras(HostAddressParts(user: "alice", host: "example.com", port: 2222))])
        let issues = validateHostForm(host("a@b"), others: [], defaults: Defaults(), passwordRefResolves: true)
        XCTAssertFalse(canSave(issues))
    }

    func testBadAddressIsABlockWithTheProblem() {
        XCTAssertEqual(kinds(host("my host")), [.addressNotValid(.containsSpaces)])
        XCTAssertEqual(kinds(host("ssh://")), [.addressNotValid(.missingHost)])
    }

    func testPortBoundaries() {
        XCTAssertEqual(kinds(host("h", port: .explicit(1))), [])
        XCTAssertEqual(kinds(host("h", port: .explicit(65535))), [])
        XCTAssertEqual(kinds(host("h", port: .explicit(65536))), [.portOutOfRange])
        XCTAssertEqual(kinds(host("h", port: .explicit(0))), [.portOutOfRange])
        XCTAssertEqual(kinds(host("h")), [])
    }

    func testMoshRangeBlocksOnlyForAMoshHost() {
        var h = host("h")
        h.transport = .explicit(.mosh)
        h.mosh = .explicit(MoshConfig(enabled: true, udpPortRange: [60000, 0]))
        XCTAssertEqual(kinds(h), [.invalidUDPPortRange(.needsBoth)])
        h.mosh = .explicit(MoshConfig(enabled: true, udpPortRange: [61000, 60000]))
        XCTAssertEqual(kinds(h), [.invalidUDPPortRange(.reversed)])
        h.mosh = .explicit(MoshConfig(enabled: true, udpPortRange: [60000, 61000]))
        XCTAssertEqual(kinds(h), [])
        // The same stale value on an SSH host is not shown, so it must not block.
        h.transport = .explicit(.ssh)
        h.mosh = .explicit(MoshConfig(enabled: false, udpPortRange: [60000, 0]))
        XCTAssertEqual(kinds(h), [])
    }
}
