// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import SemicolynKit

/// Hardware-keyboard window/pane shortcuts drive plain tmux through the gesture
/// layer's private bindings, only while plain tmux is attached.
final class KeyboardTmuxActionTests: XCTestCase {
    /// Resolve a real chord through the catalog, then map it, so a catalog rebinding
    /// that breaks a shortcut fails here too.
    private func action(_ input: String, shift: Bool = false, tmux: Bool = true) -> TmuxAction? {
        guard let command = KeyboardCommandCatalog.command(
            for: KeyboardChord(input: input, command: true, shift: shift)) else {
            XCTFail("chord \(input) shift=\(shift) is unbound")
            return nil
        }
        return keyboardTmuxAction(for: command, plainTmuxAttached: tmux)
    }

    // MARK: - tmux attached: each shortcut maps to its action

    func testCommandTIsNewWindow() {
        XCTAssertEqual(action("t"), .newWindow)
    }

    func testShiftCommandRightBracketIsNextWindow() {
        XCTAssertEqual(action("]", shift: true), .nextWindow)
    }

    func testShiftCommandLeftBracketIsPreviousWindow() {
        XCTAssertEqual(action("[", shift: true), .previousWindow)
    }

    func testCommandRightBracketIsNextPane() {
        // The catalog binds ⌘] to "Next Pane" (⇧⌘] is "Next Window").
        XCTAssertEqual(action("]"), .cyclePane)
    }

    func testCommandDAndPipeSplitSideBySide() {
        XCTAssertEqual(action("d"), .splitHorizontal)
        XCTAssertEqual(action("|"), .splitHorizontal)
        XCTAssertEqual(TmuxAction.splitHorizontal.controlCommand(session: "s"), "split-window -h -t =s:")
    }

    func testShiftCommandDAndMinusSplitBelow() {
        XCTAssertEqual(action("d", shift: true), .splitVertical)
        XCTAssertEqual(action("-"), .splitVertical)
        XCTAssertEqual(TmuxAction.splitVertical.controlCommand(session: "s"), "split-window -v -t =s:")
    }

    /// The exact command each mapped shortcut sends (aimed at the app's session).
    func testMappedShortcutsSendExactCommands() {
        XCTAssertEqual(action("t")?.controlCommand(session: "w-mobile-1"), "new-window -t =w-mobile-1:")
        XCTAssertEqual(action("]", shift: true)?.controlCommand(session: "w-mobile-1"), "next-window -t =w-mobile-1")
        XCTAssertEqual(action("[", shift: true)?.controlCommand(session: "w-mobile-1"), "previous-window -t =w-mobile-1")
        XCTAssertEqual(action("]")?.controlCommand(session: "w-mobile-1"), "select-pane -t =w-mobile-1:.+")
        XCTAssertEqual(action("d")?.controlCommand(session: "w-mobile-1"), "split-window -h -t =w-mobile-1:")
        XCTAssertEqual(action("-")?.controlCommand(session: "w-mobile-1"), "split-window -v -t =w-mobile-1:")
    }

    // MARK: - Every tmux shortcut in the catalog has an action

    /// A shortcut that needs tmux must map to an action, and one that does not
    /// must map to none: a listed shortcut that did nothing is what this guards.
    func testRequiresTmuxMatchesHavingABoundAction() {
        for spec in KeyboardCommandCatalog.all {
            let action = keyboardTmuxAction(for: spec.command, plainTmuxAttached: true)
            XCTAssertEqual(action != nil, spec.command.requiresTmux, "\(spec.title)")
        }
    }

    func testNonTmuxCommandsMapToNil() {
        for command: KeyboardCommand in [.clearScreen, .copy, .paste, .newConnection,
                                         .reconnect, .disconnect, .openLauncher, .settings, .tips] {
            XCTAssertNil(keyboardTmuxAction(for: command, plainTmuxAttached: true), "\(command)")
        }
    }

    // MARK: - no tmux: nothing maps

    func testNoTmuxMapsEveryShortcutToNil() {
        for spec in KeyboardCommandCatalog.all {
            XCTAssertNil(keyboardTmuxAction(for: spec.command, plainTmuxAttached: false),
                         "\(spec.title) must do nothing without tmux")
        }
        XCTAssertNil(action("t", tmux: false))
        XCTAssertNil(action("d", tmux: false))
    }
}
