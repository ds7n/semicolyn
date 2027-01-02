// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only

/// A VoiceOver custom action on the terminal. Every terminal action beyond reading text is
/// a touch gesture for a sighted user; these are the same actions offered by name, so a
/// VoiceOver user can copy, paste, scroll in tmux and switch windows without gestures.
public enum TerminalAccessibilityAction: Equatable, Sendable, CaseIterable {
    case copy, selectAll, selectLine, selectScreen, paste, insertPhoto
    case nextWindow, previousWindow, zoomPane
    case scrollUp, scrollDown

    /// The action's name as VoiceOver reads it in the actions rotor.
    public var title: String {
        switch self {
        case .copy:           return "Copy"
        case .selectAll:      return "Select all"
        case .selectLine:     return "Select line"
        case .selectScreen:   return "Select screen"
        case .paste:          return "Paste"
        case .insertPhoto:    return "Insert photo"
        case .nextWindow:     return "Next window"
        case .previousWindow: return "Previous window"
        case .zoomPane:       return "Zoom pane"
        case .scrollUp:       return "Scroll up"
        case .scrollDown:     return "Scroll down"
        }
    }

    /// What VoiceOver speaks once the action ran: these actions change the screen or the
    /// clipboard with no other spoken feedback.
    public var announcement: String {
        switch self {
        case .copy:           return "Copied"
        case .selectAll:      return "Selected all"
        case .selectLine:     return "Selected line"
        case .selectScreen:   return "Selected screen"
        case .paste:          return "Pasted"
        case .insertPhoto:    return "Choose a photo"
        case .nextWindow:     return "Next window"
        case .previousWindow: return "Previous window"
        case .zoomPane:       return "Pane zoom toggled"
        case .scrollUp:       return "Scrolled up"
        case .scrollDown:     return "Scrolled down"
        }
    }

    /// What VoiceOver speaks when the action found nothing to act on (an empty selection or
    /// clipboard, or tmux gone since the actions were listed).
    public var failureAnnouncement: String {
        switch self {
        case .copy:  return "Nothing selected"
        case .paste: return "Nothing to paste"
        default:     return "Not available"
        }
    }

    /// The announcement for a finished action: `announcement` when it acted, else
    /// `failureAnnouncement`, so "Pasted" is never spoken for a paste that did nothing.
    public func announcement(performed: Bool) -> String {
        performed ? announcement : failureAnnouncement
    }
}

/// The custom actions the terminal offers right now, in rotor order. The same state rules
/// as the edit menu (`terminalMenuItems`: Copy needs a selection, Select all only on the
/// raw shell's normal screen, Paste needs text or an image on the clipboard, Insert photo always, Zoom pane needs tmux),
/// plus what has no menu entry: Select line and Select screen wherever Select all is not
/// offered (under tmux, on the alternate screen, over Mosh), so a selection, and with it
/// Copy, is always reachable; window switching under tmux; and scrolling wherever the
/// terminal has no local scrollback to scroll. Local scrollback is already scrolled by
/// VoiceOver's three-finger swipe.
///
/// - Parameters:
///   - hasSelection: a selection is active.
///   - canPaste: the pasteboard holds text or an image.
///   - tmuxOnScreen: tmux is drawing.
///   - localScrollback: the terminal is on its normal screen with local scrollback.
public func terminalAccessibilityActions(hasSelection: Bool, canPaste: Bool,
                                         tmuxOnScreen: Bool,
                                         localScrollback: Bool) -> [TerminalAccessibilityAction] {
    var actions: [TerminalAccessibilityAction] = []
    if hasSelection { actions.append(.copy) }
    if localScrollback && !tmuxOnScreen {
        actions.append(.selectAll)
    } else {
        actions.append(contentsOf: [.selectLine, .selectScreen])
    }
    if canPaste { actions.append(.paste) }
    actions.append(.insertPhoto)
    if tmuxOnScreen { actions.append(contentsOf: [.nextWindow, .previousWindow, .zoomPane]) }
    if !localScrollback { actions.append(contentsOf: [.scrollUp, .scrollDown]) }
    return actions
}

// MARK: - Selecting

/// The columns Select line covers on the cursor's row: the whole row, or under tmux the part
/// inside the cursor's pane (`paneRowBounds`, from the row's cell texts), clamped to the grid.
public func accessibilityLineSelection(cells: [String], cursorCol: Int, cols: Int,
                                       tmuxOnScreen: Bool) -> (start: Int, end: Int) {
    let last = max(cols, 1) - 1
    guard tmuxOnScreen else { return (0, last) }
    let bounds = paneRowBounds(cells: cells, col: min(max(cursorCol, 0), last))
    return (min(bounds.start, last), min(bounds.end, last))
}

/// Select screen: every visible cell, from the top-left of the viewport to the bottom-right
/// (inclusive cells, absolute rows). `topRow` is the absolute row at the top of the viewport.
public func accessibilityScreenSelection(topRow: Int, rows: Int,
                                         cols: Int) -> (start: GestureCell, end: GestureCell) {
    (GestureCell(col: 0, row: topRow),
     GestureCell(col: max(cols, 1) - 1, row: topRow + max(rows, 1) - 1))
}

// MARK: - Scrolling

/// How one VoiceOver Scroll up / down step reaches the screen.
public enum AccessibilityScrollRoute: Equatable, Sendable {
    /// tmux copy mode over the control connection; `steps` commands of five lines.
    case tmuxBinding
    /// SGR wheel events, one line (or one tmux step of five) each.
    case wheel
    /// Arrow keys, one line each.
    case arrows
}

/// One scroll step: the route, how many units to send, and (for wheel events) the 1-based
/// cell they are reported at.
public struct AccessibilityScrollPlan: Equatable, Sendable {
    public let route: AccessibilityScrollRoute
    public let steps: Int
    public let col: Int
    public let row: Int
}

/// The step for Scroll up / down, about half a screen: under tmux with its mouse option off,
/// whole 5-line copy-mode steps (never more than half the viewport, at least one, at most
/// the two `tmuxScrollCommands` allows); under tmux with the mouse on, wheel events of five
/// lines each, `ceil(halfRows / 5)` and at least one; a full-screen program with mouse
/// reporting gets `halfRows` single-line wheel events, one without it `halfRows` arrows.
/// The wheel is reported at the cursor cell (the active pane), clamped to the grid, never at
/// the top-left corner or a status line.
///
/// - Parameters:
///   - tmuxOnScreen: tmux is drawing.
///   - mouseReporting: the terminal reports the mouse (tmux `mouse on`, or the program).
///   - keys: the user's alt-screen scroll keys (wheel or arrows).
///   - rows, cols: the grid size.
///   - cursorCol, cursorRow: the cursor cell, zero based, viewport relative.
public func accessibilityScrollPlan(tmuxOnScreen: Bool, mouseReporting: Bool, keys: AltScrollKeys,
                                    rows: Int, cols: Int, cursorCol: Int,
                                    cursorRow: Int) -> AccessibilityScrollPlan {
    let half = max(rows, 1) / 2
    let col = min(max(cursorCol + 1, 1), max(cols, 1))
    let row = min(max(cursorRow + 1, 1), max(rows, 1))
    func plan(_ route: AccessibilityScrollRoute, _ steps: Int) -> AccessibilityScrollPlan {
        AccessibilityScrollPlan(route: route, steps: steps, col: col, row: row)
    }
    if usesTmuxScrollBinding(tmuxOnScreen: tmuxOnScreen, mouseReporting: mouseReporting, keys: keys) {
        return plan(.tmuxBinding, min(2, max(1, half / 5)))
    }
    switch keys {
    case .arrows:
        return plan(.arrows, max(1, half))
    case .wheel:
        // tmux scrolls five lines per wheel event; a program, one.
        return plan(.wheel, tmuxOnScreen ? max(1, (half + 4) / 5) : max(1, half))
    }
}
