// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// Coalesce a burst of size changes (rotation / keyboard show-hide / window drags) into a
/// single resize once input goes quiet for the burst's quiet window (0.1s, or 0.4s once a
/// window resize is part of the burst). Timestamp-injected.
public struct ResizeDebounce: Equatable, Sendable {
    public static let quiet: TimeInterval = 0.1
    /// Quiet window used while the hosting WINDOW itself is being resized (iPad Split View
    /// divider drag, Stage Manager window drag). A drag pauses and restarts, so
    /// the 0.1s default would emit several intermediate sizes; this waits long enough
    /// that the server sees one resize at the end.
    public static let liveResizeQuiet: TimeInterval = 0.4

    private var pendingCols: Int?
    private var pendingRows: Int?
    private var lastChange: Date?
    /// Quiet window for the burst in progress: `quiet`, raised to `liveResizeQuiet` once any
    /// change in the burst came from a window resize. Reset when a burst is consumed.
    private var pendingQuiet: TimeInterval = ResizeDebounce.quiet
    /// The last size actually EMITTED by `tick`, so an unchanged size is never re-emitted.
    /// Device 2026-07-20: a spring-back's layout churn re-noted the same grid, and without this
    /// guard `tick` re-emitted it, sending tmux a `refresh-client` that forced a full-screen
    /// repaint (visible flicker on a no-op short drag). nil (both) until the first emit. Two
    /// `Int?`s rather than a tuple so `Equatable` still synthesizes.
    private var lastEmittedCols: Int?
    private var lastEmittedRows: Int?
    /// The burst in progress had fewer rows or columns than the last emitted size.
    private var burstShrank = false
    /// Set when such a burst ended back on the last emitted size (`takeShrankAndReturned`).
    private var shrankAndReturned = false

    public init() {}

    /// How long the caller should wait after the latest `note` before calling `tick`.
    /// Longer than `quiet` once the burst includes a window resize.
    public var pendingQuietWindow: TimeInterval { pendingQuiet }

    /// True while a size is noted but not yet emitted or suppressed by `tick`.
    public var hasPending: Bool { lastChange != nil }

    /// Record a requested size; resets the quiet timer. `windowResizing` marks a change
    /// caused by the hosting window being resized (Split View / Stage Manager drag, see
    /// `isLiveWindowResize`); it stretches the quiet window for the whole burst.
    public mutating func note(cols: Int, rows: Int, at now: Date, windowResizing: Bool = false) {
        let base = lastChange == nil ? Self.quiet : pendingQuiet
        pendingQuiet = windowResizing ? max(base, Self.liveResizeQuiet) : base
        pendingCols = cols; pendingRows = rows; lastChange = now
        if let c = lastEmittedCols, let r = lastEmittedRows, cols < c || rows < r { burstShrank = true }
    }

    /// If a pending size has been quiet for the burst's window AND differs from the last
    /// emitted size, return and clear it; else nil (an unchanged size is suppressed, not
    /// re-emitted). The window is `max(quiet, pendingQuietWindow)`: `quiet` is a floor
    /// (default `Self.quiet`, 0.1s), and `pendingQuietWindow` raises it to 0.4s when the burst
    /// includes a window resize, so intermediate sizes coalesce to a single final emit.
    public mutating func tick(at now: Date, quiet: TimeInterval = ResizeDebounce.quiet) -> (cols: Int, rows: Int)? {
        guard let lc = lastChange, let c = pendingCols, let r = pendingRows else { return nil }
        guard now.timeIntervalSince(lc) >= max(quiet, pendingQuiet) else { return nil }
        pendingCols = nil; pendingRows = nil; lastChange = nil; pendingQuiet = Self.quiet
        let shrank = burstShrank
        burstShrank = false
        // Suppress a no-op resize: nothing changed since the last emit, so don't nudge tmux.
        if lastEmittedCols == c, lastEmittedRows == r {
            if shrank { shrankAndReturned = true }
            return nil
        }
        lastEmittedCols = c; lastEmittedRows = r
        return (c, r)
    }

    /// True once after a burst that shrank the grid and ended back on the size the server
    /// already has. The terminal drops the rows below the cursor when it shrinks and adds
    /// blank ones when it grows back, and the server, told of no resize, never repaints
    /// them (2026-12-31): the caller must ask for a redraw. A burst that only grew loses
    /// nothing, so it does not count; redrawing on each one would flicker.
    public mutating func takeShrankAndReturned() -> Bool {
        defer { shrankAndReturned = false }
        return shrankAndReturned
    }
}

/// Whether a grid change came from the hosting window being resized by the user (Split View
/// divider or Stage Manager drag) rather than from rotation or the keyboard. Rotation swaps
/// width and height, settles in one step, and keeps the short quiet window; a keyboard
/// change leaves the window size alone.
/// - Parameters: the window size at the previous and the current grid change, nil when the
///   view had no window.
public func isLiveWindowResize(previous: (width: Double, height: Double)?,
                               current: (width: Double, height: Double)?) -> Bool {
    guard let previous, let current else { return false }
    if previous.width == current.width, previous.height == current.height { return false }
    // A rotation swaps the two dimensions.
    if previous.width == current.height, previous.height == current.width { return false }
    return true
}
