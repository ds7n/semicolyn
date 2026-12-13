// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import SemicolynKit

final class TerminalMenuTests: XCTestCase {
    func testRawShellSelectionOffersCopySelectAllPaste() {
        XCTAssertEqual(terminalMenuItems(hasSelection: true, canSelectWord: false, clipboardHasText: true,
                                         tmuxOnScreen: false, localScrollback: true),
                       [.copy, .selectAll, .paste])
    }

    func testRawShellLongPressOffersSelectSelectAllPaste() {
        XCTAssertEqual(terminalMenuItems(hasSelection: false, canSelectWord: true, clipboardHasText: true,
                                         tmuxOnScreen: false, localScrollback: true),
                       [.select, .selectAll, .paste])
    }

    func testTmuxNeverOffersSelectAllButOffersZoomPane() {
        XCTAssertEqual(terminalMenuItems(hasSelection: true, canSelectWord: false, clipboardHasText: true,
                                         tmuxOnScreen: true, localScrollback: false),
                       [.copy, .paste, .zoomPane])
        // Even if the terminal still reported local scrollback, tmux on screen wins.
        XCTAssertFalse(terminalMenuItems(hasSelection: false, canSelectWord: true, clipboardHasText: false,
                                         tmuxOnScreen: true, localScrollback: true).contains(.selectAll))
    }

    func testFullScreenAppOffersNoSelectAll() {
        XCTAssertEqual(terminalMenuItems(hasSelection: true, canSelectWord: false, clipboardHasText: false,
                                         tmuxOnScreen: false, localScrollback: false),
                       [.copy])
    }

    func testNothingApplicableIsEmpty() {
        XCTAssertEqual(terminalMenuItems(hasSelection: false, canSelectWord: false, clipboardHasText: false,
                                         tmuxOnScreen: false, localScrollback: false), [])
    }

    func testSelectionWinsOverSelectWord() {
        XCTAssertEqual(terminalMenuItems(hasSelection: true, canSelectWord: true, clipboardHasText: false,
                                         tmuxOnScreen: false, localScrollback: false), [.copy])
    }
}
