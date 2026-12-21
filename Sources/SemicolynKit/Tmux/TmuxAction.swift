// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only

/// A plain-tmux gesture action. The app sends it over the tmux control connection as
/// `controlCommand(session:)` (see `TmuxControlCommands.swift`), aimed at the session the
/// app attaches to (shared with any desktop attached to it).
public enum TmuxAction: String, CaseIterable, Sendable {
    case splitHorizontal
    case splitVertical
    case closePane
    case newWindow
    case zoom
    case nextWindow
    case previousWindow
    case cyclePane
    /// Five lines (tmux's own wheel step) toward older history in tmux copy mode, for the
    /// scroll gesture when tmux's `mouse` option is off (tmux ignores wheel bytes then).
    case scrollUp
    /// Five lines back toward the live screen, only while the pane is in copy mode.
    case scrollDown
}
