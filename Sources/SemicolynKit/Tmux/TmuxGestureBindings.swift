// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// Private tmux key bindings that drive plain-tmux gestures without knowing the user's
/// own keybindings. The launch command (`plainTmuxLaunchCommand`) teaches the tmux server
/// a made-up escape sequence per action (`user-keys[N]`) and binds the matching `UserN`
/// key in the root table to the action's command; a gesture then writes the sequence and
/// tmux runs the command. Nothing is written to disk; the bindings live in the running
/// server until it exits. See spec 2026-09-25-tmux-private-gesture-bindings-design.
public extension TmuxAction {
    /// The PREFERRED `user-keys[N]` slot and `UserN` key for this action. Contiguous
    /// 900...909 in `allCases` order: the launch script derives each slot from the
    /// action's position in its `for` list, which is built from `allCases`. If the user
    /// already holds this slot, the launch binds `fallbackBindingSlot` instead.
    var bindingSlot: Int {
        switch self {
        case .splitHorizontal: return 900
        case .splitVertical:   return 901
        case .closePane:       return 902
        case .newWindow:       return 903
        case .zoom:            return 904
        case .nextWindow:      return 905
        case .previousWindow:  return 906
        case .cyclePane:       return 907
        case .scrollUp:        return 908
        case .scrollDown:      return 909
        }
    }

    /// The slot the launch claims when `bindingSlot` holds a user value: 100 below the
    /// preferred slot, so contiguous 800...809 in `allCases` order. It is registered with
    /// the SAME `gestureSequence`, so the app sends one sequence whichever slot holds it.
    var fallbackBindingSlot: Int { bindingSlot - 100 }

    /// The private escape sequence for this action: `ESC [ <9000 + bindingSlot> ~`, e.g.
    /// `ESC [ 9900 ~`. It depends only on the PREFERRED slot number, even when the
    /// launch registered it in `fallbackBindingSlot`. Real keys only use small numbers in
    /// this form (<= 34, plus 200/201 for bracketed paste), so no keypress produces these.
    /// Must reach tmux in ONE transport write: tmux does not match the sequence if its
    /// bytes are split.
    var gestureSequence: [UInt8] { Array("\u{1b}[\(9000 + bindingSlot)~".utf8) }
}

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

/// The app session's name for a direct launch: `<base>-mobile-<nonce>`.
/// - Precondition: `base` passed `isValidTmuxSessionName`, `nonce` passed
///   `isValidMoshLaunchNonce`.
public func tmuxMobileSessionName(base: String, nonce: String) -> String {
    precondition(isValidTmuxSessionName(base), "tmuxMobileSessionName: invalid base")
    precondition(isValidMoshLaunchNonce(nonce), "tmuxMobileSessionName: invalid nonce")
    return base + tmuxMobileSessionInfix + nonce
}

/// The one attached app session of `base` in a `list-sessions -F
/// '#{session_name} #{session_attached}'` listing, or nil when there is none or more
/// than one (ambiguous: another device is attached too). For a cold resume, where
/// the launch nonce is no longer known.
public func attachedMobileSession(in listing: [String], base: String) -> String? {
    let prefix = base + tmuxMobileSessionInfix
    let matches = listing.compactMap { line -> String? in
        let parts = line.split(separator: " ")
        guard parts.count == 2, let attached = Int(parts[1]), attached > 0 else { return nil }
        let name = String(parts[0])
        guard name.hasPrefix(prefix), name.count > prefix.count else { return nil }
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
/// Nil for a name that is not an app session (`<base>-mobile-<nonce>`), so it can
/// never target the user's own sessions. Wrapped in `sh -c` with no inner single
/// quote, so the login shell's flavour does not matter.
public func staleMobileSessionCleanupCommand(mobileSession: String) -> String? {
    guard isValidTmuxSessionName(mobileSession),
          let range = mobileSession.range(of: tmuxMobileSessionInfix),
          range.lowerBound > mobileSession.startIndex,
          isValidMoshLaunchNonce(String(mobileSession[range.upperBound...]))
    else { return nil }
    return "sh -c 'M=\(mobileSession);K=;for p in $(tmux list-clients -t \"=$M\" -F \"#{client_pid}\" 2>/dev/null);do "
        + "s=$(ps -o ppid= -p \"$p\" 2>/dev/null);m=$(ps -o ppid= -p $s 2>/dev/null);"
        + "[ \"$(ps -o comm= -p $m 2>/dev/null)\" = mosh-server ]&&kill $m&&K=\"$K $m\";done;"
        + "tmux kill-session -t \"=$M\" 2>/dev/null;echo \"SEMICOLYN_CLEANUP ${K:-none}\"'"
}

/// The tmux format for a window's id (`@14`).
private let tmuxWindowIDFormat = "#{window_id}"

/// The longest a typed launch may be: one byte under the 1024-byte MAX_CANON line.
public let maxTypedTmuxLaunchBytes = 1023

/// The one-line command that launches plain tmux with the private gesture bindings.
///
/// Wrapped in `sh -c '...'` so it behaves the same under any login shell (bash/zsh/fish).
/// SSH runs it as the exec command (`typed: false`); Mosh's fallback paths TYPE it into
/// an interactive shell (`typed: true`), whose line is capped at 1024 bytes (MAX_CANON).
/// Every tmux client spawn delays the first paint, so it starts at most FIVE:
/// `new -d` (creates `$S`; fails harmlessly, silenced, when it exists), `display` (reads
/// `$S`'s current window), one `show -s user-keys` that reads every slot, one call
/// carrying all the `bind` commands (chained with `\;`), and the final `tmux new`
/// that attaches. It:
/// 1. prints `plainTmuxLaunchSentinel`;
/// 2. if tmux is not on `PATH`, `exec tmux` so the shell prints ONE `tmux: not found`
///    line (what `TmuxLaunchProbe` classifies as missing) and exits;
/// 3. creates `$S` detached unless it exists, then reads its current window into `W`
///    (`display` cannot tell whether `$S` exists: with its target missing it falls back
///    to another session and still succeeds), so bindings go onto an already-running
///    server too (e.g. one started from a laptop);
/// 4. for each action, tries the preferred slot `user-keys[900+i]`, then the fallback
///    `user-keys[800+i]`, and claims the first one that is empty or already ours (value
///    ends in `[<9900+i>~`): it registers the sequence there and binds `User<slot>` to
///    the action's command. A slot the user already uses is left untouched. Only if BOTH
///    slots are user-occupied is the action unbound, and then its raw sequence reaches
///    the foreground program in the pane. Re-running is idempotent (re-setting a slot
///    that is already ours is harmless and costs no extra spawn). Each slot is decided
///    in pure sh from ITS OWN `user-keys[N]` line of the single `show` output (matched
///    as newline + key + space, then cut at the next newline; tmux escapes newlines in
///    values), never by a glob over the whole multi-line output, where another slot's
///    line could make a user-occupied slot look like ours. An explicitly empty slot
///    (shown as `''`) counts as empty, and our value counts as ours whether `show`
///    prints it bare (tmux 3.4) or wrapped in double quotes (`[<9900+i>~"` suffix). If the `show` fails, no bindings are attempted;
/// 5. runs the collected `set`/`bind` commands in ONE tmux call, ignoring its failure,
///    so a failed bind costs gestures, never the session;
/// 6. ALWAYS runs `plainTmuxAttach`: attaches through a session of its own grouped
///    with `$S` (same windows, its own current window), so switching windows on the
///    phone never moves a desktop attached to `$S`. See `plainTmuxAttach`;
/// 7. once that tmux client ends, prints `plainTmuxEndedMarker` and exits, back to the
///    shell it was typed into.
///
/// Steps 3 to 5 are `plainTmuxBindingsScript` and step 6 is `plainTmuxAttach`, both
/// shared verbatim with `plainTmuxDirectLaunchCommand`.
///
/// - Parameters:
///   - sessionName: passed `isValidTmuxSessionName` (letters, digits, `-`, `_` only), so
///     it is safe to interpolate unquoted. Enforced here; every caller also validates.
///   - restoreWindow: the window the app last showed for this host and session
///     (`#{window_id}`), selected after attaching; nil or invalid opens on `$S`'s
///     current window.
///   - typed: the command is typed into a shell, so it must fit
///     `maxTypedTmuxLaunchBytes`. When the full attach does not fit, the launch keeps
///     the restore and drops the current-window step (a window closed since then opens
///     on the lowest window); failing that, keeps only the current-window step; failing
///     that (the longest names), selects nothing and opens on the lowest window. It
///     never sets the status-bar name, so tmux's status bar shows the app session's own
///     name (`<session>-mobile-<pid>`); an untyped launch shows the session's name.
public func plainTmuxLaunchCommand(sessionName: String, restoreWindow: String? = nil,
                                   typed: Bool = true) -> String {
    precondition(isValidTmuxSessionName(sessionName),
                 "plainTmuxLaunchCommand: session name must pass isValidTmuxSessionName")
    func build(_ targets: [String], _ baseName: Bool) -> String {
        #"sh -c 'S=\#(sessionName);F="SEMICOLYN_%s\r";printf $F LAUNCH;command -v tmux >/dev/null||exec tmux;\#(plainTmuxBindingsScript());\#(plainTmuxAttach(selecting: targets, showsBaseName: baseName));printf $F END'"#
    }
    let targetSets = plainTmuxAttachTargets(restoreWindow: restoreWindow)
    guard typed else { return build(targetSets[0], true) }
    // The status-bar name costs 69 bytes and never fits the typed line (even a
    // one-letter session name leaves 23 spare), so the typed launch goes without it.
    for targets in targetSets {
        let command = build(targets, false)
        if command.utf8.count <= maxTypedTmuxLaunchBytes { return command }
    }
    return build(targetSets[targetSets.count - 1], false)
}

/// The windows the attach selects, best first: `$W` (`$S`'s current window) then the
/// valid `restoreWindow` (a closed one fails last, leaving `$W`); for a tight line, the
/// restore alone, then `$W` alone, then none (the lowest window).
private func plainTmuxAttachTargets(restoreWindow: String?) -> [[String]] {
    guard let window = restoreWindow, isValidTmuxWindowID(window) else { return [["$W"], []] }
    return [["$W", window], [window], ["$W"], []]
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
/// - when `showsBaseName`, the status bar names `$S`, not `$M`: `set -F` copies the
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
/// left unquoted where they stand alone (letters, digits, `-`, `_`; `IFS` is `@`); a
/// target with a window id is quoted, since `IFS=@` would split it.
private func plainTmuxAttach(selecting targets: [String], showsBaseName: Bool) -> String {
    let selects = targets.map { #" \; selectw -t "=$M:\#($0)""# }.joined()
    let status = showsBaseName ? #" \; set -F status-left "\#(tmuxBaseNameStatusLeft)""# : ""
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
/// sentinel, session create and binding body (`plainTmuxBindingsScript`) as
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
    return #"sh -c 'S=\#(sessionName);F="SEMICOLYN_%s\r";printf $F LAUNCH;command -v tmux >/dev/null||{ printf "SEMICOLYN_%s_%s\n" NOTMUX \#(nonce);\#(loginShell);};\#(plainTmuxBindingsScript(mobileID: nonce));\#(plainTmuxAttach(selecting: plainTmuxAttachTargets(restoreWindow: restoreWindow)[0], showsBaseName: true));printf $F END;\#(loginShell)'"#
}

/// The launch body shared by both launch variants: name the app's session `M`, create
/// `$S` if absent and read its current window into `W`, then claim a slot and bind
/// each action in ONE ignored-failure tmux call (steps 3 to 5 of
/// `plainTmuxLaunchCommand`, up to but excluding the attach). Expects `S` set and tmux
/// on `PATH`; contains no single quote.
///
/// Each action's `arguments` ride the `for` list as ONE shell word joined with `@`
/// (double-quoted when it has a space or `#`), and `IFS=@` splits `$c` back into those
/// arguments at the `bind`, so an argument may itself contain spaces (the scroll
/// bindings' inner command string). `set -f` keeps the `?` in a format from globbing.
private func plainTmuxBindingsScript(mobileID: String = "$$") -> String {
    let commands = TmuxAction.allCases
        .map { action -> String in
            let word = action.arguments.joined(separator: "@")
            return word.contains(" ") || word.contains("#") ? "\"\(word)\"" : word
        }
        .joined(separator: " ")
    return #"M=$S\#(tmuxMobileSessionInfix)\#(mobileID);tmux new -d -s $S 2>/dev/null;W=$(tmux display -p -t =$S: "\#(tmuxWindowIDFormat)");E=$(printf "\033");Q=$(printf "\047");N=$(printf "\nx");N=${N%x};set --;IFS=@;set -f;i=0;U=$N$(tmux show -s user-keys)&&for c in \#(commands);do k=$((9900+i));for n in $((900+i)) $((800+i));do K="${N}user-keys[$n] ";v=;case "$U" in *"$K"*)v=${U#*"$K"};v=${v%%"$N"*};;esac;case "$v" in ""|"$Q$Q"|*"[$k~"|*"[$k~\"")set -- "$@" set -s "user-keys[$n]" "$E[$k~" \; bind -n "User$n" $c \;;break;;esac;done;i=$((i+1));done;[ $# -gt 0 ]&&tmux "$@" 2>/dev/null"#
}
