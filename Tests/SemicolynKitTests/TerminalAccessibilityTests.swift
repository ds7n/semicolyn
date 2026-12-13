// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import SemicolynKit

final class TerminalAccessibilityTests: XCTestCase {
    private func actions(selection: Bool = false, clipboard: Bool = false,
                         tmux: Bool = false, local: Bool = true) -> [TerminalAccessibilityAction] {
        terminalAccessibilityActions(hasSelection: selection, clipboardHasText: clipboard,
                                     tmuxOnScreen: tmux, localScrollback: local)
    }

    func testRawShellIdleOffersOnlySelectAll() {
        XCTAssertEqual(actions(), [.selectAll])
    }

    func testRawShellWithSelectionAndClipboardOffersEverythingInOrder() {
        XCTAssertEqual(actions(selection: true, clipboard: true), [.copy, .selectAll, .paste])
    }

    func testCopyNeedsASelection() {
        XCTAssertFalse(actions(clipboard: true).contains(.copy))
        XCTAssertTrue(actions(selection: true).contains(.copy))
    }

    func testPasteNeedsClipboardText() {
        XCTAssertFalse(actions(selection: true).contains(.paste))
        XCTAssertTrue(actions(clipboard: true).contains(.paste))
    }

    func testTmuxOffersWindowsZoomAndScrollButNotSelectAll() {
        XCTAssertEqual(actions(tmux: true, local: false),
                       [.nextWindow, .previousWindow, .zoomPane, .scrollUp, .scrollDown])
    }

    func testTmuxFullOrder() {
        XCTAssertEqual(actions(selection: true, clipboard: true, tmux: true, local: false),
                       [.copy, .paste, .nextWindow, .previousWindow, .zoomPane, .scrollUp, .scrollDown])
    }

    func testFullScreenProgramWithoutTmuxScrollsButHasNoWindowActions() {
        XCTAssertEqual(actions(local: false), [.scrollUp, .scrollDown])
    }

    func testLocalScrollbackNeverOffersScrollActions() {
        let all = actions(selection: true, clipboard: true, tmux: false, local: true)
        XCTAssertFalse(all.contains(.scrollUp))
        XCTAssertFalse(all.contains(.scrollDown))
    }

    func testTitlesAreExactAndUnique() {
        let titles = TerminalAccessibilityAction.allCases.map(\.title)
        XCTAssertEqual(titles, ["Copy", "Select all", "Paste", "Next window", "Previous window",
                                "Zoom pane", "Scroll up", "Scroll down"])
        XCTAssertEqual(Set(titles).count, titles.count)
    }

    func testAnnouncementsAreExact() {
        XCTAssertEqual(TerminalAccessibilityAction.allCases.map(\.announcement),
                       ["Copied", "Selected all", "Pasted", "Next window", "Previous window",
                        "Pane zoom toggled", "Scrolled up", "Scrolled down"])
    }
}

final class WindowMenuActionTests: XCTestCase {
    func testTitlesAreExact() {
        XCTAssertEqual(WindowMenuAction.allCases.map(\.title),
                       ["Split Right", "Split Down", "Close Pane", "New Window", "Zoom / Unzoom Pane",
                        "Next Window", "Previous Window"])
    }
}
