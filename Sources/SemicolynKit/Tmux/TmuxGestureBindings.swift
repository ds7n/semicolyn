// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// The plain-tmux launch: the command that creates (or reuses) the user's tmux session
/// and attaches the app to it through a grouped session of its own, plus the markers it
/// prints. Gestures do not go through the launch: they are tmux commands sent over the
/// control connection (`TmuxControlCommands.swift`).

/// Printed by the launch script before attaching. It proves the remote shell actually
/// EXECUTED the launch (the Mosh cold-reattach liveness signal). The script prints it via
/// `F="SEMICOLYN_%s\r";printf $F LAUNCH`, so the shell's echo of the typed command never
/// contains this exact string.
public let plainTmuxLaunchSentinel = "SEMICOLYN_LAUNCH"

/// Whether accumulated launch output contains the executed launch sentinel.
public func containsPlainTmuxLaunchSentinel(_ output: String) -> Bool {
    output.contains(plainTmuxLaunchSentinel)
}

/// Printed by both launches when the app's tmux client ends (detached, or the session
/// closed), via `printf $F END`, so the script text never contains it. Under Mosh the
/// client holds the alternate screen, so this is the only sign that the tmux title the
/// app trusts for the learning pause no longer speaks for the screen
/// (`TmuxTitleTrust.noteTmuxEnded()`). Not secret: printing it merely pauses learning
/// until the next title in `tmuxTitlesFormat`.
public let plainTmuxEndedMarker = "SEMICOLYN_END"

/// Finds `plainTmuxEndedMarker` in a stream of output chunks, including across a chunk
/// boundary, keeping only the few bytes a split marker needs.
public struct TmuxEndedMarkerScanner: Sendable {
    private var tail: [UInt8] = []
    private static let marker = Array(plainTmuxEndedMarker.utf8)

    public init() {}

    /// Whether the marker ends inside `chunk` (or starts in an earlier one).
    public mutating func scan<C: Collection>(_ chunk: C) -> Bool where C.Element == UInt8 {
        let window = tail + chunk
        let marker = Self.marker
        var found = false
        if window.count >= marker.count {
            for start in 0...(window.count - marker.count)
            where window[start] == marker[0] && window[start..<(start + marker.count)].elementsEqual(marker) {
                found = true
                break
            }
        }
        tail = found ? [] : Array(window.suffix(marker.count - 1))
        return found
    }
}

/// Printed by the DIRECT launch (`plainTmuxDirectLaunchCommand`) when `tmux` is not on
/// the non-interactive `PATH`, right before it `exec`s the user's login shell:
/// `SEMICOLYN_NOTMUX_<nonce>`, with this connection's nonce. Tells the app to retry with
/// the in-band launch in that shell, whose rc files may add tmux to `PATH`. Printed via
/// `printf "SEMICOLYN_%s_%s\n" NOTMUX <nonce>`, so the script text itself never contains
/// it, and the nonce keeps the bare word (e.g. in this repo's source on screen) from
/// matching.
public func plainTmuxNoTmuxMarker(nonce: String) -> String { "SEMICOLYN_NOTMUX_" + nonce }

/// Whether `output` contains `plainTmuxNoTmuxMarker(nonce:)` as a whole token: followed by
/// a non-alphanumeric character or the end, so a longer nonce sharing this prefix does not
/// match.
public func containsPlainTmuxNoTmuxMarker(_ output: String, nonce: String) -> Bool {
    let marker = plainTmuxNoTmuxMarker(nonce: nonce)
    var searchFrom = output.startIndex
    while let r = output.range(of: marker, range: searchFrom..<output.endIndex) {
        guard r.upperBound < output.endIndex else { return true }
        let next = output.unicodeScalars[r.upperBound]
        let alnum = (next >= "a" && next <= "z") || (next >= "A" && next <= "Z") || (next >= "0" && next <= "9")
        if !alnum { return true }
        searchFrom = r.upperBound
    }
    return false
}

/// A tmux window id as `#{window_id}` prints it: `@` and 1 to 9 digits. The launch
/// types it unquoted, so only a valid id is ever used.
public func isValidTmuxWindowID(_ id: String) -> Bool {
    let scalars = id.unicodeScalars
    guard scalars.first == "@", (2...10).contains(scalars.count) else { return false }
    return scalars.dropFirst().allSatisfy { $0 >= "0" && $0 <= "9" }
}

/// Between the base session's name and the app session's id in the session the app
/// attaches to (`main-mobile-4182`); `tmux ls` on the desktop shows it while attached.
/// The id is the launching shell's PID for the typed launch, and the connection's
/// launch nonce for the direct launch (so the app knows the name, for the control
/// channel).
public let tmuxMobileSessionInfix = "-mobile-"

/// The app session's name for a direct launch: `<base>-mobile-<nonce>`, or nil when
/// `base` fails `isValidTmuxSessionName` or `nonce` fails `isValidMoshLaunchNonce` (so
/// a bad input is refused, never trapped on). Every name it returns passes
/// `isValidTmuxMobileSessionName`.
public func tmuxMobileSessionName(base: String, nonce: String) -> String? {
    guard isValidTmuxSessionName(base), isValidMoshLaunchNonce(nonce) else { return nil }
    return base + tmuxMobileSessionInfix + nonce
}

/// The base session of an app session name (`work` for `work-mobile-Ab12`), or nil
/// when `name` is not one. An app session name is a valid base
/// (`isValidTmuxSessionName`, at most `maxTmuxSessionNameLength`), then
/// `tmuxMobileSessionInfix`, then a valid id (`isValidMoshLaunchNonce`: 1 to 16 ASCII
/// letters and digits; the direct launch's nonce or the typed launch's shell PID). So
/// it can be up to 16 characters longer than a base, and it is checked by this rule,
/// never by the base rule. The id has no hyphen and the infix ends in one, so the id is
/// everything after the last hyphen; a base may itself contain the infix.
public func tmuxMobileSessionBase(_ name: String) -> String? {
    guard let lastHyphen = name.lastIndex(of: "-") else { return nil }
    let head = name[...lastHyphen]
    let id = String(name[name.index(after: lastHyphen)...])
    guard head.hasSuffix(tmuxMobileSessionInfix), isValidMoshLaunchNonce(id) else { return nil }
    let base = String(head.dropLast(tmuxMobileSessionInfix.count))
    return isValidTmuxSessionName(base) ? base : nil
}

/// Whether `name` is an app session name (`<base>-mobile-<id>`, see
/// `tmuxMobileSessionBase`): only such a name is ever put into a control command, so a
/// validated one is safe to interpolate unquoted (letters, digits, `-`, `_`).
public func isValidTmuxMobileSessionName(_ name: String) -> Bool {
    tmuxMobileSessionBase(name) != nil
}

/// The one attached app session of `base` in a `list-sessions -F
/// '#{session_name} #{session_attached}'` listing, or nil when there is none or more
/// than one (ambiguous: another device is attached too). For a cold resume, where
/// the launch nonce is no longer known. Only names that pass
/// `isValidTmuxMobileSessionName` with exactly this base count, so a discovered name is
/// always safe to put into a command, and another base's app session (`work-mobile-a`'s
/// own `work-mobile-a-mobile-b`) never matches `work`.
public func attachedMobileSession(in listing: [String], base: String) -> String? {
    let matches = listing.compactMap { line -> String? in
        let parts = line.split(separator: " ")
        guard parts.count == 2, let attached = Int(parts[1]), attached > 0 else { return nil }
        let name = String(parts[0])
        guard tmuxMobileSessionBase(name) == base else { return nil }
        return name
    }
    return matches.count == 1 ? matches[0] : nil
}

/// A one-shot SSH command that retires an app session left behind when its Mosh
/// connection could not be resumed (the app was killed before it saved Mosh's state):
/// it kills the mosh-server that owns each client of `mobileSession` (client, then
/// its launch shell, then mosh-server; only a process named `mosh-server` is
/// killed), then kills the session itself, since `destroy-unattached` was seen not
/// to fire reliably (device 2026-12-19). Prints `SEMICOLYN_CLEANUP <pids|none>`.
/// Nil for a name that is not an app session (`isValidTmuxMobileSessionName`:
/// `<base>-mobile-<nonce>`), so it can never target the user's own sessions. Wrapped in
/// `sh -c` with no inner single quote, so the login shell's flavour does not matter.
public func staleMobileSessionCleanupCommand(mobileSession: String) -> String? {
    guard isValidTmuxMobileSessionName(mobileSession) else { return nil }
    return "sh -c 'M=\(mobileSession);K=;for p in $(tmux list-clients -t \"=$M\" -F \"#{client_pid}\" 2>/dev/null);do "
        + "s=$(ps -o ppid= -p \"$p\" 2>/dev/null);m=$(ps -o ppid= -p $s 2>/dev/null);"
        + "[ \"$(ps -o comm= -p $m 2>/dev/null)\" = mosh-server ]&&kill $m&&K=\"$K $m\";done;"
        + "tmux kill-session -t \"=$M\" 2>/dev/null;echo \"SEMICOLYN_CLEANUP ${K:-none}\"'"
}

/// The tmux format for a window's id (`@14`).
private let tmuxWindowIDFormat = "#{window_id}"

/// The longest a typed launch may be: one byte under the 1024-byte MAX_CANON line.
public let maxTypedTmuxLaunchBytes = 1023

/// The one-line command that launches plain tmux.
///
/// Wrapped in `sh -c '...'` so it behaves the same under any login shell (bash/zsh/fish).
/// SSH runs it as the exec command; Mosh's fallback path TYPES it into an interactive
/// shell, whose line is capped at 1024 bytes (MAX_CANON): it always fits, with room to
/// spare (the longest name and window id come to under 500 bytes; pinned by a test).
/// Every tmux client spawn delays the first paint, so it starts three: `new -d`
/// (creates `$S`; fails harmlessly, silenced, when it exists), `display` (reads `$S`'s
/// current window) and the final `tmux new` that attaches. It:
/// 1. prints `plainTmuxLaunchSentinel`;
/// 2. if tmux is not on `PATH`, `exec tmux` so the shell prints ONE `tmux: not found`
///    line (what `TmuxLaunchProbe` classifies as missing) and exits;
/// 3. creates `$S` detached unless it exists, then reads its current window into `W`
///    (`display` cannot tell whether `$S` exists: with its target missing it falls back
///    to another session and still succeeds);
/// 4. attaches through a session of its own grouped with `$S` (same windows, its own
///    current window), so switching windows on the phone never moves a desktop attached
///    to `$S`. See `plainTmuxAttach`;
/// 5. once that tmux client ends, prints `plainTmuxEndedMarker` and exits, back to the
///    shell it was typed into.
///
/// Step 3 is `plainTmuxSessionScript` and step 4 is `plainTmuxAttach`, both shared
/// verbatim with `plainTmuxDirectLaunchCommand`.
///
/// - Parameters:
///   - sessionName: passed `isValidTmuxSessionName` (letters, digits, `-`, `_` only), so
///     it is safe to interpolate unquoted. Enforced here; every caller also validates.
///   - restoreWindow: the window the app last showed for this host and session
///     (`#{window_id}`), selected after attaching; nil or invalid opens on `$S`'s
///     current window.
///   - mobileID: names the app's session `<session>-mobile-<mobileID>`, so the control
///     connection can target it; must pass `isValidMoshLaunchNonce`. Nil uses the
///     launching shell's PID (`$$`), found later by `attachedMobileSession`.
public func plainTmuxLaunchCommand(sessionName: String, restoreWindow: String? = nil,
                                   mobileID: String? = nil) -> String {
    precondition(isValidTmuxSessionName(sessionName),
                 "plainTmuxLaunchCommand: session name must pass isValidTmuxSessionName")
    if let mobileID {
        precondition(isValidMoshLaunchNonce(mobileID), "plainTmuxLaunchCommand: invalid mobileID")
    }
    let id = mobileID ?? "$$"
    let attach = plainTmuxAttach(selecting: plainTmuxAttachTargets(restoreWindow: restoreWindow))
    return #"sh -c 'S=\#(sessionName);F="SEMICOLYN_%s\r";printf $F LAUNCH;command -v tmux >/dev/null||exec tmux;\#(plainTmuxSessionScript(mobileID: id));\#(attach);printf $F END'"#
}

/// The windows the attach selects, in order: `$W` (`$S`'s current window), then the
/// valid `restoreWindow` (a closed one fails last, leaving `$W`).
private func plainTmuxAttachTargets(restoreWindow: String?) -> [String] {
    guard let window = restoreWindow, isValidTmuxWindowID(window) else { return ["$W"] }
    return ["$W", window]
}

/// Attaches the app to `$S` through a session of its own, grouped with `$S`
/// (`new -t`): the two share every window, but each has its own current window, so
/// switching windows on the phone never moves a desktop attached to `$S`, and a window
/// opened on either side shows on both. Named `$M` (`$S` + `tmuxMobileSessionInfix` +
/// the shell's PID). Then, in the same chain (it runs in the new session):
/// - `destroy-unattached on`: the session goes away when its client detaches or exits;
///   the windows live on in `$S`;
/// - `set-titles` with `tmuxTitlesFormat`, on this session only (never `-g`): the app
///   reads it for the learning pause (privacy P-M6) and to remember the window;
/// - the status bar names `$S`, not `$M`: `set -F` copies the
///   effective `status-left` onto this session with its `#{session_name}` and `#S`
///   replaced by `$S` (the group's name), so `[work]` shows instead of
///   `[work-mobile-1234]`. Only this session's option changes; `$S`, the global
///   value and a desktop's status bar are untouched;
/// - `selectw -t "=$M:<window>"` for each of `targets`, in order and LAST (tmux stops a
///   `\;` chain at a failing command, and a window closed since fails). A new grouped
///   session opens on its LOWEST window, so `$W` returns it to `$S`'s current one; the
///   restore then picks the window the app last showed. Both name `$M`, so only this
///   session moves, never `$S` or another session holding the same window.
/// The user's `window-size` is left alone. Contains no single quote. `$M` and `$S` are
/// left unquoted where they stand alone (letters, digits, `-`, `_`); a target with a
/// window id is quoted.
private func plainTmuxAttach(selecting targets: [String]) -> String {
    let selects = targets.map { #" \; selectw -t "=$M:\#($0)""# }.joined()
    let status = #" \; set -F status-left "\#(tmuxBaseNameStatusLeft)""#
    return #"tmux new -t =$S -s $M \; set destroy-unattached on \; set set-titles on \; set set-titles-string "\#(tmuxTitlesFormat)""# + status + selects
}

/// The `set -F status-left` value for the app's session: tmux's `s/regex/replacement/`
/// modifier over the effective `status-left`, replacing `#{session_name}` and its `#S`
/// shorthand with `$S` (expanded by the shell; the name is letters, digits, `-`, `_`).
/// `[#]` and `[{]` match the characters literally: a bare `#` in a format starts a
/// directive. Verified on tmux 3.4.
private let tmuxBaseNameStatusLeft = "#{s/[#]([{]session_name.|S)/$S/:status-left}"

/// The DIRECT launch: the same tmux launch, run by mosh-server as its session command
/// (`mosh-server new ... -- <this>`) instead of being typed into the user's login shell,
/// so the interactive shell's startup and the echoed launch line never appear. Same
/// sentinel and session create (`plainTmuxSessionScript`) as
/// `plainTmuxLaunchCommand`. Differences, because there is no interactive shell behind it:
/// - tmux not on `PATH` (a non-interactive `PATH` can lack the user's rc additions):
///   prints `plainTmuxNoTmuxMarker(nonce:)` and `exec`s the login shell (`"${SHELL:-sh}" -l`), so
///   the user gets their normal shell and the app can retry the in-band launch there;
/// - after the attach (and `plainTmuxEndedMarker`, as in the typed launch) it `exec`s the
///   login shell, so detaching or exiting tmux leaves the user at their shell (as the
///   typed launch does) instead of ending the Mosh session.
///
/// Contains no single quote of its own, so it survives the login shell's parse of the
/// joined mosh-server command exactly as the typed launch does.
///
/// - Precondition: `sessionName` passed `isValidTmuxSessionName` (see
///   `plainTmuxLaunchCommand`) and `nonce` passed `isValidMoshLaunchNonce` (letters and
///   digits only, 1...16), so both are safe to interpolate unquoted. An invalid
///   `restoreWindow` is ignored. Not typed, so no line cap applies: it always selects
///   `$S`'s current window, then the restore.
public func plainTmuxDirectLaunchCommand(sessionName: String, nonce: String,
                                         restoreWindow: String? = nil) -> String {
    precondition(isValidTmuxSessionName(sessionName),
                 "plainTmuxDirectLaunchCommand: session name must pass isValidTmuxSessionName")
    precondition(isValidMoshLaunchNonce(nonce),
                 "plainTmuxDirectLaunchCommand: nonce must pass isValidMoshLaunchNonce")
    let loginShell = #"exec "${SHELL:-sh}" -l"#
    return #"sh -c 'S=\#(sessionName);F="SEMICOLYN_%s\r";printf $F LAUNCH;command -v tmux >/dev/null||{ printf "SEMICOLYN_%s_%s\n" NOTMUX \#(nonce);\#(loginShell);};\#(plainTmuxSessionScript(mobileID: nonce));\#(plainTmuxAttach(selecting: plainTmuxAttachTargets(restoreWindow: restoreWindow)));printf $F END;\#(loginShell)'"#
}

/// The launch body shared by both launch variants: name the app's session `M`, create
/// `$S` if absent and read its current window into `W` (up to but excluding the
/// attach). Expects `S` set and tmux on `PATH`; contains no single quote.
private func plainTmuxSessionScript(mobileID: String = "$$") -> String {
    #"M=$S\#(tmuxMobileSessionInfix)\#(mobileID);tmux new -d -s $S 2>/dev/null;W=$(tmux display -p -t =$S: "\#(tmuxWindowIDFormat)")"#
}
