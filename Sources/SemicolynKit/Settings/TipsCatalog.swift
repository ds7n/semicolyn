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
        Tip("Tap at a shell prompt",
            "Tap the prompt line to move the cursor there. A tap that only brings the keyboard back "
            + "moves nothing, and the first tap of a double or triple tap never moves the cursor."),
        Tip("Tap in tmux",
            "If tmux has its mouse on, a tap clicks the pane you tapped and selects it, even when it only "
            + "brings the keyboard back. If tmux's mouse is off, a tap moves to the next pane instead, "
            + "unless it only brought the keyboard back or starts a double or triple tap."),
        Tip("Tap in full-screen programs",
            "Programs that use the mouse, such as vim or htop, get a click where you tap."),
        Tip("Switch tmux windows",
            "Swipe left or right on the terminal when the session has more than one tmux window. "
            + "A bar shows on the edge once the swipe is far enough to switch."),
        Tip("Select text",
            "Double-tap a word or triple-tap a line, then drag the handles. A triple-tap in tmux stops at the "
            + "pane's border. Tapping outside the selection clears it; tapping inside opens the menu."),
        Tip("Touch and hold menu",
            "Touch and hold the terminal until the menu appears. It offers Select, Select All at a shell "
            + "prompt, Paste when the clipboard has text or an image, Insert Photo… and Zoom Pane in tmux. Once text is selected "
            + "the menu offers Copy. A two-finger tap also opens the menu for a selection."),
        Tip("Photos",
            "Paste a copied image, or touch and hold and tap Insert Photo…. The photo is uploaded to the host, "
            + "in ~/.cache/semicolyn, and its path is typed for you. Uploads older than a week are deleted."),
        Tip("Open an image",
            "Tap the path of an image file on the screen to see it full size. Pinch to zoom."),
        Tip("Zoom a pane",
            "Touch and hold in tmux until the menu appears, then tap Zoom Pane. Do it again to unzoom."),
        Tip("Panes and windows",
            "In tmux, long-press Tab or the arrow pad for Split Right, Split Down, New Window, "
            + "Next Window, Previous Window, Zoom Pane and Close Pane."),
        Tip("Arrow pad",
            "Swipe the pad in a direction to send that arrow key. Keep holding to repeat; the farther you "
            + "swipe, the faster it repeats. It has no tap."),
        Tip("Control, Alt and Shift",
            "Tap the Control key to arm Control for the next key. Swipe it up to arm Alt or down to arm Shift. "
            + "An armed key is outlined."),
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
            "A bell from the server flashes a halo and gives a tap. Turn either off, or have VoiceOver "
            + "announce it, in Settings > Terminal > Bell."),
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
            "With VoiceOver on, focus the terminal and swipe up or down to choose an action. At a shell "
            + "prompt: Copy (once text is selected), Select all, Insert photo and Paste (when the clipboard has text or an image). "
            + "In tmux, full-screen programs and Mosh: Select line and Select screen instead of Select all, "
            + "Scroll up and Scroll down, and in tmux Next window, Previous window and Zoom pane."),
        Tip("Keybar actions",
            "Each key is a labeled button. Swipe up or down on a key for its other actions, such as the "
            + "second characters, the pane menu on Tab and Settings on Esc."),
        Tip("Bell announcement", "Turn on Settings > Terminal > Bell > Announce with VoiceOver to hear \"Bell\"."),
    ]
}
