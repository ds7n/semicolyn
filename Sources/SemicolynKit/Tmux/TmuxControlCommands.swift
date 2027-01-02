// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only

/// The tmux commands the app sends over the control connection (`tmux -C`). Every one
/// names the session the app attaches to (`=<session>:` = that session's current window
/// and active pane, matched exactly), never relying on the control client's own idea of
/// the current session. The app and a desktop share that session, so a window or pane
/// move shows on both.
public extension TmuxAction {
    /// This action as one control-mode command line (no newline) aimed at `session`, or
    /// nil when `session` is not safe to interpolate (`isValidTmuxSessionName`), so a bad
    /// name is refused, never trapped on.
    func controlCommand(session: String) -> String? {
        guard isValidTmuxSessionName(session) else { return nil }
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
/// None for a `session` that `controlCommand(session:)` refuses.
public func tmuxScrollCommands(lines: Int, session: String) -> [String] {
    let action: TmuxAction = lines > 0 ? .scrollUp : .scrollDown
    guard lines != 0, let command = action.controlCommand(session: session) else { return [] }
    return Array(repeating: command, count: Int(min(lines.magnitude, 2)))
}

/// Select one pane by id (`%12`). Nil for anything that is not a pane id.
public func tmuxSelectPaneCommand(paneID: String) -> String? {
    isValidTmuxPaneID(paneID) ? "select-pane -t \(paneID)" : nil
}

/// Tells the program in a pane that the terminal lost and regained focus, upon which Claude
/// Code sends its inline pictures again. Typed into the pane itself: a focus event sent by
/// this app's own client is swallowed while any other client of the session has focus, and
/// the hidden picture client counts as one. Does nothing for a pane in copy mode or one
/// whose program is a shell, which could take the bytes for typing. Nil for anything that
/// is not a pane id.
public func tmuxResendPicturesCommand(paneID: String) -> String? {
    guard isValidTmuxPaneID(paneID) else { return nil }
    let shells = "^-?(sh|ash|bash|dash|ksh|mksh|zsh|csh|tcsh|fish|nu|elvish|xonsh|pwsh)$"
    return "if-shell -F -t \(paneID) "
        + "'#{?#{||:#{pane_in_mode},#{m/r:\(shells),#{pane_current_command}}},0,1}' "
        + "'send-keys -t \(paneID) -H 1b 5b 4f 1b 5b 49'"
}

/// The panes that show inline pictures on screen (`viewportCellTexts` rows), in order.
public func tmuxPanesShowingPictures(_ rows: [[String]], layout: TmuxPaneLayout) -> [String] {
    var ids: [String] = []
    for (r, row) in rows.enumerated() {
        for (c, cell) in row.enumerated() where isPictureCell(cell) {
            guard let pane = layout.pane(atCol: c + 1, row: r + 1), !ids.contains(pane.id) else { continue }
            ids.append(pane.id)
        }
    }
    return ids
}

/// A tmux pane id as `#{pane_id}` prints it: `%` and 1 to 9 digits.
public func isValidTmuxPaneID(_ id: String) -> Bool {
    let scalars = id.unicodeScalars
    guard scalars.first == "%", (2...10).contains(scalars.count) else { return false }
    return scalars.dropFirst().allSatisfy { $0 >= "0" && $0 <= "9" }
}

/// The `list-panes` query for tap-to-pane: every pane of `session`'s current window with
/// its geometry, plus whether the window is zoomed and where the status line is. Nil
/// when `session` is not safe to interpolate (`isValidTmuxSessionName`).
public func tmuxPaneLayoutQuery(session: String) -> String? {
    guard isValidTmuxSessionName(session) else { return nil }
    return ##"list-panes -t =\##(session): -F "#{pane_id} #{pane_left} #{pane_top} #{pane_width} #{pane_height} #{pane_active} #{window_zoomed_flag} #{status} #{status-position}""##
}

/// The largest window tmux allows, in cells per side (tmux's `WINDOW_MAXIMUM`). No pane
/// offset or size in a `tmuxPaneLayoutQuery` reply can exceed it, so a larger value is a
/// malformed reply, and capping there keeps the hit test's arithmetic far from overflow.
public let maxTmuxWindowCells = 10_000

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
    /// Overflow-safe for any values (it never forms `left + width`), so neither a reply
    /// nor a caller can make it trap.
    public func pane(atCol col: Int, row: Int) -> TmuxPaneGeometry? {
        if zoomed { return panes.first { $0.active } }
        let (x, xOverflow) = col.subtractingReportingOverflow(1)
        let (screenY, rowOverflow) = row.subtractingReportingOverflow(1)
        let (y, yOverflow) = screenY.subtractingReportingOverflow(rowsAbove)
        guard !xOverflow, !rowOverflow, !yOverflow else { return nil }
        return panes.first { p in
            Self.span(from: p.left, length: p.width, contains: x)
                && Self.span(from: p.top, length: p.height, contains: y)
        }
    }

    /// Whether `value` is in `start ..< start + length`, compared as an offset from
    /// `start` so the end is never computed (an offset too large for `Int` is past it).
    private static func span(from start: Int, length: Int, contains value: Int) -> Bool {
        guard value >= start else { return false }
        let (offset, overflow) = value.subtractingReportingOverflow(start)
        return !overflow && offset < length
    }
}

/// Parses the reply lines of `tmuxPaneLayoutQuery`. Nil when any line is malformed or
/// there are no panes, so a garbled reply never selects a wrong pane.
///
/// Offsets are `0...maxTmuxWindowCells` and sizes `1...maxTmuxWindowCells`; anything
/// larger is malformed. `#{status}` is `off`, `on` (one line) or `2` to `5` lines;
/// `#{status-position}` is `top` or `bottom`.
public func parseTmuxPaneLayout(_ lines: [String]) -> TmuxPaneLayout? {
    let offsets = 0...maxTmuxWindowCells
    let sizes = 1...maxTmuxWindowCells
    var panes: [TmuxPaneGeometry] = []
    var zoomed = false
    var rowsAbove = 0
    for line in lines {
        let f = line.split(separator: " ", omittingEmptySubsequences: false).map(String.init)
        guard f.count == 9, isValidTmuxPaneID(f[0]),
              let left = Int(f[1]), let top = Int(f[2]), let width = Int(f[3]), let height = Int(f[4]),
              offsets.contains(left), offsets.contains(top), sizes.contains(width), sizes.contains(height),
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
