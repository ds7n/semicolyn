// Tests/SemicolynKitTests/HostEditorDraftTests.swift
// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import SemicolynKit

final class HostEditorDraftTests: XCTestCase {
    private func snapshot(_ host: SemicolynKit.Host, use: Bool = false, text: String = "") -> HostEditorSnapshot {
        HostEditorSnapshot(host: host, usePassword: use, passwordText: text)
    }

    /// The editor's real starting path: the working host IS the snapshot's host, so an
    /// untouched form compares clean (two separately built blank hosts never would, as
    /// their ids differ).
    func testUntouchedNewHostFromTheRealFactoryHasNoChanges() {
        let start = HostEditorSnapshot.forNewHost()
        let current = HostEditorSnapshot(host: start.host, usePassword: start.usePassword, passwordText: "")
        XCTAssertFalse(hostEditorHasChanges(initial: start, current: current))
        XCTAssertEqual(start.host.label, "")
        XCTAssertEqual(start.host.hostName, "")
        // Why the shared id matters: a second blank draft is a different host.
        XCTAssertTrue(hostEditorHasChanges(initial: HostEditorSnapshot.forNewHost(),
                                           current: HostEditorSnapshot.forNewHost()))
    }

    func testDuplicateTemplateOpensCleanAndKeepsItsFields() {
        let template = Host(id: UUID(), label: "web copy", hostName: "w.example.com")
        let start = HostEditorSnapshot.forNewHost(template: template)
        XCTAssertEqual(start.host, template)
        XCTAssertFalse(hostEditorHasChanges(initial: start, current: start))
    }

    func testEditingAHostWithASavedPasswordStartsWithTheToggleOn() {
        var h = Host(id: UUID(), label: "web", hostName: "w")
        XCTAssertFalse(HostEditorSnapshot.forEditing(h).usePassword)
        h.passwordRef = .explicit(h.id)
        let start = HostEditorSnapshot.forEditing(h)
        XCTAssertTrue(start.usePassword)
        XCTAssertFalse(hostEditorHasChanges(initial: start, current: start))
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
