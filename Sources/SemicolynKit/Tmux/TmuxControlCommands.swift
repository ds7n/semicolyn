// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only

/// The tmux commands the app sends over the control connection (`tmux -C`). Every one
/// names the app's own grouped session (`=<session>:` = that session's current window
/// and active pane), never relying on the control client's own session: the control
/// client attaches to the base session, and a bare command would act on the desktop's
/// window instead of the phone's. Verified against tmux 3.4 (window and pane moves stay
/// in the named session; the base session's current window is untouched).
public extension TmuxAction {
    /// This action as one control-mode command line (no newline) aimed at `session`.
    /// - Precondition: `session` passed `isValidTmuxSessionName`.
    func controlCommand(session: String) -> String {
        precondition(isValidTmuxSessionName(session), "controlCommand: invalid session name")
        let current = "=\(session):"
        switch self {
        case .splitHorizontal: return "split-window -h -t \(current)"
        case .splitVertical:   return "split-window -v -t \(current)"
        case .closePane:       return "kill-pane -t \(current)"
        // The next free index, selected in `session` only.
        case .newWindow:       return "new-window -t \(current)"
        case .zoom:            return "resize-pane -Z -t \(current)"
        case .nextWindow:      return "next-window -t =\(session)"
        case .previousWindow:  return "previous-window -t =\(session)"
        case .cyclePane:       return "select-pane -t \(current).+"
        // Copy mode, five lines per step (tmux's wheel step). Up enters copy mode
        // (`-e`: it leaves again at the bottom) only off the alternate screen, so a
        // full-screen program keeps the swipe; an open copy mode always scrolls. Down
        // only moves inside copy mode.
        case .scrollUp:
            return ##"if-shell -F -t \##(current) "#{?alternate_on,#{pane_in_mode},1}" "copy-mode -e -t \##(current) ; send-keys -X -N 5 -t \##(current) scroll-up""##
        case .scrollDown:
            return ##"if-shell -F -t \##(current) "#{pane_in_mode}" "send-keys -X -N 5 -t \##(current) scroll-down""##
        }
    }
}

/// The control commands for one scroll-gesture step: positive `lines` (finger down) =
/// older history = `scrollUp`; negative = `scrollDown`; zero = none. One command per
/// five-line step, at most two per step as before (same feel as the old binding path).
public func tmuxScrollCommands(lines: Int, session: String) -> [String] {
    guard lines != 0 else { return [] }
    let action: TmuxAction = lines > 0 ? .scrollUp : .scrollDown
    return Array(repeating: action.controlCommand(session: session), count: Int(min(lines.magnitude, 2)))
}

/// Select one pane by id (`%12`). Nil for anything that is not a pane id.
public func tmuxSelectPaneCommand(paneID: String) -> String? {
    isValidTmuxPaneID(paneID) ? "select-pane -t \(paneID)" : nil
}

/// A tmux pane id as `#{pane_id}` prints it: `%` and 1 to 9 digits.
public func isValidTmuxPaneID(_ id: String) -> Bool {
    let scalars = id.unicodeScalars
    guard scalars.first == "%", (2...10).contains(scalars.count) else { return false }
    return scalars.dropFirst().allSatisfy { $0 >= "0" && $0 <= "9" }
}

/// The `list-panes` query for tap-to-pane: every pane of `session`'s current window with
/// its geometry, plus whether the window is zoomed and where the status line is.
public func tmuxPaneLayoutQuery(session: String) -> String {
    precondition(isValidTmuxSessionName(session), "tmuxPaneLayoutQuery: invalid session name")
    return ##"list-panes -t =\##(session): -F "#{pane_id} #{pane_left} #{pane_top} #{pane_width} #{pane_height} #{pane_active} #{window_zoomed_flag} #{status} #{status-position}""##
}

/// One pane's place in its window, in cells from the window's top-left (0-based).
public struct TmuxPaneGeometry: Equatable, Sendable {
    public let id: String
    public let left: Int
    public let top: Int
    public let width: Int
    public let height: Int
    public let active: Bool

    public init(id: String, left: Int, top: Int, width: Int, height: Int, active: Bool) {
        self.id = id
        self.left = left
        self.top = top
        self.width = width
        self.height = height
        self.active = active
    }
}

/// The current window's panes as the app sees them on screen.
public struct TmuxPaneLayout: Equatable, Sendable {
    public let panes: [TmuxPaneGeometry]
    public let zoomed: Bool
    /// Rows the status line takes above the window (0 unless it is at the top).
    public let rowsAbove: Int

    public init(panes: [TmuxPaneGeometry], zoomed: Bool, rowsAbove: Int) {
        self.panes = panes
        self.zoomed = zoomed
        self.rowsAbove = rowsAbove
    }

    /// The pane under a tapped cell (1-based screen `col`/`row`), or nil on a border, the
    /// status line or outside every pane. A zoomed window shows only its active pane (the
    /// others keep reporting their unzoomed places), so the answer is that pane.
    public func pane(atCol col: Int, row: Int) -> TmuxPaneGeometry? {
        if zoomed { return panes.first { $0.active } }
        let x = col - 1
        let y = row - 1 - rowsAbove
        return panes.first { p in
            x >= p.left && x < p.left + p.width && y >= p.top && y < p.top + p.height
        }
    }
}

/// Parses the reply lines of `tmuxPaneLayoutQuery`. Nil when any line is malformed or
/// there are no panes, so a garbled reply never selects a wrong pane.
///
/// `#{status}` is `off`, `on` (one line) or `2` to `5` lines; `#{status-position}` is
/// `top` or `bottom`.
public func parseTmuxPaneLayout(_ lines: [String]) -> TmuxPaneLayout? {
    var panes: [TmuxPaneGeometry] = []
    var zoomed = false
    var rowsAbove = 0
    for line in lines {
        let f = line.split(separator: " ", omittingEmptySubsequences: false).map(String.init)
        guard f.count == 9, isValidTmuxPaneID(f[0]),
              let left = Int(f[1]), let top = Int(f[2]), let width = Int(f[3]), let height = Int(f[4]),
              left >= 0, top >= 0, width > 0, height > 0,
              f[5] == "0" || f[5] == "1", f[6] == "0" || f[6] == "1",
              let statusRows = tmuxStatusRows(f[7]), f[8] == "top" || f[8] == "bottom"
        else { return nil }
        panes.append(TmuxPaneGeometry(id: f[0], left: left, top: top, width: width, height: height,
                                      active: f[5] == "1"))
        zoomed = f[6] == "1"
        rowsAbove = f[8] == "top" ? statusRows : 0
    }
    return panes.isEmpty ? nil : TmuxPaneLayout(panes: panes, zoomed: zoomed, rowsAbove: rowsAbove)
}

/// Rows a `#{status}` value takes: `off` 0, `on` 1, `2`...`5` that many; nil otherwise.
private func tmuxStatusRows(_ value: String) -> Int? {
    switch value {
    case "off": return 0
    case "on": return 1
    default:
        guard let n = Int(value), (2...5).contains(n) else { return nil }
        return n
    }
}
