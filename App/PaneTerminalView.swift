// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import UIKit
import SwiftTerm
import SemicolynKit

/// SwiftTerm delivers `bufferActivated` / `mouseModeChanged` (the alt-screen and
/// mouse-mode transition events) to the `TerminalView` INSTANCE via the emulator
/// `TerminalDelegate`, NOT to the app's `TerminalViewDelegate`. `TerminalView`
/// declares them `open` for exactly this: subclass and override. We `super`-call
/// first (preserve SwiftTerm's own scroller / mouse-pan-gesture side effects), then
/// hand the terminal's input modes to `onModeRelevantChange`, which each mount wires to
/// its `PaneModeTracker.recompute(modes:)`.

/// Which mode-relevant SwiftTerm event fired: `bufferActivated` (a real alternate-screen
/// `?1049` transition) or `mouseModeChanged` (the mount also uses this one as tmux's
/// "attached" signal for the connecting overlay).
enum ModeRelevantEvent { case bufferChanged, mouseChanged }

final class PaneTerminalView: TerminalView {
    /// Set by the mount right after construction. Called on the main thread after every
    /// alt-screen or mouse-mode transition, with the modes captured at the transition.
    var onModeRelevantChange: ((ModeRelevantEvent, TerminalInputModes) -> Void)?

    /// Full geometry on EVERY layout for the single terminal view (`TerminalScreen`). A tmux
    /// window switch doesn't change SwiftTerm's grid, so `sizeChanged` never fires for it;
    /// logging here captures the terminal's placement continuously. `geo:pane` = this view;
    /// correlate with the surrounding `transport=` and `geo:layout` lines.
    override func layoutSubviews() {
        super.layoutSubviews()
        guard DebugLog.shared.isEnabled(.geometry) else { return }
        let f = frame, co = contentOffset, cs = contentSize
        let ci = contentInset, ai = adjustedContentInset
        let grid = gridSize
        let sv = superview
        DebugLog.shared.log(.geometry,
            "geo:pane frame=\(Int(f.minX)),\(Int(f.minY)),\(Int(f.width))x\(Int(f.height)) "
            + "vbounds=\(Int(bounds.width))x\(Int(bounds.height)) super=\(sv.map { String(describing: type(of: $0)) } ?? "nil")"
            + "(\(sv.map { "\(Int($0.bounds.width))x\(Int($0.bounds.height))" } ?? "-")) "
            + "grid=\(grid.cols)x\(grid.rows) \(geometryDebugFields) "
            + "contentSize=\(Int(cs.width))x\(Int(cs.height)) offset=\(Int(co.x)),\(Int(co.y)) "
            + "inset=(t\(Int(ci.top)),b\(Int(ci.bottom))) adjInset=(t\(Int(ai.top)),b\(Int(ai.bottom))) "
            + "fr=\(isFirstResponder) clip=\(clipsToBounds) "
            + "accH=\(String(format: "%.0f", (inputAccessoryView as? KeybarInputAccessory)?.intrinsicContentSize.height ?? -1)) "
            + "accFrameH=\(inputAccessoryView.map { Int($0.frame.height) } ?? -1)")
    }

    /// Issue 3 diagnosis (device 2026-08-06): scrolling was dead on one raw transport path
    /// but worked on raw SSH. The mount-time recognizer observer showed ZERO gr-observe on
    /// a swipe there, so the native scroll pan never began, the touch is swallowed before any
    /// observed recognizer sees it, and SwiftTerm's LAZILY-created selection/mouse pans are
    /// not observed (they don't exist at mount). Log the FULL live recognizer roster and the
    /// scroll-relevant state at the instant a touch lands, so a device swipe names exactly
    /// which recognizers are present and enabled (incl. lazy pans) and whether native scroll
    /// is even eligible. Diagnostic only: calls super, changes no behavior; gated on .gesture.
    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesBegan(touches, with: event)
        guard DebugLog.shared.isEnabled(.gesture) else { return }
        let grs = gestureRecognizers ?? []
        let roster = grs.map { gr -> String in
            let kind = gr === panGestureRecognizer ? "nativePan"
                : (gr is UIPanGestureRecognizer ? "pan(\(type(of: gr)))" : "\(type(of: gr))")
            return "\(kind):en=\(gr.isEnabled ? 1 : 0)/st=\(gr.state.rawValue)"
        }.joined(separator: " ")
        DebugLog.shared.log(.gesture,
            "touch:begin n=\(touches.count) scrollEnabled=\(isScrollEnabled) delaysContent=\(delaysContentTouches) "
            + "fr=\(isFirstResponder) panEnabled=\(panGestureRecognizer.isEnabled) "
            + "contentSize=\(Int(contentSize.height)) frameH=\(Int(frame.height)) grCount=\(grs.count) [\(roster)]")
    }

    // SwiftTerm 2 calls these `nonisolated`, possibly off the main thread, with the
    // terminal lock held: read the modes from `source` here (snapshot APIs would
    // deadlock), then deliver on the main thread.
    nonisolated override func bufferActivated(source: Terminal) {
        super.bufferActivated(source: source)
        deliverModeChange(.bufferChanged, source.inputModes)
    }
    nonisolated override func mouseModeChanged(source: Terminal) {
        super.mouseModeChanged(source: source)
        deliverModeChange(.mouseChanged, source.inputModes)
    }

    private nonisolated func deliverModeChange(_ event: ModeRelevantEvent, _ modes: TerminalInputModes) {
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated { self?.onModeRelevantChange?(event, modes) }
        }
    }

    // MARK: Native text-interaction suppression
    //
    // `TerminalView` conforms to `UITextInput` (+ `UIKeyInput`) and becomes first
    // responder for keyboard input. On iOS 13+, UIKit installs its own text-interaction
    // gesture stack (loupe, selection drag, grab handles) on such a view, recognizers
    // owned by UIKit, not by SwiftTerm and not by us. That stack grabbed the single-finger
    // drag and drew a SYSTEM-tinted selection (a DIFFERENT color than SwiftTerm's own
    // double/triple-tap selection, device report, build 43) while the terminal's inherited
    // `UIScrollView` pan never even began (zero `gr:scrollPan began` logs).
    //
    // Primary fix: `editingInteractionConfiguration = .none`, the documented public
    // `UIResponder` opt-out (iOS 13+) for system editing/selection interaction gestures on
    // a view whose own gestures collide with them.
    override var editingInteractionConfiguration: UIEditingInteractionConfiguration {
        .none
    }

    /// Delivers pasted bytes to the connection (set by the mount). The connection drives the
    /// predictor's paste gate (pasted text is never learned) for bytes sent this way, which
    /// does not depend on the bytes carrying bracketed-paste markers.
    var onPaste: (([UInt8]) -> Void)?
    /// Uploads a pasted image (set by the mount); its path on the host is pasted once it is there.
    var onPasteImage: ((Data) -> Void)?

    // SwiftTerm's own `paste:` (reachable from the system Paste command) sends the clipboard
    // unfiltered, so an embedded `ESC[201~` could end the paste early (security audit H2).
    // Send it through the same sanitizing path as the edit menu and ⌘V. Markers go out only
    // while the program has bracketed paste (mode 2004) on; otherwise the text is sent bare,
    // with line endings as CR, so a password prompt or a plain shell gets exactly the text.
    override func paste(_ sender: Any?) {
        performPaste()
    }

    /// Pastes the clipboard's text through the sanitizing path, or uploads its image when it
    /// holds no text. False when there was nothing to paste (or no handler).
    @discardableResult
    func performPaste() -> Bool {
        guard let text = UIPasteboard.general.string, !text.isEmpty else {
            guard let onPasteImage, let image = UIPasteboard.general.imageData else { return false }
            onPasteImage(image)
            selectNone()
            return true
        }
        let bytes = SemicolynKit.bracketedPasteBytes(text, bracketed: bracketedPasteModeOn)
        // Fail closed: an ungated send would let the predictor learn the pasted text, so with
        // no handler the paste is dropped (and logged), never sent around the gate.
        guard let onPaste else {
            DebugLog.shared.log(.input, "paste:dropped reason=noHandler bytes=\(bytes.count)")
            return false
        }
        // The old path (`send`) snapped a scrolled-back view to the prompt; keep that.
        scrollToLiveBottom()
        onPaste(bytes)
        selectNone()
        return true
    }

    // SwiftTerm's own `copy:` (the edit menu's Copy and ⌘C) writes the plain clipboard,
    // which Universal Clipboard sends to the user's other devices. Copy through the
    // privacy settings instead (privacy audit P-M4).
    override func copy(_ sender: Any?) {
        performCopy()
    }

    /// Copies the selection through the privacy settings. False when nothing was selected.
    @discardableResult
    func performCopy() -> Bool {
        guard let text = getSelection(), !text.isEmpty else { return false }
        copyToClipboard(text, source: .app)
        selectNone()
        return true
    }

    // MARK: VoiceOver
    //
    // Every action beyond reading the text is a touch gesture for a sighted user. For
    // VoiceOver they are custom actions (Kit `terminalAccessibilityActions` decides which
    // exist in the current state), and a double-tap only brings the keyboard back instead of
    // also running the tap's cursor or pane side effects. Sighted gestures are unchanged.

    /// The actions on offer right now (set by the mount; asked each time VoiceOver looks).
    var accessibilityActionsProvider: (() -> [TerminalAccessibilityAction])?
    /// Runs one action; false when it could not run (set by the mount).
    var onAccessibilityAction: ((TerminalAccessibilityAction) -> Bool)?
    /// A VoiceOver double-tap (set by the mount: restores the keyboard).
    var onAccessibilityActivate: (() -> Void)?

    override var accessibilityCustomActions: [UIAccessibilityCustomAction]? {
        get {
            guard let provider = accessibilityActionsProvider else { return super.accessibilityCustomActions }
            return provider().map { action in
                UIAccessibilityCustomAction(name: action.title) { [weak self] _ in
                    guard let self, let run = self.onAccessibilityAction else { return false }
                    let performed = run(action)
                    // A short delay: SwiftTerm posts a layout change after a redraw, which
                    // would cut an announcement made at once.
                    let text = action.announcement(performed: performed)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                        UIAccessibility.post(notification: .announcement, argument: text)
                    }
                    return performed
                }
            }
        }
        set { super.accessibilityCustomActions = newValue }
    }

    override func accessibilityActivate() -> Bool {
        // Only VoiceOver's double-tap; Switch Control and others keep the normal tap.
        guard UIAccessibility.isVoiceOverRunning, let onAccessibilityActivate else {
            return super.accessibilityActivate()
        }
        onAccessibilityActivate()
        return true
    }

    // Single gesture engine (spec 2026-10-04): every touch goes through OUR
    // `TerminalTouchRecognizer` (plus the stock pinch). Every other tap, long-press and pan
    // recognizer, SwiftTerm's own (including the selection / mouse pans it re-creates each
    // time tmux re-sends mouse mode, device build 179) and UIKit's scroll-view and
    // text-interaction ones, is disabled the moment it is added, so nothing can compete.
    override func addGestureRecognizer(_ gestureRecognizer: UIGestureRecognizer) {
        super.addGestureRecognizer(gestureRecognizer)
        let grClass = String(describing: type(of: gestureRecognizer))
        let delegateClass = gestureRecognizer.delegate.map { String(describing: type(of: $0)) } ?? "nil"
        let ours = gestureRecognizer is TerminalTouchRecognizer || gestureRecognizer is UIPinchGestureRecognizer
        let competes = gestureRecognizer is UITapGestureRecognizer
            || gestureRecognizer is UILongPressGestureRecognizer
            || gestureRecognizer is UIPanGestureRecognizer
            || grClass.hasPrefix("UIScrollView")
            || delegateClass.contains("TextInteraction")
            || delegateClass.contains("TextSelection")
        if !ours && competes { gestureRecognizer.isEnabled = false }
        DebugLog.shared.log(.gesture, "addGR: \(grClass) delegate=\(delegateClass) disabled=\(!ours && competes)")
    }
}

