// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import SemicolynKit

/// Turns gestures on a plain-tmux session (NO `-CC`; tmux draws every pane into the one
/// terminal) into tmux commands on the control connection (`TmuxControlChannel`): each
/// gesture is one `TmuxControlRequest` aimed at the app's own session. Nothing is typed
/// into the terminal and nothing is installed on the tmux server.
@MainActor
final class PlainTmuxController {
    private let sessionName: String
    /// Hands a gesture's commands to the control connection (run now, or held while it
    /// reconnects).
    private let perform: (TmuxControlRequest) -> Void

    /// - Parameters:
    ///   - sessionName: validated by the caller (`isValidTmuxSessionName`) before the
    ///     launch command is ever sent; stored as-is.
    ///   - perform: the control connection's entry point.
    init(sessionName: String, perform: @escaping (TmuxControlRequest) -> Void) {
        self.sessionName = sessionName
        self.perform = perform
    }

    /// The launch command for a session. Static, so usable before a controller exists
    /// (`ConnectionViewModel` sends the launch before the `TerminalView` mounts). Single
    /// source of truth is the Kit builder. `mobileID` names the app's own session
    /// (`<name>-mobile-<id>`), so the control connection can address it.
    static func launchCommand(sessionName: String, restoreWindow: String?, mobileID: String?) -> String {
        plainTmuxLaunchCommand(sessionName: sessionName, restoreWindow: restoreWindow, mobileID: mobileID)
    }

    // MARK: - Gesture entry points

    /// Single routing chokepoint for the fixed actions. A session name the Kit builder
    /// refuses yields no command (the channel only holds valid app session names).
    private func run(_ action: TmuxAction) {
        perform(TmuxControlRequest(label: "\(action)") { [action] session in
            action.controlCommand(session: session).map { [$0] } ?? []
        })
    }

    /// Edit menu "Zoom Pane": toggle zoom on the active pane.
    func onZoomPane() {
        run(.zoom)
    }

    /// Select the pane under a tapped cell (`col`/`row` 1-based, clamped by the caller):
    /// ask tmux for the window's pane layout, hit-test it, and select the pane found. A
    /// tap on a border, the status line, or a pane that is already active does nothing.
    func onTapPane(col: Int, row: Int) {
        var request = TmuxControlRequest(label: "tapPane") { session in
            tmuxPaneLayoutQuery(session: session).map { [$0] } ?? []
        }
        request.reply = { [weak self] reply in
            self?.selectPane(at: col, row: row, layoutReply: reply)
        }
        perform(request)
    }

    private func selectPane(at col: Int, row: Int, layoutReply: TmuxControlReply) {
        guard !layoutReply.isError, let layout = parseTmuxPaneLayout(layoutReply.lines) else {
            DebugLog.shared.log(.tmux, "plainTmux:tapPane col=\(col) row=\(row) -> skip reason=layoutUnreadable error=\(layoutReply.isError)")
            return
        }
        guard let pane = layout.pane(atCol: col, row: row) else {
            DebugLog.shared.log(.tmux, "plainTmux:tapPane col=\(col) row=\(row) -> skip reason=noPane panes=\(layout.panes.count)")
            return
        }
        guard !pane.active, let command = tmuxSelectPaneCommand(paneID: pane.id) else {
            DebugLog.shared.log(.tmux, "plainTmux:tapPane col=\(col) row=\(row) -> skip reason=alreadyActive")
            return
        }
        DebugLog.shared.log(.tmux, "plainTmux:tapPane col=\(col) row=\(row) -> select panes=\(layout.panes.count)")
        perform(TmuxControlRequest(label: "selectPane") { _ in [command] })
    }

    /// Drive a pane/window action from the dpad long-press menu on the ACTIVE pane.
    func onWindowAction(_ action: WindowMenuAction) {
        let tmuxAction: TmuxAction
        switch action {
        case .splitHorizontal: tmuxAction = .splitHorizontal
        case .splitVertical:   tmuxAction = .splitVertical
        case .closePane:       tmuxAction = .closePane
        case .newWindow:       tmuxAction = .newWindow
        case .zoom:            tmuxAction = .zoom
        case .nextWindow:      tmuxAction = .nextWindow
        case .previousWindow:  tmuxAction = .previousWindow
        }
        run(tmuxAction)
    }

    /// A hardware-keyboard window/pane shortcut (`⌘T`, `⇧⌘]`, `⌘D`, ...), already mapped
    /// to its action by `keyboardTmuxAction`.
    func onKeyboardShortcut(_ action: TmuxAction) {
        run(action)
    }

    /// Scroll-gesture step with tmux's `mouse` option off: copy-mode scroll commands
    /// (`tmuxScrollCommands`, at most two per step). Not logged per step; the gesture
    /// executor logs the route once per drag.
    func onScroll(lines: Int) {
        guard lines != 0 else { return }
        perform(TmuxControlRequest(label: "scroll") { session in
            tmuxScrollCommands(lines: lines, session: session)
        })
    }

    /// Finger-drag / edge-swipe window switch (relative: next/previous window).
    func onSwitchWindow(delta: Int) {
        run(delta >= 0 ? .nextWindow : .previousWindow)
    }
}
