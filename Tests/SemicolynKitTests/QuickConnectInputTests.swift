// Tests/SemicolynKitTests/QuickConnectInputTests.swift
// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import SemicolynKit

final class QuickConnectInputTests: XCTestCase {
    func testLeadingSSHCommandWordIsAccepted() {
        XCTAssertEqual(parseQuickConnectAddress("ssh alice@host.example"),
                       SSHConnectTarget(host: "host.example", user: "alice", port: nil))
        XCTAssertEqual(parseQuickConnectAddress("  SSH   host:2222 "),
                       SSHConnectTarget(host: "host", user: nil, port: 2222))
    }

    func testBareIPv6IsKeptWhole() {
        XCTAssertEqual(parseQuickConnectAddress("fe80::1"),
                       SSHConnectTarget(host: "fe80::1", user: nil, port: nil))
        XCTAssertEqual(parseQuickConnectAddress("alice@fe80::1"),
                       SSHConnectTarget(host: "fe80::1", user: "alice", port: nil))
        XCTAssertEqual(parseQuickConnectAddress("[fe80::1]:2222"),
                       SSHConnectTarget(host: "fe80::1", user: nil, port: 2222))
    }

    func testUserlessAddressWithoutDefaultUserNeedsAUser() {
        let target = SSHConnectTarget(host: "example.com", user: nil, port: 2222)
        XCTAssertEqual(quickConnectInput("example.com:2222", defaultUser: nil), .needsUser(target))
        XCTAssertEqual(quickConnectInput("example.com:2222", defaultUser: ""), .needsUser(target))
    }

    func testUserlessAddressWithADefaultUserIsReady() {
        XCTAssertEqual(quickConnectInput("example.com", defaultUser: "bob"),
                       .ready(SSHConnectTarget(host: "example.com", user: nil, port: nil)))
    }

    func testAddressWithUserIsReadyWithoutDefault() {
        XCTAssertEqual(quickConnectInput("alice@example.com", defaultUser: nil),
                       .ready(SSHConnectTarget(host: "example.com", user: "alice", port: nil)))
    }

    func testHostCharactersAreCheckedLikeTheEditor() {
        XCTAssertNil(parseQuickConnectAddress("ho$t.example"))
        XCTAssertNil(parseQuickConnectAddress("a,b.example"))
        XCTAssertEqual(parseQuickConnectAddress("bücher.example")?.host, "bücher.example")
        XCTAssertEqual(quickConnectInput("ho$t", defaultUser: "u"),
                       .invalid("That isn't a valid address. Use user@host or host:port, with a port from 1 to 65535."))
    }

    func testPasswordInAnSSHLinkIsDroppedAndNeverBecomesTheLabel() {
        let target = parseQuickConnectAddress("ssh://alice:secret@example.com:2200")
        XCTAssertEqual(target, SSHConnectTarget(host: "example.com", user: "alice", port: 2200))
        let host = newHost(for: try! XCTUnwrap(target), id: UUID())
        XCTAssertEqual(host.label, "alice@example.com")
        XCTAssertFalse(host.label.contains("secret"))
        XCTAssertEqual(host.user, .explicit("alice"))
    }

    func testEmptyInput() {
        XCTAssertEqual(quickConnectInput("  \n", defaultUser: nil), .empty)
    }

    func testRefusalsSayWhy() {
        XCTAssertEqual(quickConnectInput("host/path", defaultUser: "u"),
                       .invalid("Enter just user@host or host:port, without a path."))
        XCTAssertEqual(quickConnectInput("a b c", defaultUser: "u"),
                       .invalid("Enter just user@host or host:port, with no spaces or options."))
        XCTAssertEqual(quickConnectInput("host:70000", defaultUser: "u"),
                       .invalid("That isn't a valid address. Use user@host or host:port, with a port from 1 to 65535."))
        XCTAssertEqual(quickConnectInput("ssh://", defaultUser: "u"),
                       .invalid("That link isn't a valid ssh:// address. Use ssh://user@host:port."))
    }

    func testEnteredUserIsAppliedOnlyWhenTargetHasNone() {
        let bare = SSHConnectTarget(host: "h", user: nil, port: 22)
        XCTAssertEqual(quickConnectTarget(bare, user: " carol "), SSHConnectTarget(host: "h", user: "carol", port: 22))
        XCTAssertEqual(quickConnectTarget(bare, user: "  "), bare)
        let withUser = SSHConnectTarget(host: "h", user: "dave", port: nil)
        XCTAssertEqual(quickConnectTarget(withUser, user: "carol"), withUser)
    }

    // MARK: Host list subtitle and quick-connect label

    func testQuickConnectedHostIsLabelledUserAtHost() {
        let id = UUID()
        XCTAssertEqual(newHost(for: SSHConnectTarget(host: "example.com", user: "alice", port: nil), id: id).label,
                       "alice@example.com")
        XCTAssertEqual(newHost(for: SSHConnectTarget(host: "example.com", user: nil, port: nil), id: id).label,
                       "example.com")
    }

    func testSubtitleOmitsDefaultsAndDuplicates() {
        let defaults = Defaults()
        // Plain host: address, no user, port 22, SSH: nothing to add beyond the title.
        let plain = Host(id: UUID(), label: "web", hostName: "web.example.com")
        XCTAssertEqual(hostRowSubtitle(plain, defaults: defaults), "web.example.com")
        // A quick-connected host already shows user@host as its title.
        let quick = newHost(for: SSHConnectTarget(host: "example.com", user: "alice", port: nil), id: UUID())
        XCTAssertNil(hostRowSubtitle(quick, defaults: defaults))
        let quickBare = newHost(for: SSHConnectTarget(host: "example.com"), id: UUID())
        XCTAssertNil(hostRowSubtitle(quickBare, defaults: defaults))
    }

    func testSubtitleShowsUserPortAndMosh() {
        var host = Host(id: UUID(), label: "box", hostName: "box.example.com",
                        user: .explicit("alice"), port: .explicit(2222))
        host.transport = .explicit(.mosh)
        XCTAssertEqual(hostRowSubtitle(host, defaults: Defaults()), "alice@box.example.com:2222 \u{00B7} Mosh")
    }

    func testSubtitleDistinguishesHostsThatDifferOnlyByUser() {
        let a = Host(id: UUID(), label: "db", hostName: "db.example.com", user: .explicit("root"))
        let b = Host(id: UUID(), label: "db", hostName: "db.example.com", user: .explicit("app"))
        XCTAssertEqual(hostRowSubtitle(a, defaults: Defaults()), "root@db.example.com")
        XCTAssertEqual(hostRowSubtitle(b, defaults: Defaults()), "app@db.example.com")
    }

    func testSubtitleUsesDefaultsPortAndUserAndBracketsIPv6() {
        var defaults = Defaults()
        defaults.user = .explicit("bob")
        defaults.port = .explicit(2200)
        let host = Host(id: UUID(), label: "v6", hostName: "fe80::1")
        XCTAssertEqual(hostRowSubtitle(host, defaults: defaults), "bob@[fe80::1]:2200")
    }

    func testSubtitleUsesMoshFromDefaults() {
        var defaults = Defaults()
        defaults.transport = .explicit(.mosh)
        let host = Host(id: UUID(), label: "h", hostName: "h")
        XCTAssertEqual(hostRowSubtitle(host, defaults: defaults), "Mosh")
    }
}

final class HostListLoadTests: XCTestCase {
    func testHostsWinWhenAnyAreReadable() {
        XCTAssertEqual(hostListLoad(hostCount: 3, readFailed: false, protectedDataAvailable: true), .hosts)
        XCTAssertEqual(hostListLoad(hostCount: 1, readFailed: false, protectedDataAvailable: false), .hosts)
    }

    func testEmptyIsGenuineOnlyWhenProtectedDataIsAvailable() {
        XCTAssertEqual(hostListLoad(hostCount: 0, readFailed: false, protectedDataAvailable: true), .empty)
        XCTAssertEqual(hostListLoad(hostCount: 0, readFailed: false, protectedDataAvailable: false), .unreadable)
    }

    func testAReadErrorWithNothingLoadedIsUnreadable() {
        XCTAssertEqual(hostListLoad(hostCount: 0, readFailed: true, protectedDataAvailable: true), .unreadable)
    }

    func testAFailedReloadKeepsThePreviousHostsOnScreenAsStale() {
        XCTAssertEqual(hostListLoad(hostCount: 2, readFailed: true, protectedDataAvailable: true), .hostsStale)
        XCTAssertEqual(hostListLoad(hostCount: 1, readFailed: true, protectedDataAvailable: false), .hostsStale)
    }
}
