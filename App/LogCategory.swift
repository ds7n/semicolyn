// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// Diagnostic log categories. Each is independently enable/disable-able in
/// Settings → Diagnostics and persisted via `@AppStorage`. Gating happens BEFORE the
/// log message autoclosure is evaluated, so a disabled category costs nothing.
enum LogCategory: String, CaseIterable, Sendable {
    case lifecycle   // connect/attach/disconnect, app fg/bg, transport switch
    case connect     // auth, hostkey, mosh fallback, reconnect
    case tmux        // tmux version probe / launch / gesture commands / sizing
    case gesture     // tap/pan/long-press/pinch handlers + classify decisions
    case input       // keystroke structural events (length/backspace/modifier), NOT content
    case predictor   // suggestion lifecycle + secret-exclusion gates
    case keybar      // accessory sizing, macro resolution, live-edit apply
    case seed        // predictor vocabulary seeding + terminal scroll setup
    case geometry    // container bounds/cell/grid/pane-frame + view identity across connects
    case transport   // raw transport handshake structure (masked credential)

    /// UserDefaults key backing the per-category toggle.
    var storageKey: String { "diagnostics.logcat.\(rawValue)" }

    /// Human label for the settings row.
    var label: String {
        switch self {
        case .lifecycle: return "Session lifecycle"
        case .connect:   return "Connecting"
        case .tmux:      return "tmux"
        case .gesture:   return "Gestures"
        case .input:     return "Typing"
        case .predictor: return "Suggestions"
        case .keybar:    return "Keybar"
        case .seed:      return "Startup setup"
        case .geometry:  return "Screen layout"
        case .transport: return "Connection handshake"
        }
    }

    /// One-line description shown under the toggle in Settings → Diagnostics, so a
    /// tester knows what each category records before enabling it.
    var summary: String {
        switch self {
        case .lifecycle: return "Connecting, disconnecting, and the app moving to the background."
        case .connect:   return "Sign-in, host-key trust, Mosh fallback and reconnecting."
        case .tmux:      return "tmux detection, launch and gesture commands."
        case .gesture:   return "Taps, drags, long-presses and pinches. Verbose."
        case .input:     return "Each key press's length, backspaces and modifiers. What you typed is recorded only if \"Log keystroke content\" is also on. Verbose."
        case .predictor: return "How suggestions are chosen and which words are kept out. Verbose."
        case .keybar:    return "Keybar sizing, macros and edits. Verbose."
        case .seed:      return "Loading the suggestion dictionary and setting up scrolling."
        case .geometry:  return "Terminal size, character cells and pane layout."
        case .transport: return "The Mosh connection handshake, with credentials masked. Verbose."
        }
    }

    /// Categories ON by default: low-volume, high-diagnostic-value. The high-volume /
    /// niche ones (gesture/input/predictor/keybar) default OFF (opt-in when needed).
    /// `geometry` is ON by default while the switched-window layout gap is under active
    /// investigation (it logs on-change, so it stays low-volume).
    static let defaultEnabled: Set<LogCategory> = [.lifecycle, .connect, .tmux, .seed, .geometry]

    var defaultOn: Bool { Self.defaultEnabled.contains(self) }
}
