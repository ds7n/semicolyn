// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import SemicolynKit

/// `isLocalNetworkHost`: which targets need the iOS Local Network permission.
final class LocalNetworkHostTests: XCTestCase {
    private func assertLocal(_ hosts: [String], file: StaticString = #filePath, line: UInt = #line) {
        for host in hosts {
            XCTAssertTrue(isLocalNetworkHost(host), "\(host) should be local", file: file, line: line)
        }
    }

    private func assertNotLocal(_ hosts: [String], file: StaticString = #filePath, line: UInt = #line) {
        for host in hosts {
            XCTAssertFalse(isLocalNetworkHost(host), "\(host) should not be local", file: file, line: line)
        }
    }

    func testTenSlashEightBoundaries() {
        assertLocal(["10.0.0.0", "10.0.0.1", "10.255.255.255"])
        assertNotLocal(["9.255.255.255", "11.0.0.0"])
    }

    func testOneSevenTwoSlashTwelveBoundaries() {
        assertLocal(["172.16.0.0", "172.20.1.1", "172.31.255.255"])
        assertNotLocal(["172.15.255.255", "172.32.0.0"])
    }

    func testOneNineTwoOneSixEightBoundaries() {
        assertLocal(["192.168.0.0", "192.168.1.10", "192.168.255.255"])
        assertNotLocal(["192.167.255.255", "192.169.0.0"])
    }

    func testLinkLocalIPv4() {
        assertLocal(["169.254.0.0", "169.254.169.254", "169.254.255.255"])
        assertNotLocal(["169.253.255.255", "169.255.0.0"])
    }

    func testCarrierGradeNATAndLoopbackAreNotLocalNetwork() {
        // VPNs such as Tailscale use 100.64/10: that traffic does not need the permission.
        assertNotLocal(["100.64.0.1", "100.100.100.100", "100.127.255.255", "127.0.0.1"])
    }

    func testPublicIPv4() {
        assertNotLocal(["8.8.8.8", "1.1.1.1", "203.0.113.5", "0.0.0.0"])
    }

    func testMalformedIPv4IsNotLocal() {
        assertNotLocal(["10.0.0", "10.0.0.256", "10.0.0.1.1", "10..0.1", "10.0.0.-1", "10.0.0.a", "192.168.1."])
    }

    func testIPv6LinkLocalBoundaries() {
        assertLocal(["fe80::1", "fe80::", "febf::1", "FE80::ABCD"])
        assertNotLocal(["fe7f::1", "fec0::1"])
    }

    func testIPv6UniqueLocalBoundaries() {
        assertLocal(["fc00::1", "fd12:3456:789a::1", "fdff::1"])
        assertNotLocal(["fbff::1", "fe00::1"])
    }

    func testBracketedAndZonedIPv6() {
        assertLocal(["[fe80::1]", "fe80::1%en0", "[fe80::1%en0]", "[fd00::5]"])
        assertNotLocal(["[2001:db8::1]", "2001:db8::1", "::1", "[::1]"])
    }

    func testMalformedIPv6IsNotLocal() {
        assertNotLocal(["fe80", "fe80:", "gggg::1", "fe80::zz", ":fe80::1", "fe800::1"])
    }

    func testDotLocalNames() {
        assertLocal(["printer.local", "my-mac.local.", "PRINTER.LOCAL", "a.b.local"])
        assertNotLocal(["local", ".local", "localhost", "example.com", "locale.example.com", "mylocal", "x.local.example.com"])
    }

    func testEmptyAndPublicNames() {
        assertNotLocal(["", "  ", "github.com"])
    }
}
