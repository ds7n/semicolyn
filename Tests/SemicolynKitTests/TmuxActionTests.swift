// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import SemicolynKit

/// Each action's control command, aimed at the session the app attaches to (never
/// bare, which would act on whatever session tmux picks for the control client).
final class TmuxActionTests: XCTestCase {
    func testEachActionsControlCommandIsExact() {
        let s = "work"
        XCTAssertEqual(TmuxAction.splitHorizontal.controlCommand(session: s), "split-window -h -t =work:")
        XCTAssertEqual(TmuxAction.splitVertical.controlCommand(session: s), "split-window -v -t =work:")
        XCTAssertEqual(TmuxAction.closePane.controlCommand(session: s), "kill-pane -t =work:")
        XCTAssertEqual(TmuxAction.newWindow.controlCommand(session: s), "new-window -t =work:")
        XCTAssertEqual(TmuxAction.zoom.controlCommand(session: s), "resize-pane -Z -t =work:")
        XCTAssertEqual(TmuxAction.nextWindow.controlCommand(session: s), "next-window -t =work")
        XCTAssertEqual(TmuxAction.previousWindow.controlCommand(session: s), "previous-window -t =work")
        XCTAssertEqual(TmuxAction.cyclePane.controlCommand(session: s), "select-pane -t =work:.+")
        XCTAssertEqual(TmuxAction.scrollUp.controlCommand(session: s),
                       ##"if-shell -F -t =work: "#{?alternate_on,#{pane_in_mode},1}" "copy-mode -e -t =work: ; send-keys -X -N 5 -t =work: scroll-up""##)
        XCTAssertEqual(TmuxAction.scrollDown.controlCommand(session: s),
                       ##"if-shell -F -t =work: "#{pane_in_mode}" "send-keys -X -N 5 -t =work: scroll-down""##)
    }

    func testEveryCommandNamesTheSessionExactly() throws {
        for action in TmuxAction.allCases {
            XCTAssertTrue(try XCTUnwrap(action.controlCommand(session: "s")).contains("-t =s"), "\(action)")
        }
    }

    /// Valid names at both length bounds build (1 and 29 characters), with the default
    /// session name and the name characters `-` and `_`.
    func testValidNamesAtTheBoundsBuild() {
        XCTAssertEqual(TmuxAction.zoom.controlCommand(session: "w"), "resize-pane -Z -t =w:")              // min
        let longest = String(repeating: "w", count: maxTmuxSessionNameLength)
        XCTAssertEqual(longest.count, 29)
        XCTAssertEqual(TmuxAction.nextWindow.controlCommand(session: longest), "next-window -t =\(longest)") // max
        XCTAssertEqual(TmuxAction.closePane.controlCommand(session: builtInTmuxSessionName), "kill-pane -t =semicolyn:")
        XCTAssertEqual(TmuxAction.newWindow.controlCommand(session: "my_proj-2"), "new-window -t =my_proj-2:")
    }

    /// Anything that is not a valid session name is refused (nil) by every action, never
    /// trapped on and never interpolated: injection, spaces (also surrounding ones),
    /// tmux's forbidden `.`/`:`, a newline, empty (min - 1) and 30 characters (max + 1).
    func testUnsafeSessionIsRefusedByEveryAction() {
        let bad = ["", "w;kill-server", "work-mobile-1;kill-server", "w mobile", " w", "w ",
                   "w.1", "w:1", "w\n", "=w", "w'", "$(id)", String(repeating: "w", count: 30)]
        for session in bad {
            XCTAssertFalse(isValidTmuxSessionName(session), session)
            for action in TmuxAction.allCases {
                XCTAssertNil(action.controlCommand(session: session), "\(action) \(session)")
            }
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
        XCTAssertNil(tmuxResendPicturesCommand(paneID: "%7' ; kill-server"))
    }

    func testQueryIsExact() {
        XCTAssertEqual(tmuxPaneLayoutQuery(session: "work"),
                       ##"list-panes -t =work: -F "#{pane_id} #{pane_left} #{pane_top} #{pane_width} #{pane_height} #{pane_active} #{window_zoomed_flag} #{status} #{status-position}""##)
    }

    /// The query builds for the longest valid name (29 characters) and refuses an unsafe
    /// one with nil (never traps): one past the cap, injection, surrounding space, empty.
    func testQueryForLongestNameBuildsAndUnsafeNameIsRefused() {
        let longest = String(repeating: "w", count: maxTmuxSessionNameLength)
        XCTAssertEqual(tmuxPaneLayoutQuery(session: longest),
                       ##"list-panes -t =\##(longest): -F "#{pane_id} #{pane_left} #{pane_top} #{pane_width} #{pane_height} #{pane_active} #{window_zoomed_flag} #{status} #{status-position}""##)
        XCTAssertNil(tmuxPaneLayoutQuery(session: longest + "w"))
        XCTAssertNil(tmuxPaneLayoutQuery(session: "work;kill-server"))
        XCTAssertNil(tmuxPaneLayoutQuery(session: ""))
        XCTAssertNil(tmuxPaneLayoutQuery(session: " work"))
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

final class TmuxPanesShowingPicturesTests: XCTestCase {
    private func pane(_ id: String, left: Int, active: Bool = false) -> TmuxPaneGeometry {
        TmuxPaneGeometry(id: id, left: left, top: 0, width: 4, height: 2, active: active)
    }
    private let pic = "\u{10EEEE}\u{0305}"

    /// Status line on top, panes %1 (columns 0-3) and %2 (columns 5-8).
    private func layout(zoomed: Bool = false) -> TmuxPaneLayout {
        TmuxPaneLayout(panes: [pane("%1", left: 0), pane("%2", left: 5, active: true)], zoomed: zoomed, rowsAbove: 1)
    }
    private func screen(_ pictures: [(row: Int, col: Int)]) -> [[String]] {
        var rows = Array(repeating: Array(repeating: "x", count: 9), count: 3)
        for p in pictures { rows[p.row][p.col] = pic }
        return rows
    }

    func testOnlyPanesWithPicturesAreNamedOnceEach() {
        XCTAssertEqual(tmuxPanesShowingPictures(screen([]), layout: layout()), [])
        XCTAssertEqual(tmuxPanesShowingPictures(screen([(1, 5), (1, 6), (2, 8)]), layout: layout()), ["%2"])
        XCTAssertEqual(tmuxPanesShowingPictures(screen([(1, 0), (2, 5)]), layout: layout()), ["%1", "%2"])
    }

    func testStatusLineAndBorderBelongToNoPane() {
        XCTAssertEqual(tmuxPanesShowingPictures(screen([(0, 0), (1, 4)]), layout: layout()), [])
    }

    func testZoomedWindowMeansTheActivePane() {
        XCTAssertEqual(tmuxPanesShowingPictures(screen([(1, 0)]), layout: layout(zoomed: true)), ["%2"])
    }
}
