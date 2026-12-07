// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only

/// What a long press on the keybar's Tab key does.
public enum TabLongPressAction: Equatable, Sendable {
    /// Open the tmux pane menu (Split Right/Down, New Window, Zoom, Close Pane).
    case paneMenu
    /// Send Tab, as a tap would: outside tmux there is no pane menu, and a held Tab
    /// must still do something rather than nothing.
    case tab
}

/// The Tab long-press action for a session: the pane menu when the session runs
/// plain tmux, otherwise a plain Tab.
public func tabLongPressAction(inTmux: Bool) -> TabLongPressAction {
    inTmux ? .paneMenu : .tab
}
