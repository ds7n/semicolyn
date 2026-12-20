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

    func testEveryCommandNamesTheSessionExactly() throws {
        for action in TmuxAction.allCases {
            XCTAssertTrue(try XCTUnwrap(action.controlCommand(session: "s")).contains("-t =s"), "\(action)")
        }
    }

    /// A valid 14-character base gives a 30-character app session name, past the base
    /// rule's 29: it must still build (it used to trap on the base rule's precondition).
    func testAppSessionLongerThanTheBaseCapBuilds() {
        let m = "my-project-dev-mobile-abcd1234"
        XCTAssertEqual(m.count, 30)
        XCTAssertFalse(isValidTmuxSessionName(m))
        XCTAssertEqual(TmuxAction.nextWindow.controlCommand(session: m), "next-window -t =my-project-dev-mobile-abcd1234")
        XCTAssertEqual(TmuxAction.closePane.controlCommand(session: m), "kill-pane -t =my-project-dev-mobile-abcd1234:")
        // The longest: a 29-character base and a 16-character id (53 characters).
        let longest = String(repeating: "w", count: 29) + "-mobile-" + String(repeating: "Z", count: 16)
        XCTAssertEqual(TmuxAction.zoom.controlCommand(session: longest), "resize-pane -Z -t =\(longest):")
    }

    /// Anything that is neither an app session name nor a plain valid name is refused
    /// (nil) by every action, never trapped on and never interpolated: injection, spaces
    /// (also surrounding ones), tmux's forbidden `.`/`:`, empty, and one past each length
    /// cap (a 17-character id; a 30-character name with no id).
    func testUnsafeSessionIsRefusedByEveryAction() {
        let idTooLong = String(repeating: "w", count: 29) + "-mobile-" + String(repeating: "Z", count: 17)
        let bad = ["", "w;kill-server", "w-mobile-1;kill-server", "w mobile", " w-mobile-1", "w-mobile-1 ",
                   "w.1", "w:1", "w-mobile-1\n", idTooLong, String(repeating: "w", count: 30)]
        for session in bad {
            XCTAssertFalse(isValidTmuxControlTarget(session), session)
            for action in TmuxAction.allCases {
                XCTAssertNil(action.controlCommand(session: session), "\(action) \(session)")
            }
        }
    }

    /// The control-target rule accepts both kinds of valid name and nothing else.
    func testControlTargetAcceptsAppSessionsAndPlainNames() {
        XCTAssertTrue(isValidTmuxControlTarget("w"))                                       // plain, min
        XCTAssertTrue(isValidTmuxControlTarget(String(repeating: "w", count: 29)))         // plain, max
        XCTAssertTrue(isValidTmuxControlTarget("w-mobile-1"))                              // app, shortest
        XCTAssertTrue(isValidTmuxControlTarget(String(repeating: "w", count: 29) + "-mobile-" + String(repeating: "Z", count: 16)))
        XCTAssertFalse(isValidTmuxControlTarget(String(repeating: "w", count: 30)))        // plain, max + 1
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

    /// The query builds for an app session past the base cap (30 characters) and
    /// refuses an unsafe name with nil (it used to trap).
    func testQueryForLongAppSessionBuildsAndUnsafeNameIsRefused() {
        XCTAssertEqual(tmuxPaneLayoutQuery(session: "my-project-dev-mobile-abcd1234"),
                       ##"list-panes -t =my-project-dev-mobile-abcd1234: -F "#{pane_id} #{pane_left} #{pane_top} #{pane_width} #{pane_height} #{pane_active} #{window_zoomed_flag} #{status} #{status-position}""##)
        XCTAssertNil(tmuxPaneLayoutQuery(session: "w-mobile-1;kill-server"))
        XCTAssertNil(tmuxPaneLayoutQuery(session: ""))
        XCTAssertNil(tmuxPaneLayoutQuery(session: " w-mobile-1"))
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

    /// A reply with geometry past tmux's own window limit is malformed: nil, so the hit
    /// test never sees it (`1 + Int.max` used to trap on a tap).
    func testHugeGeometryIsRejected() {
        XCTAssertEqual(maxTmuxWindowCells, 10_000)
        XCTAssertNil(parseTmuxPaneLayout(["%1 1 0 9223372036854775807 5 0 0 on bottom"]))  // width Int.max
        XCTAssertNil(parseTmuxPaneLayout(["%1 9223372036854775807 0 5 5 0 0 on bottom"]))  // left Int.max
        XCTAssertNil(parseTmuxPaneLayout(["%1 0 0 5 9223372036854775807 0 0 on bottom"]))  // height Int.max
        XCTAssertNil(parseTmuxPaneLayout(["%1 0 9223372036854775808 5 5 0 0 on bottom"]))  // not an Int
    }

    /// Bounds (BVA): offsets 0...10_000, sizes 1...10_000.
    func testGeometryBoundsAtTmuxWindowLimit() throws {
        let atMax = try XCTUnwrap(parseTmuxPaneLayout(["%1 10000 10000 10000 10000 1 0 off bottom"]))
        XCTAssertEqual(atMax.panes, [TmuxPaneGeometry(id: "%1", left: 10_000, top: 10_000,
                                                      width: 10_000, height: 10_000, active: true)])
        XCTAssertNil(parseTmuxPaneLayout(["%1 10001 0 80 24 1 0 off bottom"]))    // left max + 1
        XCTAssertNil(parseTmuxPaneLayout(["%1 0 10001 80 24 1 0 off bottom"]))    // top max + 1
        XCTAssertNil(parseTmuxPaneLayout(["%1 0 0 10001 24 1 0 off bottom"]))     // width max + 1
        XCTAssertNil(parseTmuxPaneLayout(["%1 0 0 80 10001 1 0 off bottom"]))     // height max + 1
        XCTAssertNotNil(parseTmuxPaneLayout(["%1 0 0 1 1 1 0 off bottom"]))       // sizes at min
    }

    /// The hit test never traps, whatever the tapped cell, and is exact at the far
    /// corner of the largest window.
    func testHitTestAtExtremeCellsNeverTraps() throws {
        let layout = try XCTUnwrap(parseTmuxPaneLayout(["%0 0 0 10000 10000 1 0 on top"]))
        XCTAssertEqual(layout.pane(atCol: 10_000, row: 10_001)?.id, "%0")   // last cell (status row above)
        XCTAssertNil(layout.pane(atCol: 10_001, row: 2))                     // one past the right edge
        XCTAssertNil(layout.pane(atCol: Int.max, row: Int.max))
        XCTAssertNil(layout.pane(atCol: Int.min, row: 2))
        XCTAssertNil(layout.pane(atCol: 1, row: Int.min))
    }

    /// Geometry built directly (not parsed) at `Int` extremes: the hit test compares
    /// offsets instead of forming `left + width`, so it answers instead of trapping.
    func testHitTestWithExtremeGeometryNeverTraps() {
        let wide = TmuxPaneGeometry(id: "%1", left: 1, top: 0, width: Int.max, height: 5, active: false)
        let layout = TmuxPaneLayout(panes: [wide], zoomed: false, rowsAbove: 0)
        XCTAssertEqual(layout.pane(atCol: 2, row: 1)?.id, "%1")              // x = 1: the pane's first cell
        XCTAssertEqual(layout.pane(atCol: Int.max, row: 5)?.id, "%1")        // far right, last row
        XCTAssertNil(layout.pane(atCol: 1, row: 1))                          // x = 0: left of the pane
        XCTAssertNil(layout.pane(atCol: 2, row: 6))                          // below the pane
        let farLeft = TmuxPaneGeometry(id: "%2", left: Int.min, top: 0, width: 1, height: 1, active: false)
        XCTAssertNil(TmuxPaneLayout(panes: [farLeft], zoomed: false, rowsAbove: 0).pane(atCol: Int.max, row: 1))
        XCTAssertNil(TmuxPaneLayout(panes: [wide], zoomed: false, rowsAbove: Int.min).pane(atCol: 2, row: 1))
        XCTAssertNil(TmuxPaneLayout(panes: [wide], zoomed: false, rowsAbove: Int.max).pane(atCol: 2, row: 1))
    }
}
