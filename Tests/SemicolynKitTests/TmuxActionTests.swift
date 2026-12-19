// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import SemicolynKit

/// Each action's control command, aimed at the app's own session (never bare, which
/// would act on the control client's session: the desktop's).
final class TmuxActionTests: XCTestCase {
    func testEachActionsControlCommandIsExact() {
        let m = "work-mobile-Xy7"
        XCTAssertEqual(TmuxAction.splitHorizontal.controlCommand(session: m), "split-window -h -t =work-mobile-Xy7:")
        XCTAssertEqual(TmuxAction.splitVertical.controlCommand(session: m), "split-window -v -t =work-mobile-Xy7:")
        XCTAssertEqual(TmuxAction.closePane.controlCommand(session: m), "kill-pane -t =work-mobile-Xy7:")
        XCTAssertEqual(TmuxAction.newWindow.controlCommand(session: m), "new-window -t =work-mobile-Xy7:")
        XCTAssertEqual(TmuxAction.zoom.controlCommand(session: m), "resize-pane -Z -t =work-mobile-Xy7:")
        XCTAssertEqual(TmuxAction.nextWindow.controlCommand(session: m), "next-window -t =work-mobile-Xy7")
        XCTAssertEqual(TmuxAction.previousWindow.controlCommand(session: m), "previous-window -t =work-mobile-Xy7")
        XCTAssertEqual(TmuxAction.cyclePane.controlCommand(session: m), "select-pane -t =work-mobile-Xy7:.+")
        XCTAssertEqual(TmuxAction.scrollUp.controlCommand(session: m),
                       ##"if-shell -F -t =work-mobile-Xy7: "#{?alternate_on,#{pane_in_mode},1}" "copy-mode -e -t =work-mobile-Xy7: ; send-keys -X -N 5 -t =work-mobile-Xy7: scroll-up""##)
        XCTAssertEqual(TmuxAction.scrollDown.controlCommand(session: m),
                       ##"if-shell -F -t =work-mobile-Xy7: "#{pane_in_mode}" "send-keys -X -N 5 -t =work-mobile-Xy7: scroll-down""##)
    }

    func testEveryCommandNamesTheSessionExactly() {
        for action in TmuxAction.allCases {
            XCTAssertTrue(action.controlCommand(session: "s").contains("-t =s"), "\(action)")
        }
    }

    func testTenActions() {
        XCTAssertEqual(TmuxAction.allCases.count, 10)
    }
}

/// Tap-to-pane: the pane id check, the layout query, and the hit test.
final class TmuxPaneLayoutTests: XCTestCase {
    func testPaneIDBounds() {
        XCTAssertTrue(isValidTmuxPaneID("%0"))
        XCTAssertTrue(isValidTmuxPaneID("%123456789"))     // 9 digits: max
        XCTAssertFalse(isValidTmuxPaneID("%1234567890"))   // 10: max + 1
        XCTAssertFalse(isValidTmuxPaneID("%"))             // no digits
        XCTAssertFalse(isValidTmuxPaneID("@1"))            // a window id
        XCTAssertFalse(isValidTmuxPaneID("%1;kill"))
        XCTAssertEqual(tmuxSelectPaneCommand(paneID: "%7"), "select-pane -t %7")
        XCTAssertNil(tmuxSelectPaneCommand(paneID: "%7 ; kill-server"))
    }

    func testQueryIsExact() {
        XCTAssertEqual(tmuxPaneLayoutQuery(session: "w-mobile-1"),
                       ##"list-panes -t =w-mobile-1: -F "#{pane_id} #{pane_left} #{pane_top} #{pane_width} #{pane_height} #{pane_active} #{window_zoomed_flag} #{status} #{status-position}""##)
    }

    /// Two panes side by side (40 | border | 39) on an 80x24 window, status at the bottom.
    private let sideBySide = ["%0 0 0 40 24 0 0 on bottom", "%7 41 0 39 24 1 0 on bottom"]

    func testHitTestPicksThePaneUnderTheCell() throws {
        let layout = try XCTUnwrap(parseTmuxPaneLayout(sideBySide))
        XCTAssertEqual(layout.pane(atCol: 1, row: 1)?.id, "%0")     // top-left corner
        XCTAssertEqual(layout.pane(atCol: 40, row: 24)?.id, "%0")   // last cell of %0
        XCTAssertNil(layout.pane(atCol: 41, row: 5))                 // the border column
        XCTAssertEqual(layout.pane(atCol: 42, row: 5)?.id, "%7")    // first cell of %7
        XCTAssertEqual(layout.pane(atCol: 80, row: 24)?.id, "%7")   // last cell
        XCTAssertNil(layout.pane(atCol: 81, row: 1))                 // past the right edge
        XCTAssertNil(layout.pane(atCol: 1, row: 25))                 // the status line below
        XCTAssertNil(layout.pane(atCol: 0, row: 1))
    }

    func testStatusLineOnTopShiftsRows() throws {
        let layout = try XCTUnwrap(parseTmuxPaneLayout(["%0 0 0 80 11 1 0 2 top", "%1 0 12 80 11 0 0 2 top"]))
        XCTAssertEqual(layout.rowsAbove, 2)
        XCTAssertNil(layout.pane(atCol: 5, row: 2))                  // status row
        XCTAssertEqual(layout.pane(atCol: 5, row: 3)?.id, "%0")     // window row 0
        XCTAssertNil(layout.pane(atCol: 5, row: 14))                 // border (window row 11)
        XCTAssertEqual(layout.pane(atCol: 5, row: 15)?.id, "%1")
    }

    /// Zoomed: the hidden panes still report their unzoomed places (tmux 3.4); any tap
    /// is on the active pane.
    func testZoomedWindowAlwaysHitsTheActivePane() throws {
        let layout = try XCTUnwrap(parseTmuxPaneLayout(["%0 0 0 80 24 1 1 on bottom", "%7 41 0 39 24 0 1 on bottom"]))
        XCTAssertEqual(layout.pane(atCol: 60, row: 5)?.id, "%0")
    }

    func testStatusValues() throws {
        XCTAssertEqual(parseTmuxPaneLayout(["%0 0 0 80 24 1 0 off top"])?.rowsAbove, 0)
        XCTAssertEqual(parseTmuxPaneLayout(["%0 0 0 80 24 1 0 on top"])?.rowsAbove, 1)
        XCTAssertEqual(parseTmuxPaneLayout(["%0 0 0 80 24 1 0 5 top"])?.rowsAbove, 5)    // max
        XCTAssertNil(parseTmuxPaneLayout(["%0 0 0 80 24 1 0 6 top"]))                    // max + 1
        XCTAssertNil(parseTmuxPaneLayout(["%0 0 0 80 24 1 0 1 top"]))                    // 1 is spelled "on"
    }

    func testMalformedRepliesSelectNothing() {
        XCTAssertNil(parseTmuxPaneLayout([]))
        XCTAssertNil(parseTmuxPaneLayout(["%0 0 0 80 24 1 0 on"]))                // missing field
        XCTAssertNil(parseTmuxPaneLayout(["%0 0 0 80 24 1 0 on bottom extra"]))   // extra field
        XCTAssertNil(parseTmuxPaneLayout(["0 0 0 80 24 1 0 on bottom"]))          // not a pane id
        XCTAssertNil(parseTmuxPaneLayout(["%0 -1 0 80 24 1 0 on bottom"]))        // negative
        XCTAssertNil(parseTmuxPaneLayout(["%0 0 0 0 24 1 0 on bottom"]))          // zero width
        XCTAssertNil(parseTmuxPaneLayout(["%0 0 0 80 24 2 0 on bottom"]))         // bad flag
        XCTAssertNil(parseTmuxPaneLayout(["%0 0 0 80 24 1 0 on middle"]))
        XCTAssertNil(parseTmuxPaneLayout(sideBySide + ["garbage"]))               // one bad line
    }
}
