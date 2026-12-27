// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import UIKit
import SemicolynKit

/// Shared slot chrome: themed background + label, uniform min size. When a slot has
/// swipe secondaries, they render as a small accent-tinted column to the RIGHT of the
/// label: swipe-up glyph on top, swipe-down below. A single-direction key fills only its
/// slot; the other is an invisible spacer so the main label stays vertically centered
/// (device issue #2: replaces the old edge-pinned overlay glyphs).
struct SlotChrome<Label: View>: View {
    let bg: Color
    var up: String? = nil
    var down: String? = nil
    /// The key has a long press: draws the corner ≡ (top-left, clear of the swipe hints,
    /// which always sit on the right).
    var longPress: Bool = false
    @Environment(\.theme) private var theme
    @Environment(\.keybarTypography) private var typography
    @Environment(\.keybarMetrics) private var metrics
    /// Set by `keyTap` / `keyPressFeedback()` while the key is touched.
    @Environment(\.keyPressed) private var pressed
    @Environment(\.keyEdgeExtra) private var edge
    @ViewBuilder var label: () -> Label

    private var hasHints: Bool { up != nil || down != nil }

    var body: some View {
        HStack(spacing: 3) {
            label()
            if hasHints {
                VStack(spacing: 0) {
                    hintText(up)
                    hintText(down)
                }
            }
        }
        .frame(minWidth: 24, minHeight: metrics.keyMinHeight)   // 27→31 (2026-10-17): bar felt short once Fn stopped setting its height
        .padding(.horizontal, 4)               // narrower keys (2026-10-12): 48→32pt wide, default middle fits
        .background {
            ZStack {
                bg
                Color(theme.text.primary).opacity(pressed ? 0.12 : 0)   // pressed: tinted with the text colour so it shows on dark and light themes
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .overlay(alignment: .topLeading) {
            if longPress { LongPressMarker().padding(.leading, 3).padding(.top, 1) }
        }
        // The touch area reaches half the gap into the neighbours and up and down to the bar's
        // edge (Kit `KeybarMetrics`): the drawn key and gap are unchanged, but a thumb between
        // two keys always lands on one. The bar itself carries no gap or vertical padding.
        // The outermost key also takes the bar's edge padding (`keyEdgeExtra`), so a tap
        // that drifts off the screen edge still lands on it.
        .padding(.leading, metrics.hitOutsetX + edge.leading)
        .padding(.trailing, metrics.hitOutsetX + edge.trailing)
        .padding(.vertical, metrics.hitOutsetY)
        .contentShape(Rectangle())
    }

    /// One hint glyph, or an invisible spacer of the same metrics when the direction is
    /// unbound (keeps the main label centered and both single-swipe directions aligned).
    @ViewBuilder private func hintText(_ s: String?) -> some View {
        Text(s ?? " ")
            .font(.system(size: typography.hintSize, design: .monospaced))
            .foregroundStyle(Color(theme.accent.primary))
            .opacity(s == nil ? 0 : 0.85)
    }
}

/// The corner ≡ that marks a key with a long press (Esc, gesture keys with a long-press
/// binding, and Tab / Pad under tmux). Drawn by `SlotChrome` (its `longPress`), never by a
/// key itself, so every key puts it in the same place at the same size.
/// Hidden from VoiceOver: the long press is a named action there.
struct LongPressMarker: View {
    @Environment(\.theme) private var theme
    @Environment(\.keybarTypography) private var typography
    var body: some View {
        Text("≡").font(.system(size: typography.longPressMarkSize, weight: .semibold))
            .foregroundStyle(Color(theme.text.secondary))
            .accessibilityHidden(true)
    }
}

extension View {
    /// Makes a keybar key ONE VoiceOver element: a spoken label (not the raw glyph), the
    /// keyboard-key trait (only for character and modifier keys: `keyboardKey: false` for
    /// macro and gesture keys, which type no key), and an optional state value and hint. The swipes, long press and
    /// pad movement a sighted user makes are named actions added next to this (the
    /// `fixedKeyAccessibility` / per-key `accessibilityActions`). Apply it to the key's
    /// chrome, BEFORE its gestures, as `FnSlotView` does.
    func keyAccessibility(label: String, value: String? = nil, hint: String? = nil,
                          keyboardKey: Bool = true) -> some View {
        accessibilityElement(children: .ignore)
            .accessibilityLabel(label)
            .accessibilityValue(value ?? "")
            .accessibilityHint(hint ?? "")
            .accessibilityAddTraits(keyboardKey ? .isKeyboardKey : [])
    }

    /// A fixed key's swipe secondaries as named actions ("Send underscore"), per Kit
    /// `fixedKeyAccessibilityActions`.
    func swipeSecondaryActions(_ secondaries: SwipeSecondaries,
                               emit: @escaping (SecondaryValue) -> Void) -> some View {
        accessibilityActions {
            ForEach(fixedKeyAccessibilityActions(secondaries)) { action in
                Button(action.name) {
                    InputClickFeedback.play()
                    let value = action.direction == .up ? secondaries.up : secondaries.down
                    if let value { emit(value) }
                }
            }
        }
    }
}

/// A plain symbol slot (tap = send the literal character).
struct SymbolSlotView: View {
    let symbol: String
    let vm: ConnectionViewModel
    let keybarSettings: KeybarSettingsStore
    @Environment(\.theme) private var theme
    @Environment(\.keybarTypography) private var typography
    var body: some View {
        let secondaries = resolveSecondaries(for: .symbol(symbol),
                                             overrides: keybarSettings.settings.fixedKeySecondaries)
        let g = hintGlyphs(for: secondaries)
        SlotChrome(bg: Color(theme.keybar.slotBg), up: g.up, down: g.down) {
            Text(symbol).font(.system(size: typography.keyLabelSize, design: .monospaced)).foregroundStyle(Color(theme.text.primary))
        }
        .keyAccessibility(label: spokenSymbolName(symbol))
        .swipeSecondaryActions(secondaries) { v in vm.keybar.emitSecondary(v) }
        .fixedKeySwipes(secondaries) { v in vm.keybar.emitSecondary(v) }
        .keyTap { if let c = symbol.first { vm.keybar.tapSymbol(c) } }
    }
}

/// Tab slot.
/// Tab: tap = Tab, swipes = the user's secondaries, long press = the tmux pane menu
/// (a plain Tab outside tmux; Kit `tabLongPressAction`). The long press wins over
/// the tap, so a held Tab never also sends Tab in tmux (the custom-key pattern).
struct TabSlotView: View {
    let vm: ConnectionViewModel
    let keybarSettings: KeybarSettingsStore
    /// The session runs plain tmux (published by the VM): shows the long-press marker.
    let inTmux: Bool
    @Environment(\.theme) private var theme

    var body: some View {
        let secondaries = resolveSecondaries(for: .tab,
                                             overrides: keybarSettings.settings.fixedKeySecondaries)
        let g = hintGlyphs(for: secondaries)
        // The corner ≡ marks the long-press pane menu (tmux only), as on Esc.
        SlotChrome(bg: Color(theme.keybar.slotBg), up: g.up, down: g.down,
                   longPress: tabLongPressAction(inTmux: inTmux) == .paneMenu) {
            Text("⇥").foregroundStyle(Color(theme.text.primary))
        }
        .keyAccessibility(label: "Tab", hint: tabAccessibilityHint(tmuxOnScreen: inTmux))
        .swipeSecondaryActions(secondaries) { v in vm.keybar.emitSecondary(v) }
        .accessibilityActions {
            if tabLongPressAction(inTmux: inTmux) == .paneMenu {
                Button(paneMenuActionName) { vm.showingPaneMenu = true }
            }
        }
        .onInputClickTap { vm.keybar.tapTab() }
        .onLongPressGesture(minimumDuration: 0.4) { longPress() }
        .fixedKeySwipes(secondaries) { v in vm.keybar.emitSecondary(v) }
        .keyPressFeedback()
    }

    private func longPress() {
        let action = tabLongPressAction(inTmux: vm.tmuxOnScreen)
        DebugLog.shared.log(.keybar, "keybar:tab longPress -> \(action)")
        switch action {
        case .paneMenu:
            InputClickFeedback.play()
            vm.showingPaneMenu = true
        case .tab:
            InputClickFeedback.play()
            vm.keybar.tapTab()
        }
    }
}

extension View {
    /// The tmux pane menu (Split Right, Split Down, New Window, Next/Previous Window, Zoom, Close Pane with
    /// a second confirmation), shown while `vm.showingPaneMenu`. Attach it to a view in the
    /// app window (the session view); the keybar only raises the flag.
    func paneMenu(vm: ConnectionViewModel) -> some View {
        modifier(PaneMenuModifier(vm: vm))
    }
}

private struct PaneMenuModifier: ViewModifier {
    @ObservedObject var vm: ConnectionViewModel

    func body(content: Content) -> some View {
        content
            .confirmationDialog("Panes & Windows", isPresented: $vm.showingPaneMenu, titleVisibility: .visible) {
                Button(WindowMenuAction.splitHorizontal.title) { vm.windowAction(.splitHorizontal) }
                Button(WindowMenuAction.splitVertical.title) { vm.windowAction(.splitVertical) }
                Button(WindowMenuAction.newWindow.title) { vm.windowAction(.newWindow) }
                Button(WindowMenuAction.nextWindow.title) { vm.windowAction(.nextWindow) }
                Button(WindowMenuAction.previousWindow.title) { vm.windowAction(.previousWindow) }
                Button(WindowMenuAction.zoom.title) { vm.windowAction(.zoom) }
                Button(WindowMenuAction.closePane.title, role: .destructive) { vm.confirmingClosePane = true }
                Button("Cancel", role: .cancel) { }
            }
            .confirmationDialog("Close this pane?", isPresented: $vm.confirmingClosePane,
                                titleVisibility: .visible) {
                Button("Close Pane", role: .destructive) { vm.windowAction(.closePane) }
                Button("Cancel", role: .cancel) { }
            } message: {
                Text("Anything running in it will stop.")
            }
    }
}

// MARK: - Fixed-key swipe secondaries

extension View {
    /// The swipe-up / swipe-down gesture that emits a fixed key's secondaries, with the
    /// live flick bubble showing each secondary's hint glyph. The hint GLYPHS on the key
    /// are rendered by SlotChrome's column (fed hintGlyphs(for:)); this modifier is
    /// gesture + bubble only (device #2 removed the edge-pinned overlay glyphs).
    func fixedKeySwipes(_ secondaries: SwipeSecondaries,
                        emit: @escaping (SecondaryValue) -> Void) -> some View {
        let g = hintGlyphs(for: secondaries)
        return flickKey("fixed", up: g.up, down: g.down) { dir in
            switch dir {
            case .up:   if let up = secondaries.up { emit(up) }
            case .down: if let down = secondaries.down { emit(down) }
            }
        }
    }

    /// A key flick with the live preview: while the finger is past the flick
    /// threshold in a bound direction, the accessory root shows a bubble with that
    /// direction's label (`up`/`down`; nil = unbound, no bubble, no click, nothing
    /// sent), and the keyboard click plays each time the bubble appears or switches
    /// direction (not on release). On release `onSwipe` fires for a bound direction
    /// and the bubble lingers briefly, then fades.
    func flickKey(_ key: String, up: String?, down: String?,
                  onSwipe: @escaping (KeySwipeDirection) -> Void) -> some View {
        modifier(FlickKeyModifier(key: key, upLabel: up, downLabel: down, onSwipe: onSwipe))
    }

    /// A vertical swipe on a keybar key that never steals a sideways drag from the
    /// scrolling middle. Even a SIMULTANEOUS SwiftUI drag blocked the scroll view
    /// when the drag started on a key (device build 188), so on iOS 18+ the swipe is a
    /// UIKit pan that refuses to begin unless Kit `keySwipeShouldClaim` says the drag
    /// started vertically; a sideways start fails at once and the scroll view moves.
    /// `onPreview` gets Kit `keySwipePreview` (for the bound `hasUp`/`hasDown`) on every
    /// drag change, then nil once the drag ends or is cancelled (after `onSwipe`).
    func keySwipe(_ key: String, hasUp: Bool, hasDown: Bool,
                  onPreview: @escaping (KeySwipeDirection?) -> Void,
                  onSwipe: @escaping (KeySwipeDirection) -> Void) -> some View {
        modifier(KeySwipeModifier(key: key, hasUp: hasUp, hasDown: hasDown,
                                  onPreview: onPreview, onSwipe: onSwipe))
    }
}

/// Owns a flicked key's preview state: which direction is showing, the label the
/// bubble shows (kept briefly after release), and the publishing of that label to
/// `KeybarAccessoryRoot` through `KeyFlickPreferenceKey`.
private struct FlickKeyModifier: ViewModifier {
    let key: String
    let upLabel: String?
    let downLabel: String?
    let onSwipe: (KeySwipeDirection) -> Void

    /// How long the bubble stays after a release that sent a secondary, before fading.
    private static let linger: TimeInterval = 0.1

    /// The direction the live drag would send right now (nil = none).
    @State private var preview: KeySwipeDirection?
    /// The label the bubble shows; outlives `preview` by `linger` after a send.
    @State private var bubbleLabel: String?
    /// Set when a release sent a secondary, so the closing nil lingers instead of
    /// clearing at once (a return inside the threshold clears at once).
    @State private var sentOnRelease = false
    /// Bumped on every bubble change so a stale linger timer does nothing.
    @State private var bubbleGeneration = 0

    private func label(_ dir: KeySwipeDirection) -> String? {
        dir == .up ? upLabel : downLabel
    }

    func body(content: Content) -> some View {
        content
            .keySwipe(key, hasUp: upLabel != nil, hasDown: downLabel != nil,
                      onPreview: update, onSwipe: send)
            .anchorPreference(key: KeyFlickPreferenceKey.self, value: .bounds) { anchor in
                bubbleLabel.map { KeyFlickPreview(label: $0, anchor: anchor) }
            }
    }

    private func update(_ next: KeySwipeDirection?) {
        if let next, let text = label(next) {
            if next != preview { InputClickFeedback.play() }   // appear or switch: one click
            bubbleGeneration += 1
            sentOnRelease = false
            preview = next
            bubbleLabel = text
            return
        }
        // Already clear: a repeated end/cancel nil must not cut a lingering bubble short.
        guard preview != nil else { return }
        preview = nil
        bubbleGeneration += 1
        guard sentOnRelease else {
            bubbleLabel = nil   // back inside the threshold (or cancelled): gone at once
            return
        }
        sentOnRelease = false
        let generation = bubbleGeneration
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.linger) {
            guard bubbleGeneration == generation else { return }   // a new flick took over
            withAnimation(.easeOut(duration: 0.15)) { bubbleLabel = nil }
        }
    }

    private func send(_ dir: KeySwipeDirection) {
        guard label(dir) != nil else { return }   // unbound direction: nothing sent
        sentOnRelease = true
        onSwipe(dir)
    }
}

/// Judge a finished drag with Kit `keySwipeDirection`, log it, and fire the swipe.
@MainActor private func finishKeySwipe(_ key: String, dx: Double, dy: Double,
                                       onSwipe: (KeySwipeDirection) -> Void) {
    let dir = keySwipeDirection(dx: dx, dy: dy)
    DebugLog.shared.log(.keybar,
        "keybar:swipe key=\(key) dx=\(Int(dx)) dy=\(Int(dy)) -> \(dir?.rawValue ?? "none") reason=\(dir == nil ? "notVertical" : "vertical")")
    if let dir { onSwipe(dir) }
}

private struct KeySwipeModifier: ViewModifier {
    let key: String
    let hasUp: Bool
    let hasDown: Bool
    let onPreview: (KeySwipeDirection?) -> Void
    let onSwipe: (KeySwipeDirection) -> Void

    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content.gesture(KeySwipeRecognizer(key: key, hasUp: hasUp, hasDown: hasDown,
                                               onPreview: onPreview, onSwipe: onSwipe))
        } else {
            content.modifier(LegacyKeySwipeModifier(key: key, hasUp: hasUp, hasDown: hasDown,
                                                    onPreview: onPreview, onSwipe: onSwipe))
        }
    }
}

/// The pre-iOS 18 key swipe: a simultaneous drag. Its release is handled only in
/// `onEnded`; the `GestureState` reset is used just to catch a cancelled drag (where
/// `onEnded` never runs), and defers one run-loop turn so it cannot clear the preview
/// ahead of a normal release (which would skip the bubble's linger).
private struct LegacyKeySwipeModifier: ViewModifier {
    let key: String
    let hasUp: Bool
    let hasDown: Bool
    let onPreview: (KeySwipeDirection?) -> Void
    let onSwipe: (KeySwipeDirection) -> Void

    /// True while the drag is live; resets on end AND on cancel.
    @GestureState private var dragging = false
    /// Set by `onEnded`, cleared by the next change: tells the cancel path the release
    /// was already handled.
    @State private var endedNormally = false

    func body(content: Content) -> some View {
        content.simultaneousGesture(DragGesture(minimumDistance: 12)
            .updating($dragging) { _, state, _ in state = true }
            .onChanged { g in
                endedNormally = false
                onPreview(keySwipePreview(dx: Double(g.translation.width),
                                          dy: Double(g.translation.height),
                                          hasUp: hasUp, hasDown: hasDown))
            }
            .onEnded { g in
                endedNormally = true
                finishKeySwipe(key, dx: Double(g.translation.width), dy: Double(g.translation.height),
                               onSwipe: onSwipe)
                onPreview(nil)
            })
        .onChange(of: dragging) { _, live in
            guard !live else { return }
            DispatchQueue.main.async {
                if !endedNormally { onPreview(nil) }   // cancelled: no onEnded ran
            }
        }
    }
}

/// The iOS 18+ key swipe: a pan whose delegate lets it begin only for a vertical
/// start, and recognizes alongside the scroll view and the key's tap.
@available(iOS 18.0, *)
private struct KeySwipeRecognizer: UIGestureRecognizerRepresentable {
    let key: String
    let hasUp: Bool
    let hasDown: Bool
    let onPreview: (KeySwipeDirection?) -> Void
    let onSwipe: (KeySwipeDirection) -> Void

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator(key: key) }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.delegate = context.coordinator
        return pan
    }

    func handleUIGestureRecognizerAction(_ pan: UIPanGestureRecognizer, context: Context) {
        let t = pan.translation(in: pan.view)
        switch pan.state {
        case .began, .changed:
            onPreview(keySwipePreview(dx: Double(t.x), dy: Double(t.y), hasUp: hasUp, hasDown: hasDown))
        case .ended:
            finishKeySwipe(key, dx: Double(t.x), dy: Double(t.y), onSwipe: onSwipe)
            onPreview(nil)
        default:   // cancelled / failed: nothing sent, clear the preview
            onPreview(nil)
        }
    }

    @MainActor final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        let key: String
        init(key: String) { self.key = key }

        func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
            guard let pan = g as? UIPanGestureRecognizer else { return true }
            var move = pan.translation(in: pan.view)
            if move == .zero { move = pan.velocity(in: pan.view) }  // no travel yet: use direction of motion
            let claim = keySwipeShouldClaim(dx: Double(move.x), dy: Double(move.y))
            DebugLog.shared.log(.keybar,
                "keybar:swipeStart key=\(key) dx=\(Int(move.x)) dy=\(Int(move.y)) -> \(claim ? "claim" : "scroll")")
            return claim
        }

        func gestureRecognizer(_ g: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
    }
}

// MARK: - Pressed key state

private struct KeyPressedKey: EnvironmentKey {
    static var defaultValue: Bool { false }
}

/// Extra touch area at a key's leading and trailing side: the bar's edge padding, set on
/// the key at each screen edge (`KeybarView.edgeKey`). Zero for every other key.
struct KeyEdgeExtra: Equatable {
    var leading: CGFloat = 0
    var trailing: CGFloat = 0
}

private struct KeyEdgeExtraKey: EnvironmentKey {
    static var defaultValue: KeyEdgeExtra { KeyEdgeExtra() }
}

extension EnvironmentValues {
    /// True while a finger is down on the enclosing keybar key (and has not moved off
    /// into a scroll or flick); `SlotChrome` brightens its background for it.
    var keyPressed: Bool {
        get { self[KeyPressedKey.self] }
        set { self[KeyPressedKey.self] = newValue }
    }

    /// See `KeyEdgeExtra`.
    var keyEdgeExtra: KeyEdgeExtra {
        get { self[KeyEdgeExtraKey.self] }
        set { self[KeyEdgeExtraKey.self] = newValue }
    }
}

extension View {
    /// Shows the pressed look on a keybar key while it is touched, from touch-down
    /// with no delay, for a key whose tap is handled elsewhere (a key with its own
    /// long-press action). Apply it OUTSIDE the key's own gestures so it can only ever
    /// run alongside the tap, never ahead of it.
    func keyPressFeedback() -> some View {
        modifier(KeyPressModifier(onTap: nil))
    }

    /// The key's tap: the pressed look from touch-down, then the keyboard click and
    /// `action` when the finger lifts, however long it was held, as long as it stayed
    /// put (Kit `keyPressIsTap`; a scroll or flick sends nothing). A key with no
    /// long-press action of its own uses this, so a long press acts as a tap. Apply it
    /// as the key's LAST modifier, outside its flick gesture, like `keyPressFeedback`.
    func keyTap(perform action: @escaping () -> Void) -> some View {
        modifier(KeyPressModifier(onTap: action))
            .accessibilityAction { InputClickFeedback.play(); action() }
    }

    /// A Hold modifier key: `onChange(true)` at touch-down, `onChange(false)` when the
    /// finger lifts or slides off the key. The click plays at touch-down.
    func keyHold(_ onChange: @escaping (Bool) -> Void) -> some View {
        modifier(KeyPressModifier(onTap: nil, onPressChange: onChange))
    }

    /// `keyTap(perform:)` for One-shot and Toggle, `keyHold` for Hold.
    @ViewBuilder func modifierKeyGesture(_ behavior: ModifierBehavior, tap: @escaping () -> Void,
                                         hold: @escaping (Bool) -> Void) -> some View {
        if behavior == .hold { keyHold(hold) } else { keyTap(perform: tap) }
    }
}

private struct KeyPressModifier: ViewModifier {
    /// Sent on release when the touch stayed inside the slop; nil = pressed look only.
    let onTap: (() -> Void)?
    /// Sent when the pressed state changes (a Hold modifier key); nil for other keys.
    var onPressChange: ((Bool) -> Void)? = nil
    /// iOS 18+: set by the UIKit press recognizer.
    @State private var pressed = false
    /// Before iOS 18: the simultaneous drag; resets on end and on cancel.
    @GestureState private var pressing = false
    /// Before iOS 18: the touch has left the slop at some point (no tap on release).
    /// Reset at touch-down, since a drag the scroll view takes over never ends.
    @State private var leftSlop = false

    func body(content: Content) -> some View {
        let tracked = content.environment(\.keyPressed, pressed || pressing)
        if #available(iOS 18.0, *) {
            tracked.gesture(KeyPressRecognizer(onPress: { pressed = $0; pressChanged($0) }, onRelease: fire))
        } else {
            tracked.simultaneousGesture(DragGesture(minimumDistance: 0)
                .updating($pressing) { g, state, _ in
                    state = keyPressIsTap(dx: g.translation.width, dy: g.translation.height)
                }
                .onChanged { g in
                    if g.translation == .zero { leftSlop = false }
                    if !keyPressIsTap(dx: g.translation.width, dy: g.translation.height) { leftSlop = true }
                }
                .onEnded { g in
                    let tap = !leftSlop && keyPressIsTap(dx: g.translation.width, dy: g.translation.height)
                    leftSlop = false
                    if tap { fire() }
                })
                .onChange(of: pressing) { _, now in pressChanged(now) }
        }
    }

    private func pressChanged(_ now: Bool) {
        guard let onPressChange else { return }
        if now { InputClickFeedback.play() }
        onPressChange(now)
    }

    private func fire() {
        guard let onTap else { return }
        InputClickFeedback.play()
        onTap()
    }
}

/// The iOS 18+ press tracker: a zero-duration long press that begins at touch-down,
/// recognizes alongside everything (the swipe pan, the scroll view's pan), and never
/// cancels or delays the view's touches. It ends when the finger lifts, so it also
/// reports the release of a touch that never left the slop, however long it was held.
/// A SwiftUI drag is not used here because on iOS 18 it blocked the middle region's
/// scrolling (device build 188).
@available(iOS 18.0, *)
private struct KeyPressRecognizer: UIGestureRecognizerRepresentable {
    let onPress: (Bool) -> Void
    /// The finger lifted while still pressed (it never left the slop).
    let onRelease: () -> Void

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UILongPressGestureRecognizer {
        let press = UILongPressGestureRecognizer()
        press.minimumPressDuration = 0
        press.allowableMovement = .greatestFiniteMagnitude   // movement is judged below
        press.cancelsTouchesInView = false
        press.delaysTouchesEnded = false
        press.delegate = context.coordinator
        return press
    }

    func handleUIGestureRecognizerAction(_ press: UILongPressGestureRecognizer, context: Context) {
        let c = context.coordinator
        let at = press.location(in: press.view)
        let now: Bool
        switch press.state {
        case .began:
            c.start = at
            now = true
        case .changed:
            now = c.isPressed && keyPressIsTap(dx: at.x - c.start.x, dy: at.y - c.start.y)
        case .ended:
            if c.isPressed && keyPressIsTap(dx: at.x - c.start.x, dy: at.y - c.start.y) { onRelease() }
            now = false
        default:   // cancelled / failed
            now = false
        }
        guard now != c.isPressed else { return }
        c.isPressed = now
        onPress(now)
    }

    @MainActor final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var start: CGPoint = .zero
        var isPressed = false

        func gestureRecognizer(_ g: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
    }
}

/// Modifier slot: tap=arm Ctrl (one-shot), swipe-up=Alt, swipe-down=Shift; flicking Alt or
/// Shift again before typing disarms it. A single tap recognizer, no double-tap sibling, so
/// the arm fires the instant the finger lifts (a `count:2` sibling forced SwiftUI to wait
/// out the double-tap window first, which felt laggy). Every armed modifier shows: the
/// accent outline for any, plus a ⌥ / ⇧ badge for Alt / Shift (Ctrl's own glyph is the key).
struct ModifierSlotView: View {
    let modifiers: ModifierState
    /// How the tap acts (Settings → Keybar → the ⌃ key); the flicks stay one-shot.
    let behavior: ModifierBehavior
    let vm: ConnectionViewModel
    @Environment(\.theme) private var theme
    @Environment(\.keybarTypography) private var typography
    @Environment(\.keybarMetrics) private var metrics
    @Environment(\.keyEdgeExtra) private var edge
    /// Lit for its own arms: any one-shot, or Ctrl toggled or held when it toggles or holds.
    private var lit: Bool {
        !modifiers.oneShot.isEmpty
            || (behavior != .oneShot && (modifiers.toggled.control || modifiers.held.control))
    }
    private var bg: Color {
        lit ? Color(theme.keybar.slotBgArmed) : Color(theme.keybar.slotBg)
    }
    /// The armed Alt / Shift glyphs, e.g. "⌥⇧"; empty when neither is armed.
    private var badge: String {
        (modifiers.altArmed ? "⌥" : "") + (modifiers.shiftArmed ? "⇧" : "")
    }
    var body: some View {
        // The hints show the flicks: up arms Alt, down arms Shift.
        SlotChrome(bg: bg, up: "⌥", down: "⇧") {
            // The armed badge sits top-left, clear of the hints on the right.
            ZStack(alignment: .topLeading) {
                Text("⌃").foregroundStyle(Color(theme.text.primary))
                if !badge.isEmpty {
                    Text(badge).font(.system(size: typography.hintSize, weight: .semibold))
                        .foregroundStyle(Color(theme.accent.primary))
                        .offset(x: -6, y: -3)
                }
            }
        }
        .keyAccessibility(label: modifierKeyAccessibilityLabel,
                          value: modifierAccessibilityValue(modifiers))
        .accessibilityActions {
            ForEach(modifierAccessibilityActions(modifiers)) { action in
                Button(action.name) {
                    InputClickFeedback.play()
                    switch action.toggle {
                    case .alt:   vm.keybar.toggleAlt()
                    case .shift: vm.keybar.toggleShift()
                    }
                }
            }
        }
        // The armed tint alone is ~1.3:1 against an idle key, too faint to read; the
        // accent outline makes the state visible (WCAG non-text contrast).
        .overlay {
            if lit {
                RoundedRectangle(cornerRadius: 6)
                    .strokeBorder(Color(theme.accent.primary), lineWidth: 1.5)
                    .padding(.leading, metrics.hitOutsetX + edge.leading)   // on the drawn key, not its touch area
                    .padding(.trailing, metrics.hitOutsetX + edge.trailing)
                    .padding(.vertical, metrics.hitOutsetY)
            }
        }
        .flickKey("modifier", up: "Alt", down: "Shift") { dir in
            switch dir {
            case .up:   vm.keybar.toggleAlt()
            case .down: vm.keybar.toggleShift()
            }
        }
        .modifierKeyGesture(behavior,
                            tap: { vm.keybar.tapModifierKey(KeyModifiers(control: true), behavior: behavior) },
                            hold: { vm.keybar.holdModifiers(KeyModifiers(control: true), down: $0) })
    }
}

/// A user-added modifier key (Settings → Keybar → Create Modifier Key): its glyphs,
/// lit while its modifiers are on. One-shot and Toggle act on tap, Hold while touched.
struct ModifierKeySlotView: View {
    let spec: ModifierKeySpec
    let modifiers: ModifierState
    let vm: ConnectionViewModel
    @Environment(\.theme) private var theme
    @Environment(\.keybarTypography) private var typography
    @Environment(\.keybarMetrics) private var metrics
    @Environment(\.keyEdgeExtra) private var edge

    private var on: Bool {
        switch spec.behavior {
        case .oneShot: return modifiers.oneShot.contains(spec.modifiers)
        case .toggle:  return modifiers.toggled.contains(spec.modifiers)
        case .hold:    return modifiers.held.contains(spec.modifiers)
        }
    }

    /// The small corner mark: a lock for Toggle, a hand for Hold, none for One-shot.
    private var mark: String? {
        switch spec.behavior {
        case .oneShot: return nil
        case .toggle:  return "lock"
        case .hold:    return "hand.point.up"
        }
    }

    var body: some View {
        SlotChrome(bg: on ? Color(theme.keybar.slotBgArmed) : Color(theme.keybar.slotBg)) {
            ZStack(alignment: .topTrailing) {
                Text(spec.modifiers.glyphs).foregroundStyle(Color(theme.text.primary))
                if let mark {
                    Image(systemName: mark).font(.system(size: typography.hintSize * 0.8))
                        .foregroundStyle(Color(theme.text.secondary))
                        .offset(x: 7, y: -3)
                }
            }
        }
        .overlay {
            if on {
                RoundedRectangle(cornerRadius: 6)
                    .strokeBorder(Color(theme.accent.primary), lineWidth: 1.5)
                    .padding(.leading, metrics.hitOutsetX + edge.leading)
                    .padding(.trailing, metrics.hitOutsetX + edge.trailing)
                    .padding(.vertical, metrics.hitOutsetY)
            }
        }
        .keyAccessibility(label: "\(spec.modifiers.names), \(spec.behavior.title)",
                          value: on ? "on" : "off")
        .modifierKeyGesture(spec.behavior,
                            tap: { vm.keybar.tapModifierKey(spec.modifiers, behavior: spec.behavior) },
                            hold: { vm.keybar.holdModifiers(spec.modifiers, down: $0) })
    }
}

/// Esc pill: tap=Esc; long-press opens the
/// Settings tree (4d wires the Settings→Keybar leaf; the full unified picker,
/// windows/hosts/recent, is a later slice). The dim `≡` glyph hints at the
/// extra gestures (keybar-customization spec "Esc pill → Visual").
struct EscPillView: View {
    let vm: ConnectionViewModel
    /// Invoked on long-press to surface the Settings tree.
    var onOpenSettings: () -> Void = {}
    @Environment(\.theme) private var theme
    @Environment(\.keybarTypography) private var typography
    var body: some View {
        SlotChrome(bg: Color(theme.keybar.slotBg), longPress: true) {
            // Lowercase like Apple's keyboards: no capital rising into the corner ≡.
            Text("esc").font(.system(size: typography.keyCaptionSize)).foregroundStyle(Color(theme.text.primary))
        }
        .keyAccessibility(label: escKeyAccessibilityLabel, hint: escKeyAccessibilityHint)
        .accessibilityAction(named: Text(escKeySettingsActionName)) { onOpenSettings() }
        .onInputClickTap { vm.keybar.tapEscape() }
        // 0.4 s like Tab (the default 0.5 s felt slower than every other long press), and
        // the pressed look from touch-down like every other key.
        .onLongPressGesture(minimumDuration: 0.4) { onOpenSettings() }
        .keyPressFeedback()
    }
}

/// Lowers the software keyboard (and with it the accessory bar). A tap on the terminal
/// brings both back (the gesture engine's keyboard restore: the terminal is no longer
/// first responder, so the tap becomes it again). Not on the default bar; added from
/// Settings > Keybar > Add.
struct HideKeyboardSlotView: View {
    let vm: ConnectionViewModel
    @Environment(\.theme) private var theme
    var body: some View {
        SlotChrome(bg: Color(theme.keybar.slotBg)) {
            Image(systemName: "keyboard.chevron.compact.down")
                .foregroundStyle(Color(theme.text.primary))
        }
        .keyAccessibility(label: "Hide keyboard", hint: "Tap the terminal to bring it back.",
                          keyboardKey: false)
        .keyTap { vm.hideKeyboard() }
    }
}

/// A macro pinned directly to the bar (a `.pinnedMacro` slot): tap fires the
/// recorded body via the input router. (keybar-customization spec "Macro library
/// → pinning".)
struct PinnedMacroSlotView: View {
    let macro: Macro
    let vm: ConnectionViewModel
    @Environment(\.theme) private var theme
    @Environment(\.keybarTypography) private var typography
    var body: some View {
        SlotChrome(bg: Color(theme.keybar.slotBg)) {
            Text(macro.name).font(.system(size: typography.keyCaptionSize)).lineLimit(1)
                .foregroundStyle(Color(theme.text.primary))
        }
        .keyAccessibility(label: macro.name, keyboardKey: false)
        .keyTap {
            DebugLog.shared.log(.keybar, "keybar:macroResolved events=\(macro.body.count)")
            vm.keybar.fireMacro(macro.body)
        }
    }
}

/// A user-created custom slot (a `.custom` slot): up to four gesture bindings,
/// each firing a macro from the library. The primary label resolves per spec; dim
/// edge glyphs hint at bound swipe-up/down, and a corner `≡` hints at long-press
/// (keybar-customization spec "Slot display content").
struct CustomSlotView: View {
    let slot: CustomSlot
    let library: KeybarLibrary
    let vm: ConnectionViewModel
    @Environment(\.theme) private var theme
    @Environment(\.keybarTypography) private var typography
    @Environment(\.keybarMetrics) private var metrics

    private var label: String {
        slot.displayLabel(macroName: { library.macro($0)?.name }) ?? "·"
    }

    /// Fires the macro bound to `gesture`, if any (orphaned refs are no-ops).
    private func fire(_ gesture: CustomSlotGesture) {
        guard let binding = slot.binding(for: gesture),
              let body = library.macro(binding.macro)?.body else { return }
        DebugLog.shared.log(.keybar, "keybar:macroResolved events=\(body.count)")
        vm.keybar.fireMacro(body)
    }

    /// The key's VoiceOver element: its label, with each swipe and the long press as a named
    /// action (Kit `customSlotAccessibilityActions`); the tap is the default action.
    private var accessibleKey: some View {
        let macroName: (MacroID) -> String? = { library.macro($0)?.name }
        return key
            .keyAccessibility(label: customSlotAccessibilityLabel(slot, macroName: macroName),
                              keyboardKey: false)
            .accessibilityActions {
                ForEach(customSlotAccessibilityActions(slot, macroName: macroName)) { action in
                    Button(action.name) {
                        InputClickFeedback.play()
                        fire(action.gesture)
                    }
                }
            }
    }

    var body: some View {
        // A bound long press keeps its own action; otherwise a long press is a tap.
        if slot.longPress != nil {
            accessibleKey
                .onInputClickTap { fire(.tap) }
                .onLongPressGesture { fire(.longPress) }
                .flickKey("gestureKey", up: flickLabel(.swipeUp), down: flickLabel(.swipeDown), onSwipe: swipe)
                .keyPressFeedback()
        } else {
            accessibleKey
                .flickKey("gestureKey", up: flickLabel(.swipeUp), down: flickLabel(.swipeDown), onSwipe: swipe)
                .keyTap { fire(.tap) }
        }
    }

    private func swipe(_ dir: KeySwipeDirection) {
        fire(dir == .up ? .swipeUp : .swipeDown)
    }

    private var key: some View {
        SlotChrome(bg: Color(theme.keybar.slotBg), longPress: slot.longPress != nil) {
            Text(label).font(.system(size: typography.keyCaptionSize)).lineLimit(1)
                .foregroundStyle(Color(theme.text.primary))
        }
        // A bound swipe shows the initial of what it runs (the arrow when it has no name),
        // so the key says what a swipe does, not only that one exists.
        .overlay(alignment: .top) {
            if slot.swipeUp != nil { hintGlyph(gestureKeyHint(label: flickLabel(.swipeUp), fallback: "˄")) }
        }
        .overlay(alignment: .bottom) {
            if slot.swipeDown != nil { hintGlyph(gestureKeyHint(label: flickLabel(.swipeDown), fallback: "˅")) }
        }
    }

    /// The flick bubble's label for a swipe gesture: the binding's override label, else
    /// its macro's name; nil when unbound or orphaned (no bubble, no click).
    private func flickLabel(_ gesture: CustomSlotGesture) -> String? {
        guard let binding = slot.binding(for: gesture) else { return nil }
        if let override = binding.overrideLabel, !override.isEmpty { return override }
        return library.macro(binding.macro)?.name
    }

    private func hintGlyph(_ s: String) -> some View {
        // Inset by the touch-area outset, so the mark sits on the drawn key's edge (the
        // overlay is laid over the key plus its touch area).
        Text(s).font(.system(size: typography.edgeGlyphSize)).foregroundStyle(Color(theme.text.secondary))
            .padding(.horizontal, metrics.hitOutsetX)
            .padding(.vertical, metrics.hitOutsetY)
    }
}

/// A dim placeholder for a slot whose library entry is missing (orphaned id),
/// defensive only; the store prunes references on delete.
struct MissingSlotView: View {
    @Environment(\.theme) private var theme
    var body: some View {
        SlotChrome(bg: Color(theme.keybar.slotBg)) {
            Text("?").foregroundStyle(Color(theme.text.secondary))
        }
    }
}

/// Pad: SWIPE = arrow key in the swiped (dominant-axis) direction, and HOLDING the swipe
/// auto-repeats it iOS-style (distance picks direction, held-time drives the rate; see
/// SemicolynKit `ArrowRepeat`). No tap action: the pad is purely a directional control
/// (device 2026-07-20: tap used to zoom the active pane, so a press meant to send an arrow
/// zoomed a pane instead). Zoom lives on the long-press-pane gesture elsewhere.
struct PadView: View {
    let vm: ConnectionViewModel
    /// The session runs plain tmux (published by the VM): shows the long-press marker.
    let inTmux: Bool
    @Environment(\.theme) private var theme
    @Environment(\.keybarTypography) private var typography

    @State private var heldSince: Date?                 // set on the first crossing; nil = not held
    @State private var lastTranslation: CGSize = .zero  // latest dx/dy, updated every onChanged
    @State private var repeatTimer: Timer?

    var body: some View {
        // The corner ≡ marks the long-press pane menu (tmux only), as on Esc and Tab.
        SlotChrome(bg: Color(theme.keybar.slotBg), longPress: inTmux) {
            Image(systemName: "dpad").font(.system(size: typography.keyCaptionSize))
                .foregroundStyle(Color(theme.text.primary))
        }
        .keyAccessibility(label: padAccessibilityLabel, hint: padAccessibilityHint)
        .accessibilityActions {
            ForEach(padAccessibilityActions(tmuxOnScreen: inTmux), id: \.self) { action in
                Button(action.name) {
                    switch action {
                    case .arrow(let direction):
                        InputClickFeedback.play()
                        vm.keybar.arrow(direction)
                    case .paneMenu:
                        vm.showingPaneMenu = true
                    }
                }
            }
        }
        .gesture(
            DragGesture(minimumDistance: 16)
                .onChanged { g in
                    lastTranslation = g.translation           // always track the latest thumb pos
                    guard heldSince == nil else { return }     // already holding; timer drives it
                    fireArrow()                                // first fire on crossing 16pt
                    heldSince = Date()
                    DebugLog.shared.log(.keybar,
                        "keybar:dpad swipe dx=\(Int(g.translation.width)) dy=\(Int(g.translation.height)) -> arrow=\(dominantArrow(dx: g.translation.width, dy: g.translation.height))")
                    DebugLog.shared.log(.keybar, "keybar:dpad repeat start")
                    scheduleNextRepeat()
                }
                .onEnded { _ in stopRepeat() }
        )
        .simultaneousGesture(
            LongPressGesture(minimumDuration: 0.4)
                .onEnded { _ in
                    guard vm.tmuxOnScreen else { return }
                    DebugLog.shared.log(.keybar, "keybar:dpad longPress -> window menu")
                    vm.showingPaneMenu = true
                }
        )
    }

    /// Fire the arrow for the current thumb direction, with the keyboard click on every
    /// arrow (first and each repeat), like a held iOS delete key.
    private func fireArrow() {
        InputClickFeedback.play()
        vm.keybar.arrow(dominantArrow(dx: lastTranslation.width, dy: lastTranslation.height))
    }

    /// Re-arm the repeat timer: ask the Kit decider for the interval at the current held-time.
    /// While still in the initial-delay window it returns nil; poll again at the remaining delay.
    private func scheduleNextRepeat() {
        guard let since = heldSince else { return }
        let held = Date().timeIntervalSince(since)
        let delay: TimeInterval
        let shouldFire: Bool
        if let interval = ArrowRepeat.interval(heldFor: held) {
            delay = interval
            shouldFire = true
        } else {
            delay = max(0.01, ArrowRepeat.initialDelay - held)   // wait out the remaining delay
            shouldFire = false
        }
        repeatTimer?.invalidate()
        repeatTimer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { _ in
            MainActor.assumeIsolated {
                guard self.heldSince != nil else { return }      // released between arm and fire
                if shouldFire { self.fireArrow() }
                self.scheduleNextRepeat()
            }
        }
    }

    /// Stop repeating and reset held state (on release).
    private func stopRepeat() {
        repeatTimer?.invalidate()
        repeatTimer = nil
        heldSince = nil
    }
}
