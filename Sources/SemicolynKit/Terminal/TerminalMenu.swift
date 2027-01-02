// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only

/// One entry of the terminal's edit menu.
public enum TerminalMenuItem: Equatable, Sendable {
    case copy, select, selectAll, paste, insertPhoto, zoomPane

    /// The entry's title in the menu (and in Tips).
    public var title: String {
        switch self {
        case .copy: return "Copy"
        case .select: return "Select"
        case .selectAll: return "Select All"
        case .paste: return "Paste"
        case .insertPhoto: return "Insert Photo…"
        case .zoomPane: return "Zoom Pane"
        }
    }
}

/// The edit menu's entries, in order. Select All is offered only on the raw shell's normal
/// screen: there the whole scrollback is local text. Under tmux (alternate screen, panes
/// redrawn in place) it would grab every pane and the status line, so it is left out.
/// Insert Photo is always offered.
///
/// - Parameters:
///   - hasSelection: a selection is active (Copy applies).
///   - canSelectWord: the menu opened on a long press with no selection (Select applies).
///   - canPaste: the pasteboard holds text or an image (Paste applies).
///   - tmuxOnScreen: tmux is drawing (Zoom Pane applies).
///   - localScrollback: the terminal is on its normal screen with local scrollback.
public func terminalMenuItems(hasSelection: Bool, canSelectWord: Bool, canPaste: Bool,
                              tmuxOnScreen: Bool, localScrollback: Bool) -> [TerminalMenuItem] {
    var items: [TerminalMenuItem] = []
    if hasSelection {
        items.append(.copy)
    } else if canSelectWord {
        items.append(.select)
    }
    if localScrollback && !tmuxOnScreen { items.append(.selectAll) }
    if canPaste { items.append(.paste) }
    items.append(.insertPhoto)
    if tmuxOnScreen { items.append(.zoomPane) }
    return items
}
