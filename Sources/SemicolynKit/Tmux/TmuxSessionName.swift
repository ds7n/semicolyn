// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// The built-in tmux session name when neither the host nor Defaults sets one.
public let builtInTmuxSessionName = "semicolyn"

/// The longest valid session name, in characters. Mosh types the
/// plain-tmux launch into an interactive shell, whose line is capped at 1024 bytes
/// (MAX_CANON); the launch must fit with a name this long (`plainTmuxLaunchCommand`,
/// `maxTypedTmuxLaunchBytes`).
public let maxTmuxSessionNameLength = 29

/// Trims surrounding whitespace; returns nil for an empty/whitespace-only string
/// so a "cleared to blank" leaf resolves as unset (inherit).
public func normalizedTmuxSessionName(_ raw: String) -> String? {
    let trimmed = raw.trimmingCharacters(in: .whitespaces)
    return trimmed.isEmpty ? nil : trimmed
}

/// Whether an editor's session-name override is an error: set (not blank, since blank
/// means "inherit") but not a valid name. Shared by the host editor's Save gate and the
/// Connection Defaults inline warning. Judges the name as it is used: trimmed
/// (`normalizedTmuxSessionName`, as `resolveTmuxSessionName` does), so `"  work  "` is
/// not an error even though `isValidTmuxSessionName` rejects it untrimmed.
public func isInvalidTmuxSessionNameOverride(_ raw: String?) -> Bool {
    guard let raw, let name = normalizedTmuxSessionName(raw) else { return false }
    return !isValidTmuxSessionName(name)
}

/// A tmux session name is valid iff it is non-empty, at most
/// `maxTmuxSessionNameLength` characters, and every character is an ASCII letter,
/// digit, hyphen, or underscore. Nothing is trimmed: a name with surrounding
/// whitespace is invalid, so the string that passed is exactly the string a builder
/// interpolates (normalize first with `normalizedTmuxSessionName`). This rejects
/// tmux's forbidden `.`/`:`, whitespace, control chars, and every shell
/// metacharacter, so a validated name is always safe to interpolate into the
/// plain-tmux launch command (`S=<name>`, then `new -A -s $S`) and the control
/// commands (`-t =<name>:`).
public func isValidTmuxSessionName(_ name: String) -> Bool {
    let scalars = name.unicodeScalars
    guard (1...maxTmuxSessionNameLength).contains(scalars.count) else { return false }
    return scalars.allSatisfy { s in
        (s >= "a" && s <= "z") || (s >= "A" && s <= "Z")
            || (s >= "0" && s <= "9") || s == "-" || s == "_"
    }
}
