// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only

/// A hardware-keyboard command action. Each maps to a `UIKeyCommand` in the App
/// tier and routes to a connection/UI action (external-keyboard spec
/// "Cmd-shortcut map"). The window and pane commands drive plain tmux (see
/// `requiresTmux`); close-window, switch-to-window-N and previous-pane are not offered
/// because tmux has no private binding for them (the launch line is at its length limit).
public enum KeyboardCommand: Equatable, Hashable, Sendable {
    case newWindow
    case prevWindow
    case nextWindow
    case nextPane
    case splitVertical
    case splitHorizontal
    case clearScreen
    case copy
    case paste
    case newConnection
    case reconnect
    /// End the session (asks for confirmation first, like the Session menu's Disconnect).
    case disconnect
    case openLauncher
    case settings
    case tips
}

extension KeyboardCommand {
    /// Whether the command only does something while tmux is on screen: the window and
    /// pane commands send tmux's private bindings. Without tmux they would do nothing,
    /// so they are neither registered nor listed.
    public var requiresTmux: Bool {
        switch self {
        case .newWindow, .prevWindow, .nextWindow, .nextPane, .splitVertical, .splitHorizontal:
            return true
        case .clearScreen, .copy, .paste, .newConnection, .reconnect, .disconnect,
             .openLauncher, .settings, .tips:
            return false
        }
    }
}

/// A hardware-keyboard chord: the bound character plus its modifier flags. Cmd is
/// modeled here (unlike the terminal `KeyModifiers`) because these are
/// command-key shortcuts, resolved by iOS against the literal character.
public struct KeyboardChord: Equatable, Hashable, Sendable {
    public var input: String
    public var command: Bool
    public var shift: Bool
    public var control: Bool
    public var option: Bool
    public init(input: String, command: Bool = false, shift: Bool = false,
                control: Bool = false, option: Bool = false) {
        self.input = input
        self.command = command
        self.shift = shift
        self.control = control
        self.option = option
    }

    /// The chord as Mac modifier glyphs in Apple's order (⌃⌥⇧⌘) plus the key, e.g.
    /// "⇧⌘P", as listed in Tips and Settings > Keyboard & Shortcuts.
    public var glyphs: String {
        var out = ""
        if control { out += "⌃" }
        if option { out += "⌥" }
        if shift { out += "⇧" }
        if command { out += "⌘" }
        return out + input.uppercased()
    }
}

/// One catalog entry: the chord, the action it fires, and the title iOS shows in
/// the ⌘-hold discoverability HUD.
public struct KeyboardCommandSpec: Equatable, Sendable {
    public let chord: KeyboardChord
    public let command: KeyboardCommand
    public let title: String
    public init(chord: KeyboardChord, command: KeyboardCommand, title: String) {
        self.chord = chord
        self.command = command
        self.title = title
    }
}

/// The authoritative hardware-keyboard shortcut map. The App tier registers a
/// `UIKeyCommand` per entry; `command(for:)` resolves an incoming chord. Split
/// actions appear twice (the `⌘D`/`⌘|` and `⇧⌘D`/`⌘-` aliases).
public enum KeyboardCommandCatalog {
    public static let all: [KeyboardCommandSpec] = {
        let entries: [KeyboardCommandSpec] = [
            cmd("t", .newWindow, "New Window"),
            chord(KeyboardChord(input: "[", command: true, shift: true), .prevWindow, "Previous Window"),
            chord(KeyboardChord(input: "]", command: true, shift: true), .nextWindow, "Next Window"),
            cmd("]", .nextPane, "Next Pane"),
            cmd("d", .splitVertical, "Split Right"),
            cmd("|", .splitVertical, "Split Right"),
            chord(KeyboardChord(input: "d", command: true, shift: true), .splitHorizontal, "Split Down"),
            cmd("-", .splitHorizontal, "Split Down"),
            cmd("k", .clearScreen, "Clear Screen"),
            cmd("c", .copy, "Copy"),
            cmd("v", .paste, "Paste"),
            chord(KeyboardChord(input: "n", command: true, shift: true), .newConnection, "New Connection"),
            chord(KeyboardChord(input: "r", command: true, shift: true), .reconnect, "Reconnect"),
            chord(KeyboardChord(input: "w", command: true, shift: true), .disconnect, "Disconnect"),
            chord(KeyboardChord(input: "p", command: true, shift: true), .openLauncher, "Macro Launcher"),
            cmd(",", .settings, "Settings"),
            cmd("?", .tips, "Tips & Gestures"),
        ]
        return entries
    }()

    /// The entries the App registers as its own shortcuts: everything except `⌘C` and
    /// `⌘V`, and, while tmux is not on screen, the tmux-only ones (so the ⌘-hold overlay
    /// lists only what works). `⌘C`/`⌘V` stay with UIKit's standard `copy:`/`paste:` on
    /// the terminal view, and a system paste reads the clipboard without iOS's "Allow
    /// Paste" prompt, which an app shortcut reading `UIPasteboard` itself triggers. The
    /// full `all` list still feeds the Tips and Settings shortcut tables.
    public static func appRegistered(tmuxOnScreen: Bool) -> [KeyboardCommandSpec] {
        all.filter { spec in
            spec.command != .copy && spec.command != .paste
                && (tmuxOnScreen || !spec.command.requiresTmux)
        }
    }

    /// The entries Tips and Settings > Keyboard & Shortcuts list, in catalog order. `tmuxOnScreen`:
    /// true shows every shortcut, false hides the tmux-only ones, and nil (Settings
    /// opened with no session) shows them all too, since they will apply once a tmux
    /// session is on screen.
    public static func listed(tmuxOnScreen: Bool?) -> [KeyboardCommandSpec] {
        guard tmuxOnScreen == false else { return all }
        return all.filter { !$0.command.requiresTmux }
    }

    /// Resolves an incoming chord to its action, or nil if unbound.
    public static func command(for chord: KeyboardChord) -> KeyboardCommand? {
        all.first { $0.chord == chord }?.command
    }

    private static func cmd(_ input: String, _ command: KeyboardCommand, _ title: String) -> KeyboardCommandSpec {
        KeyboardCommandSpec(chord: KeyboardChord(input: input, command: true), command: command, title: title)
    }

    private static func chord(_ chord: KeyboardChord, _ command: KeyboardCommand, _ title: String) -> KeyboardCommandSpec {
        KeyboardCommandSpec(chord: chord, command: command, title: title)
    }
}
