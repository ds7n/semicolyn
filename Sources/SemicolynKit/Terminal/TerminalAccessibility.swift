// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only

/// A VoiceOver custom action on the terminal. Every terminal action beyond reading text is
/// a touch gesture for a sighted user; these are the same actions offered by name, so a
/// VoiceOver user can copy, paste, scroll in tmux and switch windows without gestures.
public enum TerminalAccessibilityAction: Equatable, Sendable, CaseIterable {
    case copy, selectAll, paste
    case nextWindow, previousWindow, zoomPane
    case scrollUp, scrollDown

    /// The action's name as VoiceOver reads it in the actions rotor.
    public var title: String {
        switch self {
        case .copy:           return "Copy"
        case .selectAll:      return "Select all"
        case .paste:          return "Paste"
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
        case .paste:          return "Pasted"
        case .nextWindow:     return "Next window"
        case .previousWindow: return "Previous window"
        case .zoomPane:       return "Pane zoom toggled"
        case .scrollUp:       return "Scrolled up"
        case .scrollDown:     return "Scrolled down"
        }
    }
}

/// The custom actions the terminal offers right now, in rotor order. The same state rules
/// as the edit menu (`terminalMenuItems`: Copy needs a selection, Select all only on the
/// raw shell's normal screen, Paste needs text on the clipboard, Zoom pane needs tmux),
/// plus what has no menu entry: window switching under tmux, and scrolling wherever the
/// terminal has no local scrollback to scroll (tmux, or a full-screen program). Local
/// scrollback is already scrolled by VoiceOver's three-finger swipe.
///
/// - Parameters:
///   - hasSelection: a selection is active.
///   - clipboardHasText: the pasteboard holds text.
///   - tmuxOnScreen: tmux is drawing.
///   - localScrollback: the terminal is on its normal screen with local scrollback.
public func terminalAccessibilityActions(hasSelection: Bool, clipboardHasText: Bool,
                                         tmuxOnScreen: Bool,
                                         localScrollback: Bool) -> [TerminalAccessibilityAction] {
    var actions: [TerminalAccessibilityAction] = []
    if hasSelection { actions.append(.copy) }
    if localScrollback && !tmuxOnScreen { actions.append(.selectAll) }
    if clipboardHasText { actions.append(.paste) }
    if tmuxOnScreen { actions.append(contentsOf: [.nextWindow, .previousWindow, .zoomPane]) }
    if !localScrollback { actions.append(contentsOf: [.scrollUp, .scrollDown]) }
    return actions
}
