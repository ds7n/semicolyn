// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import SemicolynKit

/// Terminal usability fixes in the gesture engine: tap suppressions (keyboard restore,
/// multi-tap wait before a pane cycle), stale selection on in-place scroll, window-swipe
/// edge cue, and handle-drag auto-scroll with its context refresh.
/// Fixture grid: 10x20pt cells, 40x30 (600pt tall), top row 100, view 400pt wide.
final class GestureEngineTerminalTests: XCTestCase {
    // MARK: TERM-3 pane cycle suppressions

    private func mouseOffTmux(keyboardHidden: Bool = false) -> GestureContext {
        gestureContext(appMouseOn: false, keyboardHidden: keyboardHidden)
    }

    func testMouseOffTmuxTapWaitsOutTheMultiTapWindowBeforeCycling() {
        var d = GestureDriver(mouseOffTmux())
        d.down(55, 45, at: 1.0)
        XCTAssertEqual(d.up(55, 45, at: 1.1), [.restoreKeyboard])
        XCTAssertEqual(d.engine.nextDeadline, 1.1 + 0.35)
        XCTAssertEqual(d.tick(at: 1.449), [])
        XCTAssertEqual(d.tick(at: 1.1 + 0.35), [.tap(gc(5, 102))])
    }

    func testMouseOffTmuxDoubleTapSelectsWordWithoutEverCycling() {
        var d = GestureDriver(mouseOffTmux())
        d.down(55, 45, at: 1.0); d.up(55, 45, at: 1.1)
        d.down(55, 45, at: 1.2)
        XCTAssertEqual(d.up(55, 45, at: 1.3), [.selectWord(gc(5, 102), at: gp(55, 45))])
        d.drainTicks()
        XCTAssertFalse(d.intents.contains(.tap(gc(5, 102))))
    }

    func testMouseOffTmuxTripleTapNeverCycles() {
        var d = GestureDriver(mouseOffTmux())
        for i in 0..<3 {
            d.down(55, 45, at: 1.0 + Double(i) * 0.2)
            d.up(55, 45, at: 1.1 + Double(i) * 0.2)
        }
        d.drainTicks()
        XCTAssertEqual(d.intents.last, .selectLine(row: 102, at: gp(55, 45)))
        XCTAssertFalse(d.intents.contains { if case .tap = $0 { return true }; return false })
    }

    func testMouseOnTmuxStillClicksImmediately() {
        var d = GestureDriver(gestureContext(appMouseOn: true))
        d.down(55, 45, at: 1.0)
        XCTAssertEqual(d.up(55, 45, at: 1.1), [.restoreKeyboard, .tap(gc(5, 102))])
    }

    func testTapThatOnlyRestoresTheKeyboardNeverCyclesOrClicks() {
        for ctx in [mouseOffTmux(keyboardHidden: true),
                    gestureContext(appMouseOn: true, keyboardHidden: true)] {
            var d = GestureDriver(ctx)
            d.down(55, 45, at: 1.0)
            XCTAssertEqual(d.up(55, 45, at: 1.1), [.restoreKeyboard])
            XCTAssertNil(d.engine.nextDeadline)
            d.drainTicks()
            XCTAssertEqual(d.intents, [.restoreKeyboard])
        }
    }

    // MARK: TERM-2 raw cursor placement

    func testKeyboardRestoringTapNeverPlacesTheCursorInTheRawShell() {
        var d = GestureDriver(gestureContext(screen: .rawShell, mode: .local, keyboardHidden: true))
        d.down(55, 45, at: 1.0)
        XCTAssertEqual(d.up(55, 45, at: 1.1), [.restoreKeyboard])
        XCTAssertNil(d.engine.nextDeadline)
        d.drainTicks()
        XCTAssertEqual(d.intents, [.restoreKeyboard])
    }

    func testRawTapWithKeyboardShowingStillPlacesTheCursor() {
        var d = GestureDriver(gestureContext(screen: .rawShell, mode: .local, keyboardHidden: false))
        d.down(55, 45, at: 1.0); d.up(55, 45, at: 1.1)
        d.drainTicks()
        XCTAssertEqual(d.intents, [.restoreKeyboard, .tap(gc(5, 102))])
    }

    func testKeyboardRestoreDoesNotSuppressSelectionHandling() {
        let sel = GestureSelection(start: gc(2, 102), end: gc(8, 102))
        var d = GestureDriver(gestureContext(selection: sel, keyboardHidden: true))
        d.down(155, 45, at: 1.0)
        XCTAssertEqual(d.up(155, 45, at: 1.1), [.restoreKeyboard, .clearSelection])
    }

    // MARK: TERM-4 stale selection on in-place scroll

    private func scrollDown(_ ctx: GestureContext) -> [GestureIntent] {
        var d = GestureDriver(ctx)
        d.down(100, 200, at: 1.0)
        d.move(100, 260, at: 1.02)
        return d.intents
    }

    func testScrollInTmuxClearsTheSelectionBeforeScrolling() {
        let sel = GestureSelection(start: gc(2, 102), end: gc(8, 102))
        let intents = scrollDown(gestureContext(selection: sel))
        XCTAssertEqual(intents.first, .clearSelection)
        XCTAssertEqual(intents.count, 2)
        guard case .scroll = intents[1] else { return XCTFail("expected a scroll, got \(intents[1])") }
    }

    func testScrollInAFullScreenAppClearsTheSelection() {
        let sel = GestureSelection(start: gc(2, 102), end: gc(8, 102))
        let intents = scrollDown(gestureContext(screen: .rawShell, mode: .app, appMouseOn: false, selection: sel))
        XCTAssertEqual(intents.first, .clearSelection)
    }

    func testScrollInLocalScrollbackKeepsTheSelection() {
        let sel = GestureSelection(start: gc(2, 102), end: gc(8, 102))
        let intents = scrollDown(gestureContext(screen: .rawShell, mode: .local, appMouseOn: false, selection: sel))
        XCTAssertFalse(intents.contains(.clearSelection))
    }

    func testScrollWithNoSelectionEmitsNoClear() {
        XCTAssertFalse(scrollDown(gestureContext()).contains(.clearSelection))
    }

    // MARK: TERM-9 window swipe cue

    /// 400pt wide: the commit distance is 0.4 * 400 = 160pt.
    func testSwipeCueAppearsExactlyAtTheCommitDistance() {
        var d = GestureDriver(gestureContext())
        d.down(300, 100, at: 1.0)
        XCTAssertEqual(d.move(141, 100, at: 1.5), [])             // 159pt: not yet
        XCTAssertEqual(d.move(140, 100, at: 1.52), [.swipeCue(delta: 1)])   // 160pt: next window
        XCTAssertEqual(d.move(130, 100, at: 1.54), [])            // already cued: once only
    }

    func testRightwardSwipeCuesThePreviousWindow() {
        var d = GestureDriver(gestureContext())
        d.down(100, 100, at: 1.0)
        XCTAssertEqual(d.move(260, 100, at: 1.5), [.swipeCue(delta: -1)])
    }

    func testBackingOffClearsTheCue() {
        var d = GestureDriver(gestureContext())
        d.down(300, 100, at: 1.0)
        d.move(100, 100, at: 1.5)
        XCTAssertEqual(d.move(200, 100, at: 1.6), [.swipeCue(delta: 0)])
    }

    func testCommitClearsTheCueThenSwitches() {
        var d = GestureDriver(gestureContext())
        d.down(300, 100, at: 1.0)
        d.move(100, 100, at: 1.5)
        XCTAssertEqual(d.up(100, 100, at: 1.6), [.swipeCue(delta: 0), .switchWindow(delta: 1)])
    }

    func testFlickCommitWithoutACueEmitsOnlyTheSwitch() {
        var d = GestureDriver(gestureContext())
        d.down(300, 100, at: 1.0)
        d.move(250, 100, at: 1.03)    // 50pt in 30ms: fast, but short
        XCTAssertEqual(d.up(240, 100, at: 1.05), [.switchWindow(delta: 1)])
    }

    func testShortSlowSwipeSpringsBackWithoutACue() {
        var d = GestureDriver(gestureContext())
        d.down(300, 100, at: 1.0)
        d.move(250, 100, at: 1.5)
        XCTAssertEqual(d.up(250, 100, at: 2.0), [])
    }

    func testReleaseAfterBackingOffBeyondCueStillSpringsBackClean() {
        var d = GestureDriver(gestureContext())
        d.down(300, 100, at: 1.0)
        d.move(100, 100, at: 1.5)                 // cued
        d.move(260, 100, at: 1.6)                 // backed off: cue cleared
        XCTAssertEqual(d.up(260, 100, at: 2.0), [])
    }

    func testCancelClearsAnActiveCue() {
        var d = GestureDriver(gestureContext())
        d.down(300, 100, at: 1.0)
        d.move(100, 100, at: 1.5)
        XCTAssertEqual(d.send(.cancel, 100, 100, at: 1.6, touches: 0), [.swipeCue(delta: 0)])
    }

    // MARK: TERM-5 handle auto-scroll

    /// Raw shell, local scrollback, selection on row 110 with the end handle on screen.
    private func rawWithSelection() -> GestureDriver {
        let sel = GestureSelection(start: gc(2, 110), end: gc(8, 110))
        return GestureDriver(gestureContext(screen: .rawShell, mode: .local, appMouseOn: false,
                                            multiWindow: false, selection: sel))
    }

    /// Grab the END handle (cell 8,110 -> viewport x 85, y 210 + 10) and drag it to `y`.
    private func dragEndHandle(_ d: inout GestureDriver, toY y: Double, at t: Double) {
        d.down(85, 210, at: 1.0)
        d.move(85, y, at: t)
    }

    func testHandleHeldInTheTopEdgeAutoScrollsOlderAtTheInterval() {
        var d = rawWithSelection()
        dragEndHandle(&d, toY: 10, at: 1.1)
        XCTAssertEqual(d.engine.stateName, "draggingHandle")
        XCTAssertEqual(d.engine.nextDeadline, 1.1 + 0.06)
        let out = d.tick(at: 1.1 + 0.06)
        guard case let .scroll(lines, _)? = out.first else { return XCTFail("expected scroll, got \(out)") }
        XCTAssertGreaterThan(lines, 0)       // positive = older content
        XCTAssertEqual(d.engine.nextDeadline, 1.1 + 0.06 + 0.06)
    }

    func testHandleHeldInTheBottomEdgeAutoScrollsNewer() {
        var d = rawWithSelection()
        dragEndHandle(&d, toY: 590, at: 1.1)     // view is 600pt tall
        let out = d.tick(at: 1.1 + 0.06)
        guard case let .scroll(lines, _)? = out.first else { return XCTFail("expected scroll, got \(out)") }
        XCTAssertLessThan(lines, 0)
    }

    func testStepSizeGrowsTowardTheEdgeAndIsBounded() {
        func firstStep(y: Double) -> Int {
            var d = rawWithSelection()
            dragEndHandle(&d, toY: y, at: 1.1)
            guard case let .scroll(lines, _)? = d.tick(at: 1.2).first else { return 0 }
            return lines
        }
        XCTAssertEqual(firstStep(y: 35), 1)      // 1pt into the 36pt zone
        XCTAssertEqual(firstStep(y: 0), 3)       // at the edge
        XCTAssertEqual(firstStep(y: -50), 3)     // past the edge: capped
    }

    func testNoAutoScrollJustOutsideTheEdgeZone() {
        var d = rawWithSelection()
        dragEndHandle(&d, toY: 36, at: 1.1)      // exactly the zone boundary: outside
        XCTAssertNil(d.engine.nextDeadline)
    }

    func testMovingOutOfTheEdgeZoneStopsAutoScroll() {
        var d = rawWithSelection()
        dragEndHandle(&d, toY: 10, at: 1.1)
        d.move(85, 300, at: 1.15)
        XCTAssertNil(d.engine.nextDeadline)
    }

    func testNoAutoScrollInTmuxOrAppScreens() {
        let sel = GestureSelection(start: gc(2, 110), end: gc(8, 110))
        var d = GestureDriver(gestureContext(selection: sel))     // plain tmux
        d.down(85, 210, at: 1.0)
        d.move(85, 10, at: 1.1)
        XCTAssertEqual(d.engine.stateName, "draggingHandle")
        XCTAssertNil(d.engine.nextDeadline)
    }

    func testReleaseEndsAutoScroll() {
        var d = rawWithSelection()
        dragEndHandle(&d, toY: 10, at: 1.1)
        XCTAssertEqual(d.up(85, 10, at: 1.2), [.endSelectionDrag(gp(85, 10), showMenu: true)])
        XCTAssertNil(d.engine.nextDeadline)
    }

    /// The context-refresh rule: after the view scrolled 3 lines older (topRow 100 -> 97),
    /// the held finger maps to the NEW row. Without the refresh the touch-down snapshot
    /// would still say row 100. The anchor stays the other end (2,110); the held end tracks
    /// the finger at column 8 (grab offset is zero here).
    func testRefreshContextRemapsTheHeldFingerToTheScrolledRows() {
        var d = rawWithSelection()
        dragEndHandle(&d, toY: 10, at: 1.1)
        var fresh = d.context
        fresh.topRow = 97
        fresh.contentOffsetY = 97 * 20
        XCTAssertEqual(d.engine.refreshContext(fresh),
                       [.setSelection(start: gc(8, 97), end: gc(2, 110), loupe: gp(85, 10))])
        // A later move keeps using the refreshed geometry.
        XCTAssertEqual(d.move(85, 10, at: 1.2),
                       [.setSelection(start: gc(8, 97), end: gc(2, 110), loupe: gp(85, 10))])
    }

    func testRefreshContextOutsideAHandleDragDoesNothing() {
        var d = rawWithSelection()
        XCTAssertEqual(d.engine.refreshContext(d.context), [])
    }
}
