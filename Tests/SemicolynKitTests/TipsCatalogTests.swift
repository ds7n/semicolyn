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
        for needed in ["Scroll", "Move the cursor or change pane", "Switch tmux windows", "Select text",
                       "Copy and paste", "Zoom a pane", "Panes and windows", "Hide the keyboard",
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
        let body = tip("Move the cursor or change pane")?.body ?? ""
        XCTAssertTrue(body.contains("brings the keyboard back does neither"))
        XCTAssertTrue(body.contains("double or triple tap never moves anything"))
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

    func testNoDashesOrInternalIdentifiers() {
        for t in allTips {
            for text in [t.title, t.body] {
                XCTAssertFalse(text.contains("\u{2014}") || text.contains("\u{2013}"), text)
            }
        }
    }
}
