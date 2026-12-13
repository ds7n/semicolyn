// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only

/// The arrow-key movement to walk the terminal cursor from its current cell to a tapped
/// cell on the SAME row (pure horizontal: the col delta as left/right runs). A tap on any
/// other row returns `[]`: Up/Down at a shell prompt recall history and replace the line
/// being typed, so a cross-row tap must never send them. Returns `[]` as well when the tap
/// lands on the current cell. Delegates the signed-delta to runs step to the existing
/// `arrowEvents(cols:rows:)` so tap and drag share one arrow encoder.
public func cursorTapArrows(fromCol: Int, fromRow: Int, toCol: Int, toRow: Int) -> [ArrowRun] {
    guard toRow == fromRow else { return [] }
    return arrowEvents(cols: toCol - fromCol, rows: 0)
}
