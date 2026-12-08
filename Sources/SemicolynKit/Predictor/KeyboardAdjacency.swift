// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only

/// The QWERTY letter rows, left to right. Each row is shifted half a key right of the
/// one above it, which fixes the adjacency rule in ``areKeyboardNeighbors(_:_:)``.
private let qwertyRows: [[Character]] = ["qwertyuiop", "asdfghjkl", "zxcvbnm"].map { Array($0) }

/// Letter -> (row, column) on the QWERTY rows.
private let qwertyPositions: [String: (row: Int, column: Int)] = {
    var out: [String: (row: Int, column: Int)] = [:]
    for (row, keys) in qwertyRows.enumerated() {
        for (column, key) in keys.enumerated() { out[String(key)] = (row, column) }
    }
    return out
}()

/// True when `a` and `b` are different letters on physically touching QWERTY keys
/// (case-insensitive): the keys beside it in its row, and the two keys above and the
/// two keys below it (each row sits half a key to the right of the row above, so
/// `s` touches `w e` above and `z x` below). Anything that is not a letter has no
/// neighbors. Symmetric. Pure and static: a table lookup, no layout detection.
func areKeyboardNeighbors(_ a: Character, _ b: Character) -> Bool {
    guard let from = qwertyPositions[a.lowercased()],
          let to = qwertyPositions[b.lowercased()] else { return false }
    let shift = to.column - from.column
    switch to.row - from.row {
    case 0: return abs(shift) == 1
    case 1: return shift == -1 || shift == 0      // the row below sits half a key left
    case -1: return shift == 0 || shift == 1      // the row above sits half a key right
    default: return false
    }
}
