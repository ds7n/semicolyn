// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only

import XCTest
@testable import SemicolynKit

/// M-57: the Settings tree (un-headed Appearance/Terminal, then Input, Connections,
/// Privacy, Help, Developer).
final class SettingsSectionTests: XCTestCase {
    func testGroupHeadersInOrder() {
        XCTAssertEqual(SettingsLayout.groups.map(\.header),
                       [nil, "Input", "Connections", "Privacy", "Help", "Developer", nil])
    }

    func testGroupRowsInOrder() {
        XCTAssertEqual(SettingsLayout.groups.map(\.sections), [
            [.appearance, .terminal],
            [.keybar, .macros, .keyboard],
            [.defaults, .sshKeys, .knownHosts],
            [.privacy],
            [.tips, .about],
            [.diagnostics],
            [.eraseAllData],
        ])
    }

    func testEverySectionAppearsExactlyOnce() {
        let listed = SettingsLayout.groups.flatMap(\.sections)
        XCTAssertEqual(listed.count, SettingsSection.allCases.count)
        XCTAssertEqual(Set(listed), Set(SettingsSection.allCases))
    }

    func testRowTitles() {
        XCTAssertEqual(SettingsLayout.groups.flatMap(\.sections).map(\.title), [
            "Appearance", "Terminal",
            "Keybar", "Macros", "Keyboard & Shortcuts",
            "Connection Defaults", "SSH Keys", "Known Hosts",
            "Suggestions & Privacy",
            "Tips & Gestures", "About",
            "Diagnostics",
            "Erase All Data",
        ])
    }

    func testSymbolsAreDistinct() {
        let symbols = SettingsSection.allCases.map(\.symbol)
        XCTAssertEqual(Set(symbols).count, symbols.count)
        XCTAssertEqual(SettingsSection.macros.symbol, "command")
    }

    func testKeybarAndKeyboardRowsAreTellableApart() {
        XCTAssertNotEqual(SettingsSection.keybar.symbol, SettingsSection.keyboard.symbol)
        XCTAssertNotEqual(SettingsSection.keybar.title, SettingsSection.keyboard.title)
    }

    func testEraseAllDataIsTheLastRootRow() {
        XCTAssertEqual(SettingsLayout.groups.last?.sections, [.eraseAllData])
        XCTAssertEqual(SettingsSection.eraseAllData.symbol, "trash")
    }

    func testExperimentalAndLauncherAreGone() {
        XCTAssertNil(SettingsSection(rawValue: "experimental"))
        XCTAssertNil(SettingsSection(rawValue: "launcher"))
    }
}
