// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only

/// The columns a row selection may span around `col` in a tmux window with side-by-side
/// panes. tmux draws the border between vertical splits as `│` (U+2502); the nearest one on
/// each side of the touch ends the pane. Heuristic, from the local buffer only (no tmux
/// query): with no border on a side the row runs to that edge of the grid, and a touch ON a
/// border selects just that cell. A `│` in program output (a table, `tree`) clamps too.
///
/// - Parameters:
///   - cells: the row's cell texts, one per column.
///   - col: the touched column.
/// - Returns: inclusive `start` and `end` columns, always containing `col` (clamped to the row).
public func paneRowBounds(cells: [String], col: Int) -> (start: Int, end: Int) {
    guard !cells.isEmpty else { return (max(col, 0), max(col, 0)) }
    let last = cells.count - 1
    let c = min(max(col, 0), last)
    if cells[c] == tmuxVerticalBorder { return (c, c) }
    var start = 0
    var i = c - 1
    while i >= 0 {
        if cells[i] == tmuxVerticalBorder { start = i + 1; break }
        i -= 1
    }
    var end = last
    i = c + 1
    while i <= last {
        if cells[i] == tmuxVerticalBorder { end = i - 1; break }
        i += 1
    }
    return (start, end)
}

/// tmux's vertical pane border glyph (box drawings light vertical).
let tmuxVerticalBorder = "\u{2502}"
