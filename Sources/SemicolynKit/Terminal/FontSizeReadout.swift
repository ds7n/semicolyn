// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only

/// The text of the transient pill shown while pinching the terminal font size: the size the
/// pinch would commit (whole points, clamped like the saved value) and the grid it gives,
/// e.g. `14 pt · 80×24`.
public func fontSizeReadout(points: Double, cols: Int, rows: Int) -> String {
    let size = Int(TerminalSettings.roundedFont(points))
    return "\(size) pt · \(max(cols, 0))×\(max(rows, 0))"
}
