// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import SemicolynKit

final class ResizeDebounceTests: XCTestCase {
    private let t0 = Date(timeIntervalSinceReferenceDate: 0)   // 0 so offsets compare exactly

    func testHoldsBeforeQuietWindow() {
        var d = ResizeDebounce()
        d.note(cols: 80, rows: 24, at: t0)
        XCTAssertNil(d.tick(at: t0.addingTimeInterval(0.05)))   // < 100ms
    }
    func testEmitsAfterQuietWindow() {
        var d = ResizeDebounce()
        d.note(cols: 80, rows: 24, at: t0)
        let out = d.tick(at: t0.addingTimeInterval(0.1))
        XCTAssertEqual(out?.cols, 80); XCTAssertEqual(out?.rows, 24)
    }
    func testCoalescesBurstToLatest() {
        var d = ResizeDebounce()
        d.note(cols: 80, rows: 24, at: t0)
        d.note(cols: 100, rows: 30, at: t0.addingTimeInterval(0.03))   // resets the quiet timer
        XCTAssertNil(d.tick(at: t0.addingTimeInterval(0.1)))           // only 70ms since last note
        let out = d.tick(at: t0.addingTimeInterval(0.14))
        XCTAssertEqual(out?.cols, 100); XCTAssertEqual(out?.rows, 30)  // latest wins
    }
    func testEmitsOnceThenClears() {
        var d = ResizeDebounce()
        d.note(cols: 80, rows: 24, at: t0)
        _ = d.tick(at: t0.addingTimeInterval(0.1))
        XCTAssertNil(d.tick(at: t0.addingTimeInterval(0.2)))           // nothing pending
    }

    // Suppress a no-change resize: after 80x24 is emitted, noting the SAME size again must
    // NOT re-emit (device 2026-07-20: a spring-back's layout churn re-noted the unchanged
    // grid, which sent tmux a `refresh-client` and forced a full-screen repaint = flicker).
    func testDoesNotReEmitUnchangedSize() {
        var d = ResizeDebounce()
        d.note(cols: 80, rows: 24, at: t0)
        XCTAssertEqual(d.tick(at: t0.addingTimeInterval(0.1))?.cols, 80)        // first emit: 80x24
        d.note(cols: 80, rows: 24, at: t0.addingTimeInterval(0.2))    // same size re-noted
        XCTAssertNil(d.tick(at: t0.addingTimeInterval(0.31)))          // suppressed: no change
    }

    // A real change after an emit still emits (the suppression is only for the UNCHANGED size).
    func testEmitsChangedSizeAfterPriorEmit() {
        var d = ResizeDebounce()
        d.note(cols: 80, rows: 24, at: t0)
        _ = d.tick(at: t0.addingTimeInterval(0.1))                     // emit 80x24
        d.note(cols: 80, rows: 40, at: t0.addingTimeInterval(0.2))    // rows changed
        let out = d.tick(at: t0.addingTimeInterval(0.31))
        XCTAssertEqual(out?.cols, 80); XCTAssertEqual(out?.rows, 40)   // still emits the change
    }

    // A custom (longer) quiet window holds until THAT window elapses (device #2 Build 2: the
    // switch-settle uses a longer quiet so the keyboard grow animation's intermediate sizes
    // coalesce to one final emit instead of resizing tmux mid-animation).
    func testCustomQuietHoldsUntilLongerWindowElapses() {
        var d = ResizeDebounce()
        d.note(cols: 80, rows: 44, at: t0)                              // transient mid-animation
        XCTAssertNil(d.tick(at: t0.addingTimeInterval(0.1), quiet: 0.45))   // 0.1s < 0.45s -> hold
        d.note(cols: 80, rows: 33, at: t0.addingTimeInterval(0.2))     // final settled size
        XCTAssertNil(d.tick(at: t0.addingTimeInterval(0.3), quiet: 0.45))   // 0.1s since note -> still hold
        let out = d.tick(at: t0.addingTimeInterval(0.66), quiet: 0.45)      // 0.46s since note -> emit
        XCTAssertEqual(out?.cols, 80); XCTAssertEqual(out?.rows, 33)    // only the FINAL size, not 44
    }

    // The default quiet is unchanged (0.1s) when no override is passed - existing callers/behavior.
    func testDefaultQuietStillPointOne() {
        var d = ResizeDebounce()
        d.note(cols: 80, rows: 24, at: t0)
        XCTAssertNil(d.tick(at: t0.addingTimeInterval(0.09)))          // < 0.1 -> hold
        XCTAssertEqual(d.tick(at: t0.addingTimeInterval(0.1))?.cols, 80)        // >= 0.1 -> emit
    }

    // MARK: live window resize (iPad Split View / Stage Manager)

    func testLiveResizeHoldsPastDefaultQuiet() {
        var d = ResizeDebounce()
        d.note(cols: 60, rows: 24, at: t0, windowResizing: true)
        XCTAssertNil(d.tick(at: t0.addingTimeInterval(0.1)))      // default window passed, still held
        XCTAssertNil(d.tick(at: t0.addingTimeInterval(0.39)))     // max - 0.01: held
        let out = d.tick(at: t0.addingTimeInterval(0.4))          // exactly liveResizeQuiet: emit
        XCTAssertEqual(out?.cols, 60); XCTAssertEqual(out?.rows, 24)
    }

    func testLiveResizeDragCoalescesToSingleFinalEmit() {
        var d = ResizeDebounce()
        var emitted: [(Int, Int)] = []
        // A slow drag: a new grid every 0.25s (> 0.1s default, < 0.4s live window).
        for (i, cols) in [90, 80, 70, 60, 50].enumerated() {
            let t = t0.addingTimeInterval(0.25 * Double(i))
            d.note(cols: cols, rows: 24, at: t, windowResizing: true)
            if let o = d.tick(at: t.addingTimeInterval(0.25)) { emitted.append(o) }
        }
        XCTAssertTrue(emitted.isEmpty)                            // nothing mid-drag
        let end = t0.addingTimeInterval(1.5)                      // 0.5s after the last note at 1.0
        let out = d.tick(at: end)
        XCTAssertEqual(out?.cols, 50); XCTAssertEqual(out?.rows, 24)   // one resize, final size
        XCTAssertNil(d.tick(at: end.addingTimeInterval(1)))
    }

    func testPendingQuietWindowValues() {
        var d = ResizeDebounce()
        XCTAssertEqual(d.pendingQuietWindow, 0.1)
        d.note(cols: 80, rows: 24, at: t0)
        XCTAssertEqual(d.pendingQuietWindow, 0.1)
        d.note(cols: 70, rows: 24, at: t0.addingTimeInterval(0.01), windowResizing: true)
        XCTAssertEqual(d.pendingQuietWindow, 0.4)
    }

    // A plain note followed by a window note: the window is measured from the LAST note and
    // is the long one, so it still holds 0.11s after that note.
    func testPlainThenWindowNoteHoldsAtPointOneOne() {
        var d = ResizeDebounce()
        d.note(cols: 80, rows: 24, at: t0)
        d.note(cols: 70, rows: 24, at: t0.addingTimeInterval(0.0625), windowResizing: true)
        XCTAssertNil(d.tick(at: t0.addingTimeInterval(0.0625 + 0.11)))
        let out = d.tick(at: t0.addingTimeInterval(0.0625 + 0.5))
        XCTAssertEqual(out?.cols, 70); XCTAssertEqual(out?.rows, 24)
    }

    func testLiveWindowStaysStickyForBurst() {
        var d = ResizeDebounce()
        d.note(cols: 70, rows: 24, at: t0, windowResizing: true)
        d.note(cols: 72, rows: 24, at: t0.addingTimeInterval(0.25))   // keyboard-style change, same burst
        XCTAssertEqual(d.pendingQuietWindow, 0.4)
        XCTAssertNil(d.tick(at: t0.addingTimeInterval(0.5)))          // only 0.25s since the last note
        XCTAssertNil(d.tick(at: t0.addingTimeInterval(0.6)))          // 0.35s: still held (0.4 from LAST note)
        let out = d.tick(at: t0.addingTimeInterval(0.7))              // 0.45s since the last note
        XCTAssertEqual(out?.cols, 72); XCTAssertEqual(out?.rows, 24)
    }

    func testQuietWindowResetsAfterEmit() {
        var d = ResizeDebounce()
        d.note(cols: 70, rows: 24, at: t0, windowResizing: true)
        let first = d.tick(at: t0.addingTimeInterval(0.4))
        XCTAssertEqual(first?.cols, 70); XCTAssertEqual(first?.rows, 24)
        XCTAssertEqual(d.pendingQuietWindow, 0.1)
        d.note(cols: 80, rows: 30, at: t0.addingTimeInterval(1))     // plain change afterwards
        XCTAssertEqual(d.pendingQuietWindow, 0.1)
        let second = d.tick(at: t0.addingTimeInterval(1.125))
        XCTAssertEqual(second?.cols, 80); XCTAssertEqual(second?.rows, 30)
    }

    // A window burst that ends on an unchanged size is suppressed, and still resets the window.
    func testSuppressedUnchangedBurstAlsoResetsWindow() {
        var d = ResizeDebounce()
        d.note(cols: 80, rows: 24, at: t0)
        let first = d.tick(at: t0.addingTimeInterval(0.125))
        XCTAssertEqual(first?.cols, 80)
        d.note(cols: 80, rows: 24, at: t0.addingTimeInterval(1), windowResizing: true)
        XCTAssertNil(d.tick(at: t0.addingTimeInterval(1.5)))          // suppressed as unchanged
        XCTAssertFalse(d.hasPending)
        XCTAssertEqual(d.pendingQuietWindow, 0.1)
    }

    func testCallerQuietLongerThanLiveWindowWins() {
        var d = ResizeDebounce()
        d.note(cols: 70, rows: 24, at: t0, windowResizing: true)
        XCTAssertNil(d.tick(at: t0.addingTimeInterval(0.5), quiet: 0.75))
        let out = d.tick(at: t0.addingTimeInterval(0.75), quiet: 0.75)
        XCTAssertEqual(out?.cols, 70); XCTAssertEqual(out?.rows, 24)
    }

    // The tick must be retried, not dropped, while a size is pending (clock stepped back).
    func testHasPendingStaysTrueWhenTickReturnsNil() {
        var d = ResizeDebounce()
        XCTAssertFalse(d.hasPending)
        d.note(cols: 80, rows: 24, at: t0.addingTimeInterval(10))
        XCTAssertNil(d.tick(at: t0))                                  // wall clock earlier than the note
        XCTAssertTrue(d.hasPending)
        let out = d.tick(at: t0.addingTimeInterval(10.125))
        XCTAssertEqual(out?.cols, 80); XCTAssertEqual(out?.rows, 24)
        XCTAssertFalse(d.hasPending)
    }

    // MARK: takeShrankAndReturned (rows blanked by a transient shrink, 2026-12-31)

    /// A debounce that has emitted 75x40, then saw `sizes` 1ms apart and went quiet.
    private func settled(after sizes: [(Int, Int)]) -> (ResizeDebounce, emitted: Bool) {
        var d = ResizeDebounce()
        d.note(cols: 75, rows: 40, at: t0)
        XCTAssertEqual(d.tick(at: t0.addingTimeInterval(0.125))?.rows, 40)
        XCTAssertFalse(d.takeShrankAndReturned())                     // the first size is no return
        for (i, s) in sizes.enumerated() {
            d.note(cols: s.0, rows: s.1, at: t0.addingTimeInterval(1 + 0.001 * Double(i)))
        }
        let emitted = d.tick(at: t0.addingTimeInterval(2)) != nil
        return (d, emitted)
    }

    // The device log: 40 -> 9 -> 40 rows within a millisecond. Reported once.
    func testShrinkAndReturnIsReportedOnce() {
        var (d, emitted) = settled(after: [(75, 9), (75, 40)])
        XCTAssertFalse(emitted)
        XCTAssertTrue(d.takeShrankAndReturned())
        XCTAssertFalse(d.takeShrankAndReturned())
    }
    func testOneRowOrOneColumnShorterCounts() {
        var (rows, _) = settled(after: [(75, 39), (75, 40)])
        XCTAssertTrue(rows.takeShrankAndReturned())
        var (cols, _) = settled(after: [(74, 40), (75, 40)])
        XCTAssertTrue(cols.takeShrankAndReturned())
    }
    // Keyboard hide (40 -> 67 -> 40) and plain churn lose nothing: a redraw would only flicker.
    func testGrowOnlyAndUnchangedBurstsAreNotReported() {
        var (grew, _) = settled(after: [(75, 67), (75, 40)])
        XCTAssertFalse(grew.takeShrankAndReturned())
        var (same, _) = settled(after: [(75, 40)])
        XCTAssertFalse(same.takeShrankAndReturned())
    }
    // Ending on a new size is a real resize; the server repaints, and the shrink is not
    // carried into the next burst.
    func testShrinkToANewSizeIsNotReportedNowOrLater() {
        var (d, emitted) = settled(after: [(75, 9), (75, 30)])
        XCTAssertTrue(emitted)
        XCTAssertFalse(d.takeShrankAndReturned())
        d.note(cols: 75, rows: 30, at: t0.addingTimeInterval(3))
        XCTAssertNil(d.tick(at: t0.addingTimeInterval(4)))
        XCTAssertFalse(d.takeShrankAndReturned())
    }

    // MARK: isLiveWindowResize

    func testLiveWindowResizeClassification() {
        // Divider / Stage Manager drag: width changes, not a swap.
        XCTAssertTrue(isLiveWindowResize(previous: (1024, 768), current: (678, 768)))
        // Height-only change (Stage Manager) counts too.
        XCTAssertTrue(isLiveWindowResize(previous: (1024, 768), current: (1024, 600)))
        // Rotation swaps width and height: short window.
        XCTAssertFalse(isLiveWindowResize(previous: (1024, 768), current: (768, 1024)))
        // Keyboard-only change leaves the window alone.
        XCTAssertFalse(isLiveWindowResize(previous: (1024, 768), current: (1024, 768)))
        // First event / no window.
        XCTAssertFalse(isLiveWindowResize(previous: nil, current: (1024, 768)))
        XCTAssertFalse(isLiveWindowResize(previous: (1024, 768), current: nil))
        // Square window: a "swap" is the same size, so unchanged.
        XCTAssertFalse(isLiveWindowResize(previous: (800, 800), current: (800, 800)))
    }
}
