// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only

/// A pane/window action from the keybar dpad long-press menu. The App
/// (`PlainTmuxController.onWindowAction`) maps each case to a `TmuxAction` and sends
/// that action's private bound sequence (`gestureSequence`); the bound command acts on
/// the currently-active pane, which is the target.
public enum WindowMenuAction: CaseIterable, Sendable {
    case splitHorizontal   // pane to the right
    case splitVertical     // pane below
    case closePane
    case newWindow
    case zoom
    case nextWindow
    case previousWindow

    /// The pane menu's entry title. Zoom names both directions: tmux zoom is a toggle and the
    /// app does not track the zoom state.
    public var title: String {
        switch self {
        case .splitHorizontal: return "Split Right"
        case .splitVertical:   return "Split Down"
        case .closePane:       return "Close Pane"
        case .newWindow:       return "New Window"
        case .zoom:            return "Zoom / Unzoom Pane"
        case .nextWindow:      return "Next Window"
        case .previousWindow:  return "Previous Window"
        }
    }
}
