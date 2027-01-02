// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import SemicolynKit

final class TerminalAccessibilityTests: XCTestCase {
    private func actions(selection: Bool = false, clipboard: Bool = false,
                         tmux: Bool = false, local: Bool = true) -> [TerminalAccessibilityAction] {
        terminalAccessibilityActions(hasSelection: selection, canPaste: clipboard,
                                     tmuxOnScreen: tmux, localScrollback: local)
    }

    func testRawShellIdleOffersSelectAllAndInsertPhoto() {
        XCTAssertEqual(actions(), [.selectAll, .insertPhoto])
    }

    func testRawShellWithSelectionAndClipboardOffersEverythingInOrder() {
        XCTAssertEqual(actions(selection: true, clipboard: true), [.copy, .selectAll, .paste, .insertPhoto])
    }

    func testCopyNeedsASelection() {
        XCTAssertFalse(actions(clipboard: true).contains(.copy))
        XCTAssertTrue(actions(selection: true).contains(.copy))
    }

    func testPasteNeedsClipboardText() {
        XCTAssertFalse(actions(selection: true).contains(.paste))
        XCTAssertTrue(actions(clipboard: true).contains(.paste))
    }

    func testTmuxOffersSelectLineScreenWindowsZoomAndScrollButNotSelectAll() {
        XCTAssertEqual(actions(tmux: true, local: false),
                       [.selectLine, .selectScreen, .insertPhoto, .nextWindow, .previousWindow, .zoomPane,
                        .scrollUp, .scrollDown])
    }

    func testTmuxFullOrder() {
        XCTAssertEqual(actions(selection: true, clipboard: true, tmux: true, local: false),
                       [.copy, .selectLine, .selectScreen, .paste, .insertPhoto, .nextWindow, .previousWindow, .zoomPane,
                        .scrollUp, .scrollDown])
    }

    func testFullScreenProgramWithoutTmuxSelectsAndScrollsButHasNoWindowActions() {
        XCTAssertEqual(actions(local: false), [.selectLine, .selectScreen, .insertPhoto, .scrollUp, .scrollDown])
    }

    func testSelectLineAndScreenAreOfferedExactlyWhereSelectAllIsNot() {
        for tmux in [false, true] {
            for local in [false, true] {
                let a = actions(tmux: tmux, local: local)
                let selectAll = a.contains(.selectAll)
                XCTAssertEqual(a.contains(.selectLine), !selectAll, "tmux=\(tmux) local=\(local)")
                XCTAssertEqual(a.contains(.selectScreen), !selectAll, "tmux=\(tmux) local=\(local)")
            }
        }
    }

    func testLocalScrollbackNeverOffersScrollActions() {
        let all = actions(selection: true, clipboard: true, tmux: false, local: true)
        XCTAssertFalse(all.contains(.scrollUp))
        XCTAssertFalse(all.contains(.scrollDown))
    }

    /// The rules shared with the edit menu stay the same list in every state.
    func testSharedRulesMatchTheEditMenuInEveryState() {
        let bools = [false, true]
        for sel in bools { for clip in bools { for tmux in bools { for local in bools {
            let menu = terminalMenuItems(hasSelection: sel, canSelectWord: false, canPaste: clip,
                                         tmuxOnScreen: tmux, localScrollback: local)
            let shared = actions(selection: sel, clipboard: clip, tmux: tmux, local: local)
                .filter { [.copy, .selectAll, .paste, .insertPhoto, .zoomPane].contains($0) }
            let asMenu: [TerminalMenuItem] = shared.map {
                switch $0 {
                case .copy: return .copy
                case .selectAll: return .selectAll
                case .paste: return .paste
                case .insertPhoto: return .insertPhoto
                default: return .zoomPane
                }
            }
            XCTAssertEqual(asMenu, menu, "sel=\(sel) clip=\(clip) tmux=\(tmux) local=\(local)")
        } } } }
    }

    func testTitlesAreExactAndUnique() {
        let titles = TerminalAccessibilityAction.allCases.map(\.title)
        XCTAssertEqual(titles, ["Copy", "Select all", "Select line", "Select screen", "Paste", "Insert photo", "Next window",
                                "Previous window", "Zoom pane", "Scroll up", "Scroll down"])
        XCTAssertEqual(Set(titles).count, titles.count)
    }

    func testAnnouncementsAreExact() {
        XCTAssertEqual(TerminalAccessibilityAction.allCases.map { $0.announcement(performed: true) },
                       ["Copied", "Selected all", "Selected line", "Selected screen", "Pasted", "Choose a photo", "Next window",
                        "Previous window", "Pane zoom toggled", "Scrolled up", "Scrolled down"])
    }

    func testFailedActionsNeverClaimSuccess() {
        XCTAssertEqual(TerminalAccessibilityAction.paste.announcement(performed: false), "Nothing to paste")
        XCTAssertEqual(TerminalAccessibilityAction.copy.announcement(performed: false), "Nothing selected")
        XCTAssertEqual(TerminalAccessibilityAction.zoomPane.announcement(performed: false), "Not available")
        XCTAssertEqual(TerminalAccessibilityAction.nextWindow.announcement(performed: false), "Not available")
    }
}

final class AccessibilitySelectionTests: XCTestCase {
    func testLineSelectionOutsideTmuxIsTheWholeRow() {
        let r = accessibilityLineSelection(cells: [], cursorCol: 7, cols: 80, tmuxOnScreen: false)
        XCTAssertEqual(r.start, 0)
        XCTAssertEqual(r.end, 79)
    }

    func testLineSelectionUnderTmuxStopsAtThePaneBorders() {
        // "ab|cd|ef": columns 0..7, borders at 2 and 5.
        let cells = ["a", "b", "\u{2502}", "c", "d", "\u{2502}", "e", "f"]
        let mid = accessibilityLineSelection(cells: cells, cursorCol: 4, cols: 8, tmuxOnScreen: true)
        XCTAssertEqual(mid.start, 3)
        XCTAssertEqual(mid.end, 4)
        let left = accessibilityLineSelection(cells: cells, cursorCol: 0, cols: 8, tmuxOnScreen: true)
        XCTAssertEqual(left.start, 0)
        XCTAssertEqual(left.end, 1)
        let right = accessibilityLineSelection(cells: cells, cursorCol: 7, cols: 8, tmuxOnScreen: true)
        XCTAssertEqual(right.start, 6)
        XCTAssertEqual(right.end, 7)
    }

    func testLineSelectionUnderTmuxWithoutBordersIsTheWholeRowAndClampsTheCursor() {
        let cells = Array(repeating: "x", count: 10)
        let r = accessibilityLineSelection(cells: cells, cursorCol: 99, cols: 10, tmuxOnScreen: true)
        XCTAssertEqual(r.start, 0)
        XCTAssertEqual(r.end, 9)
    }

    func testScreenSelectionCoversTheViewport() {
        let r = accessibilityScreenSelection(topRow: 100, rows: 24, cols: 80)
        XCTAssertEqual(r.start, GestureCell(col: 0, row: 100))
        XCTAssertEqual(r.end, GestureCell(col: 79, row: 123))
    }

    func testScreenSelectionOfATinyGrid() {
        let r = accessibilityScreenSelection(topRow: 0, rows: 1, cols: 1)
        XCTAssertEqual(r.start, GestureCell(col: 0, row: 0))
        XCTAssertEqual(r.end, GestureCell(col: 0, row: 0))
    }
}

final class AccessibilityScrollPlanTests: XCTestCase {
    private func plan(tmux: Bool, mouse: Bool, keys: AltScrollKeys = .wheel, rows: Int,
                      cursor: (Int, Int) = (10, 5), cols: Int = 80) -> AccessibilityScrollPlan {
        accessibilityScrollPlan(tmuxOnScreen: tmux, mouseReporting: mouse, keys: keys, rows: rows,
                                cols: cols, cursorCol: cursor.0, cursorRow: cursor.1)
    }

    func testTmuxMouseOffUsesBindingSequencesCappedAtHalfTheViewportAndTwo() {
        XCTAssertEqual(plan(tmux: true, mouse: false, rows: 40).steps, 2)   // half 20 -> cap 2
        XCTAssertEqual(plan(tmux: true, mouse: false, rows: 24).steps, 2)   // half 12 -> 2 (10 lines)
        XCTAssertEqual(plan(tmux: true, mouse: false, rows: 20).steps, 2)   // half 10 -> 2 (10 lines)
        XCTAssertEqual(plan(tmux: true, mouse: false, rows: 19).steps, 1)   // half 9 -> 1 (5 lines)
        XCTAssertEqual(plan(tmux: true, mouse: false, rows: 10).steps, 1)   // half 5 -> 1
        XCTAssertEqual(plan(tmux: true, mouse: false, rows: 9).steps, 1)    // small: still one
        XCTAssertEqual(plan(tmux: true, mouse: false, rows: 2).steps, 1)
        XCTAssertEqual(plan(tmux: true, mouse: false, rows: 24).route, .tmuxBinding)
    }

    func testTmuxMouseOnUsesCeilHalfRowsOverFiveWheelEvents() {
        XCTAssertEqual(plan(tmux: true, mouse: true, rows: 24).steps, 3)    // half 12 -> ceil(12/5)
        XCTAssertEqual(plan(tmux: true, mouse: true, rows: 20).steps, 2)    // half 10 -> 2
        XCTAssertEqual(plan(tmux: true, mouse: true, rows: 22).steps, 3)    // half 11 -> 3
        XCTAssertEqual(plan(tmux: true, mouse: true, rows: 10).steps, 1)    // half 5 -> 1
        XCTAssertEqual(plan(tmux: true, mouse: true, rows: 2).steps, 1)     // half 1 -> min 1
        XCTAssertEqual(plan(tmux: true, mouse: true, rows: 24).route, .wheel)
    }

    func testAppMouseSendsHalfTheRowsAsWheelEvents() {
        let p = plan(tmux: false, mouse: true, rows: 24)
        XCTAssertEqual(p.route, .wheel)
        XCTAssertEqual(p.steps, 12)
        XCTAssertEqual(plan(tmux: false, mouse: true, rows: 1).steps, 1)
    }

    func testArrowsFallbackSendsHalfTheRowsAsArrows() {
        let p = plan(tmux: false, mouse: false, keys: .arrows, rows: 24)
        XCTAssertEqual(p.route, .arrows)
        XCTAssertEqual(p.steps, 12)
        // tmux with the arrows setting keeps arrows (the binding needs the wheel setting).
        XCTAssertEqual(plan(tmux: true, mouse: false, keys: .arrows, rows: 24).route, .arrows)
    }

    func testAnchorIsTheCursorCellOneBasedAndClamped() {
        let p = plan(tmux: true, mouse: true, rows: 24, cursor: (10, 5))
        XCTAssertEqual(p.col, 11)
        XCTAssertEqual(p.row, 6)
        let low = plan(tmux: true, mouse: true, rows: 24, cursor: (-3, -1))
        XCTAssertEqual(low.col, 1)
        XCTAssertEqual(low.row, 1)
        let high = plan(tmux: true, mouse: true, rows: 24, cursor: (500, 500), cols: 80)
        XCTAssertEqual(high.col, 80)
        XCTAssertEqual(high.row, 24)
    }
}

final class WindowMenuActionTests: XCTestCase {
    func testTitlesAreExact() {
        XCTAssertEqual(WindowMenuAction.allCases.map(\.title),
                       ["Split Right", "Split Down", "Close Pane", "New Window", "Zoom Pane",
                        "Next Window", "Previous Window"])
    }
}
