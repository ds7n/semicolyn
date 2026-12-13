// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only

/// One entry on the Tips & Gestures screen.
public struct Tip: Equatable, Sendable {
    public let title: String
    public let body: String
    public init(_ title: String, _ body: String) {
        self.title = title
        self.body = body
    }
}

/// The copy on Tips & Gestures, kept here (not in the view) so it can be checked against
/// the gesture rules it describes. The hardware shortcut list is separate
/// (`KeyboardCommandCatalog`).
public enum TipsCatalog {
    /// Touch gestures on the terminal and keybar.
    public static let touchGestures: [Tip] = [
        Tip("Scroll", "Drag up or down on the terminal. In tmux and full-screen programs the drag scrolls them."),
        Tip("Move the cursor or change pane",
            "Tap the terminal. At a shell prompt, a tap on the prompt line moves the cursor there. "
            + "In tmux, a tap moves to the next pane. A tap that brings the keyboard back does neither, "
            + "and the first tap of a double or triple tap never moves anything."),
        Tip("Switch tmux windows",
            "Swipe left or right on the terminal when the session has more than one tmux window. "
            + "A bar shows on the edge once the swipe is far enough to switch."),
        Tip("Select text",
            "Double-tap a word or triple-tap a line, then drag the handles. A triple-tap in tmux stops at the "
            + "pane's border. You can also touch and hold, then tap Select."),
        Tip("Copy and paste",
            "Touch and hold the terminal until the menu appears, then tap Copy or Paste. "
            + "With text selected, a two-finger tap or a tap on the selection opens the menu again."),
        Tip("Zoom a pane",
            "Touch and hold in tmux until the menu appears, then tap Zoom Pane. Do it again to unzoom."),
        Tip("Panes and windows",
            "In tmux, long-press Tab or the arrow pad for Split Right, Split Down, New Window, "
            + "Next Window, Previous Window, Zoom Pane and Close Pane."),
        Tip("Move the cursor by sliding",
            "Touch and hold the space bar, then slide. Slide slowly for single characters, faster to travel further."),
        Tip("Settings and the session menu",
            "Long-press Esc for about half a second. When the keybar is hidden, tap ≡ in the corner "
            + "(long-press ≡ to show the keyboard)."),
        Tip("Second characters", "Swipe a key up or down to type its second character."),
        Tip("Function keys", "Tap Fn for F1 to F12 once; tap it again to lock them on."),
        Tip("Hide the keyboard",
            "Add the Hide keyboard key in Settings > Keybar > Add. Tap the terminal to bring the keyboard back."),
        Tip("Text size", "Pinch the terminal. The size shows while you pinch."),
        Tip("Bell",
            "A bell from the server flashes a halo and gives a tap. Turn either off in "
            + "Settings > Terminal > Bell."),
    ]

    /// Keybar and suggestion settings.
    public static let keybarAndSuggestions: [Tip] = [
        Tip("Larger keys", "Settings > Keyboard & Shortcuts > Larger keys makes the keybar taller, with bigger text."),
        Tip("Suggestions",
            "The suggestion row learns from what you type on this device. Turn it off with Show suggestions, "
            + "or remove what it learned with Clear Learned Suggestions."),
        Tip("Hardware keyboard bar",
            "With a hardware keyboard connected, the keybar can shrink to Esc, the arrow pad, Control and Tab. "
            + "Tap Fn there to put F1 to F12 in the middle."),
    ]

    /// Hardware-keyboard conventions the app relies on iOS for.
    public static let hardwareKeyboard: [Tip] = [
        Tip("No Esc key?",
            "Most Magic Keyboards omit Esc. Map it in Settings → General → Keyboard → "
            + "Hardware Keyboard → Modifier Keys → Caps Lock → Escape."),
        Tip("Caps Lock as Control",
            "In the same Modifier Keys screen, map Caps Lock → Control to reach ⌃C and "
            + "friends without stretching."),
        Tip("Held modifiers",
            "Hold ⌃, ⌥, or ⇧ with a key; no sticky-tap dance like the on-screen keybar."),
        Tip("Copy & paste",
            "⌘C / ⌘V use the standard terminal copy-paste; the touch long-press menu still works too."),
        Tip("Third-party keyboards",
            "Keyboards such as Gboard or SwiftKey are off, because they can see everything you type, "
            + "including passwords. To allow one, turn on Settings > Suggestions & Privacy > "
            + "Allow third-party keyboards, then restart the app."),
    ]

    /// VoiceOver equivalents of the gestures above.
    public static let voiceOver: [Tip] = [
        Tip("Terminal actions",
            "With VoiceOver on, focus the terminal and swipe up or down to choose an action: Copy, Paste, "
            + "Select line, Select screen, scrolling, and in tmux the next and previous window and Zoom pane."),
        Tip("Keybar actions",
            "Each key is a labeled button. Swipe up or down on a key for its other actions, such as the "
            + "second characters, the pane menu on Tab and Settings on Esc."),
    ]
}
