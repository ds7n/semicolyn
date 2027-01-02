// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only

import XCTest
@testable import SemicolynKit

final class TipsCatalogTests: XCTestCase {
    private var allTips: [Tip] {
        TipsCatalog.touchGestures + TipsCatalog.keybarAndSuggestions
            + TipsCatalog.hardwareKeyboard + TipsCatalog.voiceOver
    }

    private func tip(_ title: String) -> Tip? { allTips.first { $0.title == title } }

    func testEveryTerminalGestureHasATip() {
        let titles = TipsCatalog.touchGestures.map(\.title)
        for needed in ["Scroll", "Tap at a shell prompt", "Tap in tmux", "Tap in full-screen programs",
                       "Touch and hold menu", "Arrow pad", "Control, Alt and Shift",
                       "Switch tmux windows", "Select text", "Zoom a pane", "Panes and windows", "Hide the keyboard",
                       "Text size", "Bell"] {
            XCTAssertTrue(titles.contains(needed), "missing tip: \(needed)")
        }
    }

    func testTitlesAreUniqueAndNothingIsBlank() {
        XCTAssertEqual(Set(allTips.map(\.title)).count, allTips.count)
        XCTAssertTrue(allTips.allSatisfy { !$0.title.isEmpty && !$0.body.isEmpty })
    }

    func testWindowSwipeTipSaysItNeedsMoreThanOneWindow() {
        XCTAssertTrue(tip("Switch tmux windows")?.body.contains("more than one tmux window") ?? false)
    }

    func testTapTipStatesBothSuppressions() {
        let shell = tip("Tap at a shell prompt")?.body ?? ""
        XCTAssertTrue(shell.contains("only brings the keyboard back"))
        XCTAssertTrue(shell.contains("first tap of a double or triple tap never moves the cursor"))
        let tmux = tip("Tap in tmux")?.body ?? ""
        XCTAssertTrue(tmux.contains("mouse on, a tap clicks the pane you tapped"))
        XCTAssertTrue(tmux.contains("mouse is off, a tap moves to the next pane"))
    }

    func testTipsUseTheMenuTitlesTheAppShows() {
        // The pane menu's own entry names must appear verbatim in the tip that lists them.
        let body = tip("Panes and windows")?.body ?? ""
        for action in WindowMenuAction.allCases {
            XCTAssertTrue(body.contains(action.title), "tip omits \(action.title)")
        }
    }

    func testThirdPartyKeyboardTipNamesTheSetting() {
        XCTAssertTrue(tip("Third-party keyboards")?.body.contains("Allow third-party keyboards") ?? false)
    }

    func testEveryVoiceOverActionNamedInTheTipIsARealActionTitle() {
        let body = (tip("Terminal actions")?.body ?? "").lowercased()
        for action in TerminalAccessibilityAction.allCases {
            XCTAssertTrue(body.contains(action.title.lowercased()), "tip omits \(action.title)")
        }
    }

    func testHoldMenuTipNamesTheRealMenuEntries() {
        let body = tip("Touch and hold menu")?.body ?? ""
        for item in [TerminalMenuItem.copy, .select, .selectAll, .paste, .insertPhoto, .zoomPane] {
            XCTAssertTrue(body.contains(item.title), "tip omits \(item.title)")
        }
    }

    func testMenuTitles() {
        XCTAssertEqual([TerminalMenuItem.copy, .select, .selectAll, .paste, .insertPhoto, .zoomPane].map(\.title),
                       ["Copy", "Select", "Select All", "Paste", "Insert Photo…", "Zoom Pane"])
    }

    func testBellTipsNameTheSettingRow() {
        XCTAssertTrue(tip("Bell")?.body.contains("Settings > Terminal > Bell") ?? false)
        XCTAssertTrue(tip("Bell announcement")?.body.contains("Announce with VoiceOver") ?? false)
    }

    func testNoEnDashOrEmDashAndNoFindingIdentifiers() {
        for t in allTips {
            for text in [t.title, t.body] {
                XCTAssertFalse(text.contains("\u{2014}") || text.contains("\u{2013}"), text)
                for prefix in ["LAUNCH-", "KEYBAR-", "SETTINGS-", "TERM-", "TMUX-", "CONNECT-"] {
                    XCTAssertFalse(text.contains(prefix), text)
                }
            }
        }
    }
}
