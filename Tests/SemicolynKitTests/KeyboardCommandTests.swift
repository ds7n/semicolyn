// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import SemicolynKit

/// The hardware-keyboard Cmd-shortcut catalog (Phase 4e): the data behind the
/// `UIKeyCommand` registrations and the ⌘-hold discoverability HUD. The App tier
/// turns each entry into a `UIKeyCommand`; this layer is the pure source of truth
/// (external-keyboard spec "Cmd-shortcut map").
final class KeyboardCommandTests: XCTestCase {
    private func resolve(command input: String, shift: Bool = false) -> KeyboardCommand? {
        KeyboardCommandCatalog.command(for:
            KeyboardChord(input: input, command: true, shift: shift))
    }

    // MARK: - Representative resolutions

    func testNewWindowIsCommandT() {
        XCTAssertEqual(resolve(command: "t"), .newWindow)
    }

    /// ⌘W, ⌘1 to ⌘9 and ⌘[ were listed but did nothing (no private tmux binding), so
    /// they are unbound now rather than advertised.
    func testShortcutsWithNoActionAreNotInTheCatalog() {
        XCTAssertNil(resolve(command: "w"))
        XCTAssertNil(resolve(command: "["))
        for n in 1...9 { XCTAssertNil(resolve(command: String(n)), "⌘\(n)") }
        let titles = KeyboardCommandCatalog.all.map(\.title)
        XCTAssertFalse(titles.contains("Close Window"))
        XCTAssertFalse(titles.contains("Previous Pane"))
        XCTAssertFalse(titles.contains { $0.hasPrefix("Switch to Window") })
    }

    func testSettingsIsCommandComma() {
        XCTAssertEqual(resolve(command: ","), .settings)
    }

    func testTipsIsCommandQuestion() {
        XCTAssertEqual(resolve(command: "?"), .tips)
    }

    func testDisconnectIsShiftCommandW() {
        XCTAssertEqual(resolve(command: "w", shift: true), .disconnect)
        // ⌘W (no shift) is unbound: it does not collide with Disconnect.
        XCTAssertNil(resolve(command: "w"))
    }

    func testDisconnectHudTitle() {
        let titles = KeyboardCommandCatalog.all.filter { $0.command == .disconnect }.map(\.title)
        XCTAssertEqual(titles, ["Disconnect"])
    }

    func testSplitTitlesMatchThePaneDialog() {
        // M-99: shortcut names match the Pad long-press dialog ("Split Right" / "Split Down").
        let right = KeyboardCommandCatalog.all.filter { $0.command == .splitVertical }.map(\.title)
        let down = KeyboardCommandCatalog.all.filter { $0.command == .splitHorizontal }.map(\.title)
        XCTAssertEqual(right, ["Split Right", "Split Right"])
        XCTAssertEqual(down, ["Split Down", "Split Down"])
    }

    func testNoZoomShortcutsAndMinusStaysSplitDown() {
        // D-12: pinch only; ⌘= and ⌘0 are unbound, ⌘- keeps the split alias.
        XCTAssertNil(resolve(command: "="))
        XCTAssertNil(resolve(command: "0"))
        XCTAssertEqual(resolve(command: "-"), .splitHorizontal)
    }

    func testLauncherIsShiftCommandP() {
        XCTAssertEqual(resolve(command: "p", shift: true), .openLauncher)
    }

    // MARK: - Prev/next disambiguation by shift

    func testPrevNextWindowUseShiftBracket() {
        XCTAssertEqual(resolve(command: "[", shift: true), .prevWindow)
        XCTAssertEqual(resolve(command: "]", shift: true), .nextWindow)
    }

    func testNextPaneUsesPlainRightBracket() {
        XCTAssertEqual(resolve(command: "]"), .nextPane)
    }

    // MARK: - Split aliases (two shortcuts, one action each)

    func testVerticalSplitHasTwoAliasesForOneAction() {
        XCTAssertEqual(resolve(command: "d"), .splitVertical)         // ⌘D
        XCTAssertEqual(resolve(command: "|"), .splitVertical)         // ⌘|
    }

    func testHorizontalSplitHasTwoAliasesForOneAction() {
        XCTAssertEqual(resolve(command: "d", shift: true), .splitHorizontal)  // ⇧⌘D
        XCTAssertEqual(resolve(command: "-"), .splitHorizontal)              // ⌘-
    }

    // MARK: - Negative cases

    func testUnboundChordResolvesToNil() {
        XCTAssertNil(resolve(command: "z"))
    }

    func testCharacterWithoutCommandIsNotAShortcut() {
        // A bare "t" (no Cmd) is terminal input, never a shortcut.
        XCTAssertNil(KeyboardCommandCatalog.command(for:
            KeyboardChord(input: "t", command: false)))
    }

    // MARK: - Catalog integrity

    func testEveryEntryHasANonEmptyHudTitle() {
        for entry in KeyboardCommandCatalog.all {
            XCTAssertFalse(entry.title.isEmpty, "\(entry.command) has an empty HUD title")
        }
    }

    func testNoTwoEntriesShareAChord() {
        let chords = KeyboardCommandCatalog.all.map(\.chord)
        XCTAssertEqual(Set(chords).count, chords.count, "duplicate chord binding in the catalog")
    }

    func testCatalogCoversEveryDistinctAction() {
        // Each distinct action from the spec must appear at least once.
        // (⌘F/find is intentionally absent, deferred, see the external-keyboard spec.)
        let actions = Set(KeyboardCommandCatalog.all.map(\.command))
        let expected: Set<KeyboardCommand> = [
            .newWindow, .prevWindow, .nextWindow,
            .nextPane, .splitVertical, .splitHorizontal,
            .clearScreen, .copy, .paste, .newConnection, .reconnect, .disconnect,
            .openLauncher, .settings, .tips,
        ]
        for action in expected {
            XCTAssertTrue(actions.contains(action), "catalog is missing \(action)")
        }
    }

    // MARK: - App-registered shortcuts (⌘C/⌘V are left to the system edit actions)

    func testAppRegisteredLeavesCopyAndPasteToTheSystem() {
        // ⌘V must reach the terminal's standard `paste:` (no "Allow Paste" prompt),
        // so neither edit chord gets an app shortcut that would shadow it.
        for tmux in [false, true] {
            let commands = KeyboardCommandCatalog.appRegistered(tmuxOnScreen: tmux).map(\.command)
            XCTAssertFalse(commands.contains(.paste), "tmux=\(tmux)")
            XCTAssertFalse(commands.contains(.copy), "tmux=\(tmux)")
        }
    }

    func testAppRegisteredWithTmuxKeepsEveryOtherEntryInOrder() {
        let expected = KeyboardCommandCatalog.all.filter { $0.command != .copy && $0.command != .paste }
        XCTAssertEqual(KeyboardCommandCatalog.appRegistered(tmuxOnScreen: true), expected)
        XCTAssertEqual(KeyboardCommandCatalog.appRegistered(tmuxOnScreen: true).count,
                       KeyboardCommandCatalog.all.count - 2)
    }

    // MARK: - tmux-only shortcuts follow the tmux state

    private let tmuxOnly: Set<KeyboardCommand> = [
        .newWindow, .prevWindow, .nextWindow, .nextPane, .splitVertical, .splitHorizontal,
    ]

    func testRequiresTmuxIsExactlyTheWindowAndPaneCommands() {
        let all = Set(KeyboardCommandCatalog.all.map(\.command))
        XCTAssertEqual(Set(all.filter(\.requiresTmux)), tmuxOnly)
    }

    func testWithoutTmuxOnScreenNoTmuxShortcutIsRegistered() {
        let commands = KeyboardCommandCatalog.appRegistered(tmuxOnScreen: false).map(\.command)
        XCTAssertTrue(Set(commands).isDisjoint(with: tmuxOnly))
        // The rest stay: ⌘K, ⇧⌘R, ⇧⌘W, ⇧⌘P, ⌘, ⌘? and ⇧⌘N.
        XCTAssertEqual(Set(commands),
                       [.clearScreen, .newConnection, .reconnect, .disconnect, .openLauncher, .settings, .tips])
    }

    func testWithTmuxOnScreenTheTmuxShortcutsAreRegistered() {
        let commands = Set(KeyboardCommandCatalog.appRegistered(tmuxOnScreen: true).map(\.command))
        XCTAssertTrue(tmuxOnly.isSubset(of: commands))
    }

    func testListingHidesTmuxShortcutsOnlyWhenTmuxIsKnownToBeOff() {
        let off = KeyboardCommandCatalog.listed(tmuxOnScreen: false).map(\.command)
        XCTAssertTrue(Set(off).isDisjoint(with: tmuxOnly))
        XCTAssertEqual(KeyboardCommandCatalog.listed(tmuxOnScreen: true), KeyboardCommandCatalog.all)
        // No session at all (Settings from the host list): show everything.
        XCTAssertEqual(KeyboardCommandCatalog.listed(tmuxOnScreen: nil), KeyboardCommandCatalog.all)
    }

    func testCatalogStillListsPasteForTheHud() {
        // Tips and Settings > Keyboard & Shortcuts still show ⌘V; only the registration moves.
        XCTAssertEqual(resolve(command: "v"), .paste)
        XCTAssertEqual(resolve(command: "c"), .copy)
    }

    // Tips and Settings > Keyboard & Shortcuts list chords as glyphs in Apple's order (⌃⌥⇧⌘).
    func testChordGlyphs() {
        XCTAssertEqual(KeyboardChord(input: "p", command: true, shift: true).glyphs, "⇧⌘P")
        XCTAssertEqual(KeyboardChord(input: ",", command: true).glyphs, "⌘,")
        XCTAssertEqual(KeyboardChord(input: "x", command: true, shift: true, control: true, option: true).glyphs,
                       "⌃⌥⇧⌘X")
        XCTAssertEqual(KeyboardChord(input: "a").glyphs, "A")
    }
}
