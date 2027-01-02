// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import SemicolynKit

final class TerminalMenuTests: XCTestCase {
    func testRawShellSelectionOffersCopySelectAllPaste() {
        XCTAssertEqual(terminalMenuItems(hasSelection: true, canSelectWord: false, canPaste: true,
                                         tmuxOnScreen: false, localScrollback: true),
                       [.copy, .selectAll, .paste, .insertPhoto])
    }

    func testRawShellLongPressOffersSelectSelectAllPaste() {
        XCTAssertEqual(terminalMenuItems(hasSelection: false, canSelectWord: true, canPaste: true,
                                         tmuxOnScreen: false, localScrollback: true),
                       [.select, .selectAll, .paste, .insertPhoto])
    }

    func testTmuxNeverOffersSelectAllButOffersZoomPane() {
        XCTAssertEqual(terminalMenuItems(hasSelection: true, canSelectWord: false, canPaste: true,
                                         tmuxOnScreen: true, localScrollback: false),
                       [.copy, .paste, .insertPhoto, .zoomPane])
        // Even if the terminal still reported local scrollback, tmux on screen wins.
        XCTAssertFalse(terminalMenuItems(hasSelection: false, canSelectWord: true, canPaste: false,
                                         tmuxOnScreen: true, localScrollback: true).contains(.selectAll))
    }

    func testFullScreenAppOffersNoSelectAll() {
        XCTAssertEqual(terminalMenuItems(hasSelection: true, canSelectWord: false, canPaste: false,
                                         tmuxOnScreen: false, localScrollback: false),
                       [.copy, .insertPhoto])
    }

    func testWithNothingElseOnlyInsertPhotoIsOffered() {
        XCTAssertEqual(terminalMenuItems(hasSelection: false, canSelectWord: false, canPaste: false,
                                         tmuxOnScreen: false, localScrollback: false), [.insertPhoto])
    }

    func testSelectionWinsOverSelectWord() {
        XCTAssertEqual(terminalMenuItems(hasSelection: true, canSelectWord: true, canPaste: false,
                                         tmuxOnScreen: false, localScrollback: false), [.copy, .insertPhoto])
    }
}
