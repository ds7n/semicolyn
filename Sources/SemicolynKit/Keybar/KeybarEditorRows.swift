// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// One row of Settings → Keybar, which shows the whole bar as a single list so a key
/// can be dragged from one region into another (SwiftUI cannot drag between sections).
/// Each region is a title row, its keys, then its Add row.
public enum KeybarEditorRow: Hashable, Sendable {
    case title(KeybarRegion)
    case key(KeybarSlot, KeybarRegion)
    case add(KeybarRegion)

    /// Only keys can be dragged; titles and Add rows stay put.
    public var isMovable: Bool {
        if case .key = self { return true }
        return false
    }
}

extension KeybarLayout {
    /// The editor's rows, top to bottom: for each region its title, keys and Add row.
    public var editorRows: [KeybarEditorRow] {
        KeybarRegion.allCases.flatMap { region in
            [.title(region)] + slots(in: region).map { .key($0, region) } + [.add(region)]
        }
    }

    /// The layout after an `onMove` drag in the editor's rows. A key belongs to the
    /// region of the nearest title above it, so dropping it below another region's
    /// title moves it there. Nil when the drag is refused: a title or Add row was
    /// moved, a key landed above the first title, or a rule broke (Esc or the Pad into
    /// the middle).
    public func movingEditorRows(fromOffsets source: IndexSet, toOffset destination: Int) -> KeybarLayout? {
        let rows = editorRows
        guard source.allSatisfy({ rows.indices.contains($0) && rows[$0].isMovable }) else { return nil }
        let moved = KeybarLayout._moved(rows, fromOffsets: source, toOffset: destination)
        var regions: [KeybarRegion: [KeybarSlot]] = [:]
        var current: KeybarRegion?
        for row in moved {
            switch row {
            case .title(let r): current = r
            case .add: continue
            case .key(let slot, _):
                guard let r = current else { return nil }
                regions[r, default: []].append(slot)
            }
        }
        let result = KeybarLayout(left: regions[.left] ?? [],
                                  middle: regions[.middle] ?? [],
                                  right: regions[.right] ?? [])
        guard result.isValid else { return nil }
        return result
    }
}
