// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only

/// The single terminal gesture state machine (spec 2026-10-04). Pure and deterministic:
/// touch events and timer ticks (with their timestamps) in, `GestureIntent`s out. It never
/// reads a clock; `nextDeadline` tells the caller when to call `tick(at:)`.
public struct GestureEngine: Sendable {
    private struct PendingTap: Sendable {
        var deadline: Double
        var cell: GestureCell
    }

    private struct Sample: Sendable {
        var time: Double
        var point: GesturePoint
    }

    private enum State: Sendable {
        case idle
        /// One finger down, not yet a drag. `stoppedFling`: this touch stopped a fling, so its
        /// release is not a tap. `onHandle`: started on a selection handle (never long-presses).
        case pressed(start: GesturePoint, startTime: Double, handle: SelectionEnd?,
                     longPressEligible: Bool, stoppedFling: Bool, context: GestureContext)
        /// Held past the long-press threshold at `at`; the edit menu opens there on release.
        case longPressed(at: GesturePoint)
        /// `grabOffset`: grabbed cell's centre minus the touch-down point, added to every move
        /// so the grabbed end tracks the finger's travel rather than the cell under it.
        /// `nextAuto`: when the held handle next auto-scrolls (nil away from the edges).
        case draggingHandle(anchor: GestureCell, grabOffset: GesturePoint, last: GesturePoint,
                            context: GestureContext, nextAuto: Double?)
        /// `cue`: the edge cue shown now (-1 / +1 = the window it points at, 0 = none).
        case swiping(start: GesturePoint, samples: [Sample], context: GestureContext, cue: Int)
        case scrolling(start: GesturePoint, emitted: Int, samples: [Sample], context: GestureContext)
        case flinging(velocity: Double, startTime: Double, lastTick: Double, emitted: Int,
                      at: GestureCell, context: GestureContext)
        case twoFinger(startTime: Double, start: GesturePoint, moved: Bool, context: GestureContext)
    }

    private var state: State = .idle
    private var tapCount = 0
    private var lastTapTime: Double?
    private var lastTapPoint: GesturePoint?
    private var pendingTap: PendingTap?
    /// Why the last `handle(_:context:)` / `tick(at:)` call did what it did: the `reason=` of
    /// the App's `gesture:intent` decision line (e.g. `axisLock:swipe`, `tap:2`, `commit`).
    public private(set) var lastReason = "none"

    public init() {}

    public var stateName: String {
        switch state {
        case .idle: return "idle"
        case .pressed: return "pressed"
        case .longPressed: return "longPressed"
        case .draggingHandle: return "draggingHandle"
        case .swiping: return "swiping"
        case .scrolling: return "scrolling"
        case .flinging: return "flinging"
        case .twoFinger: return "twoFinger"
        }
    }

    /// The next time `tick(at:)` must be called, or nil when nothing is pending.
    public var nextDeadline: Double? {
        var deadlines: [Double] = []
        if case let .pressed(_, startTime, _, eligible, _, _) = state, eligible {
            deadlines.append(startTime + GestureThresholds.longPressDuration)
        }
        if let pendingTap { deadlines.append(pendingTap.deadline) }
        if case let .flinging(_, _, lastTick, _, _, _) = state {
            deadlines.append(lastTick + GestureThresholds.flingFrameInterval)
        }
        if case let .draggingHandle(_, _, _, _, nextAuto) = state, let nextAuto {
            deadlines.append(nextAuto)
        }
        return deadlines.min()
    }

    public mutating func handle(_ event: TouchEvent, context: GestureContext) -> [GestureIntent] {
        switch event.phase {
        case .down: return touchDown(event, context)
        case .move: return touchMove(event)
        case .up: return touchUp(event)
        case .cancel: return touchCancel(event)
        }
    }

    public mutating func tick(at time: Double) -> [GestureIntent] {
        var out: [GestureIntent] = []
        if let pending = pendingTap, time >= pending.deadline {
            pendingTap = nil
            out.append(.tap(pending.cell))
            lastReason = "tap:held"
        }
        switch state {
        case let .pressed(start, startTime, _, eligible, _, ctx)
            where eligible && time - startTime >= GestureThresholds.longPressDuration:
            // The menu opens while the finger is still down: a held finger drags nothing
            // here (moves are ignored), so waiting for release would only add delay.
            state = .longPressed(at: start)
            lastReason = "longPress"
            resetTapSequence()
            out.append(.holdMenu(GestureGeometry.cell(at: start, in: ctx), at: start))
        case let .flinging(velocity, startTime, _, emitted, at, ctx):
            let momentum = ScrollMomentum(velocity: velocity)
            let t = time - startTime
            let step = Self.lineDelta(totalDy: momentum.offset(at: t), emitted: emitted, context: ctx)
            if step.delta != 0 { out.append(.scroll(lines: step.delta, at: at)) }
            if momentum.isFinished(at: t) {
                state = .idle
                lastReason = "flingEnd"
            } else {
                state = .flinging(velocity: velocity, startTime: startTime, lastTick: time,
                                  emitted: step.emitted, at: at, context: ctx)
            }
        case let .draggingHandle(anchor, offset, last, ctx, nextAuto)
            where nextAuto != nil && time >= nextAuto!:
            // A handle held at the top or bottom edge scrolls the local scrollback. The
            // caller re-reads the geometry afterwards and calls `refreshContext(_:)`, which
            // re-maps the held finger to a cell and emits the new selection.
            let step = Self.autoScrollLines(at: last, context: ctx)
            state = .draggingHandle(anchor: anchor, grabOffset: offset, last: last, context: ctx,
                                    nextAuto: step == 0 ? nil : time + GestureThresholds.autoScrollInterval)
            if step != 0 {
                lastReason = "autoScroll"
                out.append(.scroll(lines: step, at: GestureGeometry.cell(at: last, in: ctx)))
            }
        default:
            break
        }
        return out
    }

    /// The scroll geometry changed under a held selection handle (an auto-scroll step was
    /// applied): adopt the fresh `topRow` / content offset, then re-map the finger to its
    /// new cell. A no-op outside a handle drag. Selection anchors are absolute rows, so only
    /// the viewport mapping goes stale as the view scrolls.
    public mutating func refreshContext(_ fresh: GestureContext) -> [GestureIntent] {
        guard case let .draggingHandle(anchor, offset, last, ctx, nextAuto) = state else { return [] }
        var updated = ctx
        updated.topRow = fresh.topRow
        updated.contentOffsetY = fresh.contentOffsetY
        // Re-check the live screen: if tmux or a full-screen app took over mid-drag, the
        // local scrollback is gone and auto-scroll must stop.
        updated.mode = fresh.mode
        updated.screen = fresh.screen
        // The view did not move (the buffer's top or bottom): stop the schedule. The next
        // move inside the edge zone starts it again, so it never spins at a limit.
        let moved = fresh.topRow != ctx.topRow
        let schedule = moved && Self.autoScrollLines(at: last, context: updated) != 0 ? nextAuto : nil
        state = .draggingHandle(anchor: anchor, grabOffset: offset, last: last, context: updated, nextAuto: schedule)
        lastReason = "autoScroll:refresh"
        return [Self.selectionIntent(anchor: anchor, point: last, offset: offset, context: updated)]
    }

    /// Signed lines per auto-scroll step for a finger at `p` (positive = older content), 0
    /// away from the edges or outside the local scrollback (tmux and full-screen apps have no
    /// local history to scroll).
    private static func autoScrollLines(at p: GesturePoint, context ctx: GestureContext) -> Int {
        guard ctx.mode == .local, ctx.screen == .rawShell, ctx.cellHeight > 0 else { return 0 }
        let edge = GestureThresholds.autoScrollEdge
        let height = Double(ctx.rows) * ctx.cellHeight
        let toTop = p.y, toBottom = height - p.y
        if toTop < edge {
            return 1 + Int(min(1, (edge - toTop) / edge) * 2)
        }
        if toBottom < edge {
            return -(1 + Int(min(1, (edge - toBottom) / edge) * 2))
        }
        return 0
    }

    // MARK: events

    private mutating func touchDown(_ e: TouchEvent, _ ctx: GestureContext) -> [GestureIntent] {
        if e.touchCount >= 2 {
            var out: [GestureIntent] = []
            if case let .draggingHandle(_, _, last, _, _) = state {
                out.append(.endSelectionDrag(last, showMenu: false))
            }
            // A second finger cancels a window swipe: clear its edge cue.
            if case let .swiping(_, _, _, cue) = state, cue != 0 {
                out.append(.swipeCue(delta: 0))
            }
            if case .twoFinger = state { return out }   // a third finger: keep the two-finger touch
            lastReason = "twoFinger"
            pendingTap = nil
            resetTapSequence()
            state = .twoFinger(startTime: e.time, start: e.point, moved: false, context: ctx)
            return out
        }
        let stoppedFling: Bool = { if case .flinging = state { return true }; return false }()
        let handle = GestureGeometry.handle(at: e.point, in: ctx)
        lastReason = stoppedFling ? "flingStop" : handle == nil ? "down" : "down:handle"
        state = .pressed(start: e.point, startTime: e.time, handle: handle,
                         longPressEligible: handle == nil && !stoppedFling,
                         stoppedFling: stoppedFling, context: ctx)
        return []
    }

    private mutating func touchMove(_ e: TouchEvent) -> [GestureIntent] {
        switch state {
        case let .pressed(start, startTime, handle, eligible, stoppedFling, ctx):
            let distance = e.point.distance(to: start)
            if let handle, let selection = ctx.selection, distance >= GestureThresholds.deadZone {
                let anchor = handle == .start ? selection.end : selection.start
                let grabbed = GestureGeometry.cellCenter(handle == .start ? selection.start : selection.end, in: ctx)
                let offset = GesturePoint(x: grabbed.x - start.x, y: grabbed.y - start.y)
                state = .draggingHandle(anchor: anchor, grabOffset: offset, last: e.point, context: ctx,
                                        nextAuto: Self.nextAuto(at: e.point, time: e.time, nextAuto: nil, context: ctx))
                lastReason = "handle"
                return [Self.selectionIntent(anchor: anchor, point: e.point, offset: offset, context: ctx)]
            }
            switch DragAxisLock.resolve(dx: e.point.x - start.x, dy: e.point.y - start.y,
                                        isMultiWindowTmux: ctx.screen == .plainTmux && ctx.multiWindow) {
            case .pending:
                lastReason = "deadZone"
                state = .pressed(start: start, startTime: startTime, handle: handle,
                                 longPressEligible: eligible && distance < GestureThresholds.longPressSlop,
                                 stoppedFling: stoppedFling, context: ctx)
                return []
            case .switchWindow:
                // Seed the velocity samples with the touch-down point: a fast flick may have
                // only one move past the dead zone before release.
                lastReason = "axisLock:swipe"
                let samples = [Sample(time: startTime, point: start), Sample(time: e.time, point: e.point)]
                let cue = Self.swipeCue(dx: e.point.x - start.x, context: ctx)
                state = .swiping(start: start, samples: samples, context: ctx, cue: cue)
                return cue == 0 ? [] : [.swipeCue(delta: cue)]
            case .scroll:
                lastReason = "axisLock:scroll"
                // Scrolling in tmux or a full-screen app redraws the screen in place, so a
                // highlight left behind would cover different text. Local scrollback moves
                // the highlight with its text, so it stays.
                let stale: [GestureIntent] = ctx.mode == .app && ctx.selection != nil ? [.clearSelection] : []
                return stale + scroll(to: e, start: start, emitted: 0,
                                      samples: [Sample(time: startTime, point: start)], context: ctx)
            }
        case let .draggingHandle(anchor, offset, _, ctx, nextAuto):
            state = .draggingHandle(anchor: anchor, grabOffset: offset, last: e.point, context: ctx,
                                    nextAuto: Self.nextAuto(at: e.point, time: e.time, nextAuto: nextAuto, context: ctx))
            lastReason = "handle"
            return [Self.selectionIntent(anchor: anchor, point: e.point, offset: offset, context: ctx)]
        case let .swiping(start, samples, ctx, cue):
            lastReason = "swipe"
            let now = Self.swipeCue(dx: e.point.x - start.x, context: ctx)
            state = .swiping(start: start,
                             samples: Self.trim(samples + [Sample(time: e.time, point: e.point)], now: e.time),
                             context: ctx, cue: now)
            return now == cue ? [] : [.swipeCue(delta: now)]
        case let .scrolling(start, emitted, samples, ctx):
            lastReason = "scroll"
            return scroll(to: e, start: start, emitted: emitted, samples: samples, context: ctx)
        case let .twoFinger(startTime, start, moved, ctx):
            lastReason = "twoFinger:move"
            state = .twoFinger(startTime: startTime, start: start,
                               moved: moved || (e.touchCount >= 2 && e.point.distance(to: start) >= GestureThresholds.longPressSlop),
                               context: ctx)
            return []
        case .idle, .longPressed, .flinging:
            return []
        }
    }

    private mutating func touchUp(_ e: TouchEvent) -> [GestureIntent] {
        switch state {
        case let .pressed(start, _, _, _, stoppedFling, ctx):
            state = .idle
            if stoppedFling {
                lastReason = "flingStop"
                return []
            }
            return tapReleased(at: start, time: e.time, context: ctx)
        case .longPressed:
            // The menu already opened when the hold was detected; lifting just ends it.
            state = .idle
            lastReason = "longPressEnd"
            return []
        case .draggingHandle:
            state = .idle
            lastReason = "handleRelease"
            return [.endSelectionDrag(e.point, showMenu: true)]
        case let .swiping(start, samples, ctx, cue):
            state = .idle
            let all = Self.trim(samples + [Sample(time: e.time, point: e.point)], now: e.time)
            switch SwitchCommitDecision.resolve(dx: e.point.x - start.x, width: ctx.viewWidth,
                                                velocity: Self.velocity(all).x) {
            case let .commit(delta):
                lastReason = "commit"
                return (cue == 0 ? [] : [.swipeCue(delta: 0)]) + [.switchWindow(delta: delta)]
            case .springBack:
                lastReason = "springBack"
                return cue == 0 ? [] : [.swipeCue(delta: 0)]
            }
        case let .scrolling(start, emitted, samples, ctx):
            let out = scroll(to: e, start: start, emitted: emitted, samples: samples, context: ctx)
            guard case let .scrolling(_, _, finalSamples, _) = state else { return out }
            let v = Self.velocity(finalSamples).y
            if ScrollMomentum(velocity: v).isFinished(at: 0) {
                state = .idle
                lastReason = "scrollEnd"
            } else {
                lastReason = "fling"
                state = .flinging(velocity: v, startTime: e.time, lastTick: e.time, emitted: 0,
                                  at: GestureGeometry.cell(at: e.point, in: ctx), context: ctx)
            }
            return out
        case let .twoFinger(startTime, _, moved, ctx):
            guard e.touchCount == 0 else {               // another finger is still down
                lastReason = "twoFinger:lift"
                return []
            }
            state = .idle
            if !moved, ctx.selection != nil,
               e.time - startTime <= GestureThresholds.twoFingerTapMaxDuration {
                lastReason = "twoFingerTap"
                return [.showMenu(e.point)]
            }
            lastReason = "twoFinger:end"
            return []
        case .idle, .flinging:
            return []
        }
    }

    private mutating func touchCancel(_ e: TouchEvent) -> [GestureIntent] {
        switch state {
        case let .draggingHandle(_, _, last, _, _):
            state = .idle
            lastReason = "cancel"
            return [.endSelectionDrag(last, showMenu: false)]
        case let .swiping(_, _, _, cue):
            state = .idle
            lastReason = "cancel"
            return cue == 0 ? [] : [.swipeCue(delta: 0)]
        case .flinging:
            return []   // no finger owns a fling
        default:
            state = .idle
            lastReason = "cancel"
            return []
        }
    }

    // MARK: helpers

    /// The edge cue for a window swipe `dx` points from its start: the window the swipe is
    /// heading to once it is past the commit distance (-1 previous, +1 next), else 0.
    private static func swipeCue(dx: Double, context ctx: GestureContext) -> Int {
        guard ctx.viewWidth > 0, abs(dx) >= SwitchCommitDecision.distanceFraction * ctx.viewWidth else { return 0 }
        return dx > 0 ? -1 : 1
    }

    /// When a handle drag at `p` next auto-scrolls: keep a running schedule, start one when
    /// the finger enters an edge zone, cancel it when it leaves.
    private static func nextAuto(at p: GesturePoint, time: Double, nextAuto: Double?,
                                 context ctx: GestureContext) -> Double? {
        guard autoScrollLines(at: p, context: ctx) != 0 else { return nil }
        return nextAuto ?? time + GestureThresholds.autoScrollInterval
    }

    // MARK: scroll

    /// Advance a scroll to `e`, emitting whole lines; leaves the engine in `.scrolling`.
    private mutating func scroll(to e: TouchEvent, start: GesturePoint, emitted: Int,
                                 samples: [Sample], context ctx: GestureContext) -> [GestureIntent] {
        let step = Self.lineDelta(totalDy: e.point.y - start.y, emitted: emitted, context: ctx)
        state = .scrolling(start: start, emitted: step.emitted,
                           samples: Self.trim(samples + [Sample(time: e.time, point: e.point)], now: e.time),
                           context: ctx)
        return step.delta == 0 ? [] : [.scroll(lines: step.delta, at: GestureGeometry.cell(at: e.point, in: ctx))]
    }

    /// Lines to emit for a cumulative finger travel `totalDy`, given `emitted` so far.
    /// Truncates toward zero and clamps each emit to `maxLinesPerEmit`.
    private static func lineDelta(totalDy: Double, emitted: Int,
                                  context ctx: GestureContext) -> (delta: Int, emitted: Int) {
        guard ctx.cellHeight > 0 else { return (0, emitted) }
        let target = Int(totalDy * ctx.scrollGain / ctx.cellHeight)
        let limit = GestureThresholds.maxLinesPerEmit
        let delta = min(max(target - emitted, -limit), limit)
        return (delta, emitted + delta)
    }

    /// Keep samples inside the velocity window (at least the last two).
    private static func trim(_ samples: [Sample], now: Double) -> [Sample] {
        let recent = samples.filter { now - $0.time <= GestureThresholds.velocityWindow }
        return recent.count >= 2 ? recent : Array(samples.suffix(2))
    }

    /// Points per second between the first and last sample.
    private static func velocity(_ samples: [Sample]) -> (x: Double, y: Double) {
        guard let first = samples.first, let last = samples.last, last.time > first.time else { return (0, 0) }
        let dt = last.time - first.time
        return ((last.point.x - first.point.x) / dt, (last.point.y - first.point.y) / dt)
    }

    // MARK: selection

    private static func selectionIntent(anchor: GestureCell, point: GesturePoint, offset: GesturePoint,
                                        context ctx: GestureContext) -> GestureIntent {
        let moving = GestureGeometry.cell(at: GesturePoint(x: point.x + offset.x, y: point.y + offset.y), in: ctx)
        let o = orderedSelection(a: (anchor.col, anchor.row), b: (moving.col, moving.row))
        return .setSelection(start: GestureCell(col: o.start.col, row: o.start.row),
                             end: GestureCell(col: o.end.col, row: o.end.row), loupe: point)
    }

    // MARK: taps

    private mutating func tapReleased(at p: GesturePoint, time t: Double,
                                      context ctx: GestureContext) -> [GestureIntent] {
        let continues: Bool = {
            guard tapCount < 3, let lastTime = lastTapTime, let lastPoint = lastTapPoint else { return false }
            return t - lastTime <= GestureThresholds.multiTapInterval
                && p.distance(to: lastPoint) <= GestureThresholds.multiTapDistance
        }()
        tapCount = continues ? tapCount + 1 : 1
        lastTapTime = t
        lastTapPoint = p
        lastReason = "tap:\(tapCount)"
        let cell = GestureGeometry.cell(at: p, in: ctx)
        switch tapCount {
        case 1:
            var out: [GestureIntent] = [.restoreKeyboard]
            if ctx.selection != nil {
                out.append(GestureGeometry.isInsideSelection(cell, in: ctx) ? .showMenu(p) : .clearSelection)
                return out
            }
            // A tap that only brings the keyboard back is consumed by that, but ONLY for the
            // two actions that move something the user did not aim at: the pane cycle and
            // the cursor move. Mouse clicks still go through.
            switch (ctx.screen, ctx.mode) {
            case (.plainTmux, _):
                if ctx.appMouseOn {
                    out.append(.tap(cell))   // a click on the exact pane: harmless to repeat
                } else if !ctx.keyboardHidden {
                    // Mouse off cycles to the next pane: wait out the multi-tap window so
                    // the first tap of a double or triple tap never moves focus.
                    pendingTap = PendingTap(deadline: t + GestureThresholds.multiTapInterval, cell: cell)
                }
            case (.rawShell, .local):
                if !ctx.keyboardHidden {
                    pendingTap = PendingTap(deadline: t + GestureThresholds.multiTapInterval, cell: cell)
                }
            case (.rawShell, .app):
                if ctx.appMouseOn {
                    pendingTap = PendingTap(deadline: t + GestureThresholds.multiTapInterval, cell: cell)
                }
            }
            return out
        case 2:
            pendingTap = nil
            return [.selectWord(cell, at: p)]
        default:
            return [.selectLine(row: cell.row, at: p)]
        }
    }

    private mutating func resetTapSequence() {
        tapCount = 0
        lastTapTime = nil
        lastTapPoint = nil
        pendingTap = nil
    }
}
