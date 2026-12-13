// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import SemicolynKit

final class ResizeDebounceTests: XCTestCase {
    private let t0 = Date(timeIntervalSinceReferenceDate: 2_000_000)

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
        XCTAssertNotNil(d.tick(at: t0.addingTimeInterval(0.1)))        // first emit: 80x24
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
        XCTAssertNotNil(d.tick(at: t0.addingTimeInterval(0.1)))        // >= 0.1 -> emit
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
        // A slow drag: a new grid every 0.3s (> 0.1s default, < 0.4s live window).
        for (i, cols) in [90, 80, 70, 60, 50].enumerated() {
            let t = t0.addingTimeInterval(0.3 * Double(i))
            d.note(cols: cols, rows: 24, at: t, windowResizing: true)
            if let o = d.tick(at: t.addingTimeInterval(0.299)) { emitted.append(o) }
        }
        XCTAssertTrue(emitted.isEmpty)                            // nothing mid-drag
        let end = t0.addingTimeInterval(0.3 * 4 + 0.4)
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

    func testLiveWindowStaysStickyForBurst() {
        var d = ResizeDebounce()
        d.note(cols: 70, rows: 24, at: t0, windowResizing: true)
        d.note(cols: 72, rows: 24, at: t0.addingTimeInterval(0.05))   // keyboard-style change, same burst
        XCTAssertEqual(d.pendingQuietWindow, 0.4)
        XCTAssertNil(d.tick(at: t0.addingTimeInterval(0.2)))
    }

    func testQuietWindowResetsAfterEmit() {
        var d = ResizeDebounce()
        d.note(cols: 70, rows: 24, at: t0, windowResizing: true)
        XCTAssertNotNil(d.tick(at: t0.addingTimeInterval(0.4)))
        XCTAssertEqual(d.pendingQuietWindow, 0.1)
        d.note(cols: 80, rows: 30, at: t0.addingTimeInterval(1))     // plain change afterwards
        XCTAssertEqual(d.pendingQuietWindow, 0.1)
        XCTAssertNotNil(d.tick(at: t0.addingTimeInterval(1.1)))
    }

    func testCallerQuietLongerThanLiveWindowWins() {
        var d = ResizeDebounce()
        d.note(cols: 70, rows: 24, at: t0, windowResizing: true)
        XCTAssertNil(d.tick(at: t0.addingTimeInterval(0.5), quiet: 0.6))
        XCTAssertNotNil(d.tick(at: t0.addingTimeInterval(0.6), quiet: 0.6))
    }
}
