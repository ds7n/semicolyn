// Tests/SemicolynKitTests/HostEditorDraftTests.swift
// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import SemicolynKit

final class HostEditorDraftTests: XCTestCase {
    private func snapshot(_ host: SemicolynKit.Host, use: Bool = false, text: String = "") -> HostEditorSnapshot {
        HostEditorSnapshot(host: host, usePassword: use, passwordText: text)
    }

    func testUntouchedNewHostHasNoChanges() {
        let h = Host(id: UUID(), label: "", hostName: "")
        XCTAssertFalse(hostEditorHasChanges(initial: snapshot(h), current: snapshot(h)))
    }

    func testTypingANameIsAChange() {
        let h = Host(id: UUID(), label: "", hostName: "")
        var edited = h
        edited.label = "x"
        XCTAssertTrue(hostEditorHasChanges(initial: snapshot(h), current: snapshot(edited)))
    }

    func testRevertingAnEditIsNoChange() {
        let h = Host(id: UUID(), label: "web", hostName: "w.example.com")
        var edited = h
        edited.label = "other"
        edited.label = "web"
        XCTAssertFalse(hostEditorHasChanges(initial: snapshot(h), current: snapshot(edited)))
    }

    func testTypedPasswordIsAChange() {
        let h = Host(id: UUID(), label: "web", hostName: "w")
        XCTAssertTrue(hostEditorHasChanges(initial: snapshot(h), current: snapshot(h, use: true, text: "pw")))
    }

    func testTogglingSavedPasswordOffIsAChange() {
        var h = Host(id: UUID(), label: "web", hostName: "w")
        h.passwordRef = .explicit(h.id)
        XCTAssertTrue(hostEditorHasChanges(initial: snapshot(h, use: true), current: snapshot(h, use: false)))
    }

    func testPasswordRowStates() {
        XCTAssertEqual(passwordRowState(usePassword: false, hasSavedPassword: true, changing: false, text: ""), .off)
        XCTAssertEqual(passwordRowState(usePassword: true, hasSavedPassword: true, changing: false, text: ""), .saved)
        XCTAssertEqual(passwordRowState(usePassword: true, hasSavedPassword: true, changing: true, text: ""), .enteringEmpty)
        XCTAssertEqual(passwordRowState(usePassword: true, hasSavedPassword: true, changing: true, text: "n"), .entering)
        XCTAssertEqual(passwordRowState(usePassword: true, hasSavedPassword: false, changing: false, text: ""), .enteringEmpty)
        XCTAssertEqual(passwordRowState(usePassword: true, hasSavedPassword: false, changing: false, text: "pw"), .entering)
    }
}
