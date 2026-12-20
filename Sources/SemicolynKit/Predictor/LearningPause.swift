// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// Why predictor learning is paused (privacy audit P-M6 part 2). While paused the
/// engine records and harvests nothing; suggestions still show.
///
/// Plain tmux keeps the outer terminal on the alternate screen all session, so under
/// tmux the pause is read from the window title our launch configures
/// (`tmuxTitlesFormat`); without tmux it follows the terminal's own alternate screen.
public enum LearningPause: Equatable, Sendable {
    /// The active tmux pane is on its alternate screen (vim, less, htop, ...).
    case fullScreen(command: String)
    /// The active tmux pane runs a REPL from `replCommands` (REPLs mostly stay on the
    /// normal screen, so the suffix alone misses them).
    case repl(command: String)
    /// No tmux: the terminal itself is on the alternate screen.
    case altScreen
    /// "Show suggestions" is off: the strip is hidden, so nothing may be learned from
    /// typing the user cannot see being learned.
    case suggestionsOff

    /// Short kind label for decision-line logging.
    public var logKind: String {
        switch self {
        case .fullScreen: return "fullScreen"
        case .repl:       return "repl"
        case .altScreen:  return "altScreen"
        case .suggestionsOff: return "suggestionsOff"
        }
    }

    /// The foreground command name the pause came from, nil for `.altScreen`.
    public var command: String? {
        switch self {
        case let .fullScreen(command), let .repl(command): return command
        case .altScreen, .suggestionsOff: return nil
        }
    }
}

/// Appended to the tmux title while the active pane is on its alternate screen, in the
/// format earlier app versions set (`learningPause(forTitle:)` still reads it).
public let tmuxFullScreenTitleSuffix = " (full screen)"

/// The `set-titles-string` the plain-tmux launch sets on the session it attaches to: the
/// window id (which marks the title as ours, `TmuxTitle`), then `+` while the active pane
/// is on its alternate screen or a space otherwise, then the active pane's command:
/// `@14 zsh`, `@14+vim`. Kept short: it is typed in the launch line. A session option, so
/// a desktop attached to the same session gets the same title.
public let tmuxTitlesFormat = "#{window_id}#{?alternate_on,+, }#{pane_current_command}"

/// A terminal title in `tmuxTitlesFormat`, split into its parts.
public struct TmuxTitle: Equatable, Sendable {
    /// The window on screen (`@14`).
    public let windowID: String
    /// The active pane is on its alternate screen (vim, less, htop, ...).
    public let fullScreen: Bool
    /// The active pane's command; may be empty.
    public let command: String

    public init(windowID: String, fullScreen: Bool, command: String) {
        self.windowID = windowID
        self.fullScreen = fullScreen
        self.command = command
    }

    /// Nil unless `title` starts with a valid window id followed by a space or `+`: a
    /// title our format did not produce (a program's own, or a session the app did not
    /// set up).
    public init?(_ title: String) {
        guard let separator = title.firstIndex(where: { $0 == " " || $0 == "+" }) else { return nil }
        let id = String(title[..<separator])
        guard isValidTmuxWindowID(id) else { return nil }
        windowID = id
        fullScreen = title[separator] == "+"
        command = String(title[title.index(after: separator)...])
    }
}

/// The window id of a title in `tmuxTitlesFormat`, or nil for any other title.
public func tmuxWindowID(fromTitle title: String) -> String? {
    TmuxTitle(title)?.windowID
}

/// REPLs whose input is not learned, as normalized by `normalizedReplName` (so the set
/// holds `python` for `python3.12` and `sqlite` for `sqlite3`).
public let replCommands: Set<String> = [
    "python", "ipython", "bpython", "node", "deno", "bun", "irb", "pry", "ghci",
    "lua", "r", "julia", "php", "psql", "mysql", "mariadb", "sqlite", "redis-cli",
    "mongosh", "mongo", "sqlplus", "cqlsh", "clickhouse-client",
]

/// The learning pause a tmux title (OSC 0/2) asks for. In `tmuxTitlesFormat`:
/// `.fullScreen` when it is marked full screen, `.repl` when its command is in
/// `replCommands` after normalization, otherwise nil. A title in the earlier format
/// (`tmuxFullScreenTitleSuffix`, no window id) reads the same way. A title neither
/// format produces (e.g. a program set its own) pauses nothing.
public func learningPause(forTitle title: String) -> LearningPause? {
    if let parsed = TmuxTitle(title) {
        if parsed.fullScreen { return .fullScreen(command: parsed.command) }
        return replCommands.contains(normalizedReplName(parsed.command)) ? .repl(command: parsed.command) : nil
    }
    if title.hasSuffix(tmuxFullScreenTitleSuffix) {
        return .fullScreen(command: String(title.dropLast(tmuxFullScreenTitleSuffix.count)))
    }
    guard replCommands.contains(normalizedReplName(title)) else { return nil }
    return .repl(command: title)
}

/// The tmux title as shown in the app: the command alone (window id and full-screen
/// mark dropped), or for any other title, `tmuxFullScreenTitleSuffix` stripped.
public func displayTitle(fromTmuxTitle title: String) -> String {
    if let parsed = TmuxTitle(title) { return parsed.command }
    guard title.hasSuffix(tmuxFullScreenTitleSuffix) else { return title }
    return String(title.dropLast(tmuxFullScreenTitleSuffix.count))
}

/// Whether the latest tmux title still describes what is on screen, so it may decide
/// the learning pause (privacy P-M6). Only the session the app launched sets titles in
/// this format: a client that ends up on another session sends none, and the last title
/// must not keep learning on there. Trusted after a title in `tmuxTitlesFormat`;
/// untrusted after any other title, and once the terminal leaves the alternate screen
/// (tmux exited or detached over SSH). The caller treats an untrusted title as no tmux
/// (`resolvedLearningPause(tmuxAttached:)`), so an alternate screen pauses learning.
/// Over Mosh the client itself holds the alternate screen, so the launch's
/// `plainTmuxEndedMarker` (`noteTmuxEnded()`) carries the end of tmux there. Not
/// detected: a `switch-client` inside tmux to a session that sets no titles.
public struct TmuxTitleTrust: Equatable, Sendable {
    /// Whether the latest title may decide the pause. False until the first title.
    public private(set) var trusted = false

    public init() {}

    /// A terminal title arrived.
    public mutating func noteTitle(_ title: String) {
        trusted = TmuxTitle(title) != nil
    }

    /// The app's tmux client ended (`plainTmuxEndedMarker` seen).
    public mutating func noteTmuxEnded() {
        trusted = false
    }

    /// The terminal entered (`true`) or left (`false`) its alternate screen.
    public mutating func noteAlternateScreen(_ on: Bool) {
        if !on { trusted = false }
    }
}

/// The pause in effect for a session. With suggestions off, learning is always paused
/// (`.suggestionsOff` wins over everything else). Otherwise, under tmux only the title
/// counts (the outer terminal is on the alternate screen all session); without tmux
/// only the terminal's alternate screen counts (titles are not ours, so REPLs there are
/// not detected).
public func resolvedLearningPause(tmuxAttached: Bool, titlePause: LearningPause?,
                                  alternateScreen: Bool,
                                  suggestionsShown: Bool) -> LearningPause? {
    if !suggestionsShown { return .suggestionsOff }
    if tmuxAttached { return titlePause }
    return alternateScreen ? .altScreen : nil
}

/// Lowercased, with trailing version characters (digits and dots) stripped:
/// `Python3.12` becomes `python`, `sqlite3` becomes `sqlite`.
private func normalizedReplName(_ command: String) -> String {
    var name = Substring(command.lowercased())
    while let last = name.last, last == "." || ("0"..."9").contains(last) {
        name = name.dropLast()
    }
    return String(name)
}
