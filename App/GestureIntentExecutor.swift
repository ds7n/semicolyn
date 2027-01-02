// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import UIKit
import SwiftTerm
import SemicolynKit

/// Performs `GestureIntent`s (spec 2026-10-04) with the app's existing pieces: plain-tmux
/// actions, SwiftTerm selection + scrollback, mouse / arrow / wheel byte encoders, the
/// Select/Copy/Paste/Zoom Pane edit menu and the selection magnifier. Holds the current selection, because
/// SwiftTerm's selection service is internal (unreadable from the App).
@MainActor
final class GestureIntentExecutor: NSObject {
    struct Hooks {
        let plainTmux: () -> PlainTmuxController?
        let mode: () -> InteractionMode
        let altScrollDecision: () -> AltScrollDecision
        let sendBytes: ([UInt8]) -> Void
        /// Move the shell cursor to a VIEWPORT cell (existing arrow-key cursor placement).
        let placeCursor: (_ col: Int, _ viewportRow: Int) -> Void
        let restoreKeyboard: () -> Void
        /// Fetch the image at a path on the host and show it full screen.
        let openImage: (String) -> Void
        /// Show an inline picture's own pixels (PNG) full screen.
        let openPicture: (Data) -> Void
        /// Show the photo picker.
        let insertPhoto: () -> Void
    }

    private weak var terminal: TerminalView?
    private let hooks: Hooks
    private var editMenu: UIEditMenuInteraction?
    /// The magnifier shown while dragging a selection handle; added to the terminal's
    /// superview on first show, removed in `detach()`.
    private lazy var loupe: SelectionLoupeView? = SelectionLoupeView()
    /// The edge cue shown while a window swipe is past the commit distance.
    private lazy var swipeCue: WindowSwipeCueView? = WindowSwipeCueView()
    /// Inclusive selection, absolute rows; nil when none.
    private(set) var selection: GestureSelection?
    /// The long-pressed cell the open menu's Select acts on, and where that menu opened.
    private var menuSelectCell: GestureCell?
    private var menuPoint: GesturePoint?
    /// Set when a new drag starts scrolling; the drag's first scroll emit logs its route
    /// (and the alt-scroll decision when it sends bytes), then clears it.
    var logNextScrollRoute = true

    init(terminal: TerminalView, hooks: Hooks) {
        self.terminal = terminal
        self.hooks = hooks
        super.init()
        let menu = UIEditMenuInteraction(delegate: self)
        terminal.addInteraction(menu)
        editMenu = menu
    }

    func detach() {
        loupe?.removeFromSuperview()
        loupe = nil
        swipeCue?.removeFromSuperview()
        swipeCue = nil
        if let editMenu { terminal?.removeInteraction(editMenu) }
        editMenu = nil
    }

    func perform(_ intents: [GestureIntent]) {
        for intent in intents { perform(intent) }
    }

    private func perform(_ intent: GestureIntent) {
        guard let view = terminal else { return }
        switch intent {
        case .restoreKeyboard:
            hooks.restoreKeyboard()
        case let .tap(cell):
            tap(cell, in: view)
        case let .selectWord(cell, p):
            selectWord(at: cell, in: view)
            presentMenu(at: p, in: view)
        case let .selectLine(row, p):
            selectLine(row: row, at: p, in: view)
        case .clearSelection:
            view.selectNone()
            selection = nil
        case let .showMenu(p):
            presentMenu(at: p, in: view)
        case let .holdMenu(cell, p):
            // System haptic (honors Settings > Sounds & Haptics > System Haptics), as a
            // Messages bubble or Home Screen icon does when its menu opens under the finger.
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            presentMenu(at: p, in: view, selectCell: cell)
        case let .setSelection(start, end, p):
            apply(start: start, end: end, in: view)
            loupe?.show(around: contentPoint(p, in: view), in: view)
        case let .endSelectionDrag(p, showMenu):
            loupe?.hide()
            if showMenu { presentMenu(at: p, in: view) }
        case let .swipeCue(delta):
            // Crossing the commit distance is felt as well as seen; backing off is silent.
            if delta != 0 { UISelectionFeedbackGenerator().selectionChanged() }
            swipeCue?.show(delta: delta, over: view)
        case let .switchWindow(delta):
            // The commit itself: a firmer tick than the cue's, so a switch is never silent.
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            swipeCue?.show(delta: 0, over: view)
            onScreenTmux()?.onSwitchWindow(delta: delta)
            // A different window is drawn; a selection would cover unrelated text.
            view.selectNone()
            selection = nil
        case let .scroll(lines, cell):
            scroll(lines, at: cell, in: view)
        }
    }

    /// The plain-tmux controller only while tmux is ON SCREEN (the one Kit rule,
    /// `GestureScreen(plainTmuxAttached:mode:)`, shared with the gesture context). A detached
    /// or exited tmux (or a Mosh host without tmux) leaves the controller set with the shell
    /// back on its normal screen; tmux sequences there would land at the prompt.
    private func onScreenTmux() -> PlainTmuxController? {
        guard let tmux = hooks.plainTmux(),
              GestureScreen(plainTmuxAttached: true, mode: hooks.mode()) == .plainTmux else { return nil }
        return tmux
    }

    /// True when SwiftTerm's viewport is at the live bottom (not scrolled back into history).
    /// `canScroll` is false on the alternate screen or with no scrollback (always live);
    /// otherwise `scrollPosition` is 1 exactly when `yDisp` reached the bottom.
    private func isAtLiveBottom(_ view: TerminalView) -> Bool {
        !view.canScroll || view.scrollPosition >= 1
    }

    // MARK: VoiceOver actions

    /// The VoiceOver custom actions available now (Kit rules, same state as the edit menu).
    /// `hasPasteableContent` only detects types, so asking never triggers iOS's paste prompt.
    func accessibilityActions() -> [TerminalAccessibilityAction] {
        guard let view = terminal else { return [] }
        return terminalAccessibilityActions(
            hasSelection: view.hasActiveSelection,
            canPaste: UIPasteboard.general.hasPasteableContent,
            tmuxOnScreen: onScreenTmux() != nil,
            localScrollback: hooks.mode() == .localScroll)
    }

    /// Runs one VoiceOver action through the same paths as the gesture or menu it stands in
    /// for. False when it had nothing to act on (an empty selection or clipboard, or tmux
    /// went away between listing and running); the caller announces which.
    func performAccessibility(_ action: TerminalAccessibilityAction) -> Bool {
        guard let view = terminal else { return false }
        DebugLog.shared.log(.gesture, "gesture:accessibility action=\(action)")
        switch action {
        case .copy:
            guard let pane = view as? PaneTerminalView, pane.performCopy() else { return false }
            selection = nil
        case .selectAll:
            selectAll(in: view, presentingMenu: false)
        case .selectLine:
            selectCursorRow(in: view)
        case .selectScreen:
            let r = accessibilityScreenSelection(topRow: view.topVisibleRow, rows: view.gridSize.rows,
                                                 cols: view.gridSize.cols)
            apply(start: r.start, end: r.end, in: view)
        case .paste:
            // The gated path (sanitizing, bracketed paste, the predictor's paste gate).
            guard let pane = view as? PaneTerminalView, pane.performPaste() else { return false }
            selection = nil
        case .insertPhoto:
            hooks.insertPhoto()
        case .nextWindow, .previousWindow:
            guard let tmux = onScreenTmux() else { return false }
            tmux.onSwitchWindow(delta: action == .nextWindow ? 1 : -1)
            view.selectNone()   // a different window is drawn
            selection = nil
        case .zoomPane:
            guard let tmux = onScreenTmux() else { return false }
            tmux.onZoomPane()
            view.selectNone()
            selection = nil
        case .scrollUp, .scrollDown:
            accessibilityScroll(older: action == .scrollUp, in: view)
        }
        return true
    }

    /// Select line: the cursor's row (under tmux, the part inside the cursor's pane). No menu.
    private func selectCursorRow(in view: TerminalView) {
        let grid = view.gridSize
        let cols = max(grid.cols, 1)
        let cursor = view.cursorCell
        let viewportRow = min(max(0, cursor.row), max(grid.rows - 1, 0))
        let bounds = accessibilityLineSelection(cells: view.viewportCellTexts(row: viewportRow) ?? [],
                                                cursorCol: cursor.col, cols: cols,
                                                tmuxOnScreen: onScreenTmux() != nil)
        let row = view.topVisibleRow + viewportRow
        apply(start: GestureCell(col: bounds.start, row: row), end: GestureCell(col: bounds.end, row: row), in: view)
    }

    /// Scroll up / down by about half a screen, on the route and at the cell Kit
    /// `accessibilityScrollPlan` picks (the cursor cell, so the wheel lands in the active pane).
    private func accessibilityScroll(older: Bool, in view: TerminalView) {
        let grid = view.gridSize
        if hooks.mode() == .localScroll {
            let half = max(1, grid.rows / 2)
            if older { view.scrollUp(lines: half) } else { view.scrollDown(lines: half) }
            return
        }
        let cursor = view.cursorCell
        let decision = hooks.altScrollDecision()
        let tmux = onScreenTmux()
        let plan = accessibilityScrollPlan(tmuxOnScreen: tmux != nil,
                                           mouseReporting: view.inputModes.mouseReporting,
                                           keys: decision.keys, rows: grid.rows, cols: grid.cols,
                                           cursorCol: cursor.col, cursorRow: cursor.row)
        DebugLog.shared.log(.gesture, "gesture:accessibility scroll older=\(older) route=\(plan.route) steps=\(plan.steps) \(decision.logLine)")
        switch plan.route {
        case .tmuxBinding:
            tmux?.onScroll(lines: older ? plan.steps : -plan.steps)
        case .wheel:
            let run = ArrowRun(direction: older ? .up : .down, count: plan.steps)
            hooks.sendBytes(encodeWheelRun(run, col: plan.col, row: plan.row))
        case .arrows:
            let run = ArrowRun(direction: older ? .up : .down, count: plan.steps)
            hooks.sendBytes(encodeArrowRun(run, applicationCursorKeys: view.inputModes.applicationCursor))
        }
    }

    // MARK: tap

    /// An image file's path or an inline picture (except on the shell's own input line, where
    /// a tap moves the cursor): open it. tmux on screen: select the pane under the tap. Raw `localScroll`: place the cursor, only at the
    /// live bottom (the cursor is relative to the live screen while `viewportRow` is relative
    /// to the scrolled-back viewport, so scrolled back N lines the arrows would overshoot by
    /// N). Raw app with the mouse on: SGR click. Coordinates are clamped to the CURRENT grid
    /// (the engine clamped against the touch-down snapshot, which output may have moved since).
    private func tap(_ cell: GestureCell, in view: TerminalView) {
        let grid = view.gridSize
        let mouseOn = view.inputModes.mouseReporting
        let col = min(max(0, cell.col), max(grid.cols - 1, 0))
        let viewportRow = min(max(0, cell.row - view.topVisibleRow), max(grid.rows - 1, 0))
        let onInputLine = hooks.mode() == .localScroll && isAtLiveBottom(view) && viewportRow == view.cursorCell.row
        if !onInputLine {
            let cells = view.viewportCellTexts()
            if let path = imagePath(in: cells, col: col, row: viewportRow)
                ?? imagePath(besidePictureIn: cells, col: col, row: viewportRow) {
                DebugLog.shared.log(.gesture, "gesture:tap route=openImage col=\(col) row=\(viewportRow)")
                hooks.openImage(path)
                return
            }
            // An inline picture with no file path near it: what was sent is all there is.
            if viewportRow < cells.count, col < cells[viewportRow].count, isPictureCell(cells[viewportRow][col]),
               let png = view.inlinePicturePNG(col: col, viewportRow: viewportRow) {
                DebugLog.shared.log(.gesture, "gesture:tap route=openPicture col=\(col) row=\(viewportRow)")
                hooks.openPicture(png)
                return
            }
        }
        if let tmux = onScreenTmux() {
            tmux.onTapPane(col: col + 1, row: viewportRow + 1)
            return
        }
        if hooks.mode() == .localScroll {
            let live = isAtLiveBottom(view)
            DebugLog.shared.log(.gesture, "gesture:tap route=placeCursor live=\(live) col=\(col) row=\(viewportRow)"
                + (live ? "" : " -> skip reason=scrolledBack"))
            if live { hooks.placeCursor(col, viewportRow) }
        } else if mouseOn {
            hooks.sendBytes(sgrMouseClick(col: col + 1, row: viewportRow + 1))
        }
    }

    // MARK: scroll

    /// Positive `lines` = finger moved down = older content. The normal screen
    /// (`localScroll`, including plain tmux detached back to the shell) scrolls SwiftTerm's
    /// scrollback. tmux on screen with its `mouse` option off (no mouse reporting) drives
    /// tmux copy mode through control-channel scroll commands (`usesTmuxScrollBinding`), since
    /// tmux ignores wheel bytes then. Everything else (tmux mouse on, alt-screen apps, app
    /// mouse) sends wheel / arrow bytes.
    private func scroll(_ lines: Int, at cell: GestureCell, in view: TerminalView) {
        guard lines != 0 else { return }
        if hooks.mode() == .localScroll {
            if logNextScrollRoute {
                logNextScrollRoute = false
                DebugLog.shared.log(.gesture, "gesture:scroll route=scrollback reason=localScroll")
            }
            if lines > 0 { view.scrollUp(lines: lines) } else { view.scrollDown(lines: -lines) }
            return
        }
        let decision = hooks.altScrollDecision()
        if let tmux = onScreenTmux(),
           usesTmuxScrollBinding(tmuxOnScreen: true, mouseReporting: view.inputModes.mouseReporting,
                                 keys: decision.keys) {
            if logNextScrollRoute {
                logNextScrollRoute = false
                DebugLog.shared.log(.gesture, "gesture:scroll route=tmuxCopyMode reason=tmuxMouseOff \(decision.logLine)")
            }
            tmux.onScroll(lines: lines)
            return
        }
        let grid = view.gridSize
        let appCursor = view.inputModes.applicationCursor
        let col = min(max(1, cell.col + 1), max(grid.cols, 1))
        let row = min(max(1, cell.row - view.topVisibleRow + 1), max(grid.rows, 1))
        if logNextScrollRoute {
            logNextScrollRoute = false
            DebugLog.shared.log(.gesture, "gesture:scroll route=bytes imode=\(hooks.mode()) appCursor=\(appCursor) \(decision.logLine)")
        }
        let keys = decision.keys
        for run in arrowEvents(cols: 0, rows: -lines) {   // finger down -> up runs (older)
            let bytes: [UInt8]
            switch keys {
            case .wheel:  bytes = encodeWheelRun(run, col: col, row: row)
            case .arrows: bytes = encodeArrowRun(run, applicationCursorKeys: appCursor)
            }
            if !bytes.isEmpty { hooks.sendBytes(bytes) }
        }
    }

    // MARK: selection

    /// Inclusive cells; SwiftTerm's `setSelectionRange` end column is EXCLUSIVE, hence +1.
    private func apply(start: GestureCell, end: GestureCell, in view: TerminalView) {
        view.setSelectionRange(start: Position(col: start.col, row: start.row),
                               end: Position(col: end.col + 1, row: end.row))
        selection = GestureSelection(start: start, end: end)
    }

    /// Triple tap: the whole row, or under tmux the part of it inside the tapped pane
    /// (`paneRowBounds`, from the local buffer: tmux's vertical border glyph on each side).
    private func selectLine(row: Int, at p: GesturePoint, in view: TerminalView) {
        let cols = max(view.gridSize.cols, 1)
        var start = 0, end = cols - 1
        if onScreenTmux() != nil, let cells = view.viewportCellTexts(row: row - view.topVisibleRow) {
            let touched = min(max(0, Int(p.x / cellWidth(of: view))), cols - 1)
            let b = paneRowBounds(cells: cells, col: touched)
            start = b.start
            end = min(b.end, cols - 1)
        }
        apply(start: GestureCell(col: start, row: row), end: GestureCell(col: end, row: row), in: view)
        presentMenu(at: p, in: view)
    }

    /// One cell's width in points, measured as the gesture context does (the terminal font's
    /// "W" advance snapped to the pixel grid), falling back to the grid's average.
    private func cellWidth(of view: TerminalView) -> Double {
        let scale = UIScreen.main.scale
        let advance = ("W" as NSString).size(withAttributes: [.font: view.font]).width
        if advance > 0 { return Double(max(1, (advance * scale).rounded() / scale)) }
        return Double(view.bounds.width) / Double(max(view.gridSize.cols, 1))
    }

    /// Select All (raw shell only): the whole buffer, scrollback included. SwiftTerm's own
    /// `selectAll` makes the selection; the recorded extents (last row from the scroll
    /// content height) only drive handle hit-testing and "tap inside the selection".
    private func selectAll(in view: TerminalView, presentingMenu: Bool = true) {
        let cols = max(view.gridSize.cols, 1)
        let rows = max(view.gridSize.rows, 1)
        let cellH = view.caretFrame.height
        let total = cellH > 0 ? Int((view.contentSize.height / cellH).rounded()) : view.topVisibleRow + rows
        let last = max(total, view.topVisibleRow + rows) - 1
        view.selectAll()
        selection = GestureSelection(start: GestureCell(col: 0, row: 0), end: GestureCell(col: cols - 1, row: last))
        if presentingMenu, let point = menuPoint { presentMenu(at: point, in: view) }
    }

    /// Selects the sub-word under `cell` (absolute row), as a double-tap does.
    private func selectWord(at cell: GestureCell, in view: TerminalView) {
        let viewportRow = cell.row - view.topVisibleRow
        let (start, end) = subWordBounds(col: cell.col, viewportRow: viewportRow, in: view)
        apply(start: GestureCell(col: start, row: cell.row), end: GestureCell(col: end, row: cell.row), in: view)
    }

    /// Sub-word bounds on a VIEWPORT row.
    private func subWordBounds(col: Int, viewportRow: Int, in view: TerminalView) -> (Int, Int) {
        let cols = max(view.gridSize.cols, 1)
        let cells = view.viewportCellTexts(row: viewportRow) ?? []
        func classOf(_ c: Int) -> CharClass {
            guard c >= 0, c < cols, c < cells.count else { return .space }
            return selectionCharClass(ofCellText: cells[c])
        }
        let r = SemicolynKit.subWordBounds(cols: cols, col: col, classOf: classOf)
        return (r.start, r.end)
    }

    // MARK: menu

    /// Viewport point -> the terminal's CONTENT space (it is a `UIScrollView`), the space
    /// `UIEditMenuConfiguration.sourcePoint` and `SelectionLoupeView.show` expect.
    private func contentPoint(_ p: GesturePoint, in view: TerminalView) -> CGPoint {
        CGPoint(x: CGFloat(p.x) + view.contentOffset.x, y: CGFloat(p.y) + view.contentOffset.y)
    }

    /// `selectCell`: the long-pressed cell, offered as the menu's Select (nil for menus that
    /// already follow a selection).
    private func presentMenu(at p: GesturePoint, in view: TerminalView, selectCell: GestureCell? = nil) {
        menuSelectCell = selectCell
        menuPoint = p
        let config = UIEditMenuConfiguration(identifier: nil, sourcePoint: contentPoint(p, in: view))
        editMenu?.presentEditMenu(with: config)
    }
}

// MARK: UIEditMenuInteractionDelegate

extension GestureIntentExecutor: @preconcurrency UIEditMenuInteractionDelegate {
    func editMenuInteraction(_ interaction: UIEditMenuInteraction,
                             menuFor configuration: UIEditMenuConfiguration,
                             suggestedActions: [UIMenuElement]) -> UIMenu? {
        guard let view = terminal else { return UIMenu(children: suggestedActions) }
        var items: [UIMenuElement] = []
        // The system's Paste, not a custom action: a `paste:` command sent through the
        // responder chain reads the clipboard without iOS's "Allow Paste" prompt, which a
        // custom action reading `UIPasteboard` triggers. It lands in
        // `PaneTerminalView.paste(_:)`, which sanitizes, brackets when the program asked
        // for it, and clears the selection. (`hasPasteableContent` only detects types, so it
        // never prompts.)
        let entries = terminalMenuItems(
            hasSelection: view.hasActiveSelection,
            canSelectWord: menuSelectCell != nil && menuPoint != nil,
            canPaste: UIPasteboard.general.hasPasteableContent,
            tmuxOnScreen: onScreenTmux() != nil,
            localScrollback: hooks.mode() == .localScroll)
        for entry in entries {
            switch entry {
            case .copy:
                items.append(UIAction(title: entry.title) { [weak view] _ in view?.copy(nil) })
            case .select:
                // iOS text views offer Select on a long press; it then reopens with Copy.
                guard let cell = menuSelectCell, let point = menuPoint else { continue }
                items.append(UIAction(title: entry.title) { [weak self] _ in
                    guard let self, let view = self.terminal else { return }
                    self.selectWord(at: cell, in: view)
                    self.presentMenu(at: point, in: view)
                })
            case .selectAll:
                items.append(UIAction(title: entry.title) { [weak self] _ in
                    guard let self, let view = self.terminal else { return }
                    self.selectAll(in: view)
                })
            case .paste:
                items.append(Self.systemPaste(in: suggestedActions)
                    ?? UICommand(title: entry.title, action: #selector(UIResponderStandardEditActions.paste(_:))))
            case .insertPhoto:
                items.append(UIAction(title: entry.title) { [weak self] _ in self?.hooks.insertPhoto() })
            case .zoomPane:
                // Custom command after the system ones (HIG). Acts on tmux's active pane.
                items.append(UIAction(title: entry.title) { [weak self] _ in
                    guard let self else { return }
                    self.onScreenTmux()?.onZoomPane()
                    // Zooming redraws the pane, so a selection would cover different text.
                    self.terminal?.selectNone()
                    self.selection = nil
                })
            }
        }
        return UIMenu(children: items.isEmpty ? suggestedActions : items)
    }

    /// The system-built Paste command in the suggested actions (they nest in submenus such
    /// as `.standardEdit`), or nil when UIKit did not offer one.
    private static func systemPaste(in elements: [UIMenuElement]) -> UIMenuElement? {
        for element in elements {
            if let command = element as? UICommand,
               command.action == #selector(UIResponderStandardEditActions.paste(_:)) {
                return command
            }
            if let menu = element as? UIMenu, let found = systemPaste(in: menu.children) {
                return found
            }
        }
        return nil
    }
}
