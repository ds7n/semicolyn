// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// The plain-tmux launch: the command that creates (or reuses) the user's tmux session
/// and attaches the app straight to it (the same session a desktop uses), plus the
/// markers it prints. Gestures do not go through the launch: they are tmux commands sent
/// over the control connection (`TmuxControlCommands.swift`).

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
/// until the next tmux title.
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

/// The longest a typed launch may be: one byte under the 1024-byte MAX_CANON line.
public let maxTypedTmuxLaunchBytes = 1023

/// The one-line command that launches plain tmux.
///
/// Wrapped in `sh -c '...'` so it behaves the same under any login shell (bash/zsh/fish).
/// SSH runs it as the exec command; Mosh's fallback path TYPES it into an interactive
/// shell, whose line is capped at 1024 bytes (MAX_CANON): it always fits, with room to
/// spare (the longest name comes to under 400 bytes; the cap is pinned by a test). Every tmux client
/// spawn delays the first paint, so it starts one. It:
/// 1. prints `plainTmuxLaunchSentinel`;
/// 2. if tmux is not on `PATH`, `exec tmux` so the shell prints ONE `tmux: not found`
///    line (what `TmuxLaunchProbe` classifies as missing) and exits;
/// 3. attaches to `$S` itself, creating it when it is missing, and turns titles on for it
///    (`plainTmuxAttach`, shared verbatim with `plainTmuxDirectLaunchCommand`);
/// 4. once that tmux client ends, prints `plainTmuxEndedMarker` and exits, back to the
///    shell it was typed into.
///
/// - Precondition: `sessionName` passed `isValidTmuxSessionName` (letters, digits, `-`,
///   `_` only), so it is safe to interpolate unquoted. Enforced here; every caller also
///   validates first.
///
/// `clientToken` (`isValidTmuxClientToken`; anything else is ignored) records this tmux
/// client's process id on the session, see `TmuxLightMode.swift`.
public func plainTmuxLaunchCommand(sessionName: String, clientToken: String? = nil) -> String {
    precondition(isValidTmuxSessionName(sessionName),
                 "plainTmuxLaunchCommand: session name must pass isValidTmuxSessionName")
    return #"sh -c 'S=\#(sessionName);F="SEMICOLYN_%s\r";printf $F LAUNCH;command -v tmux >/dev/null||exec tmux;\#(plainTmuxAttach(clientToken: clientToken));printf $F END'"#
}

/// Attaches the app to `$S` itself (`new -A`: attach when it exists, else create it and
/// attach), the same session a desktop uses, so every client of it shows the same current
/// window: switching windows on the phone moves the desktop too. tmux looks `-A`'s name
/// up exactly, so `work` never lands on `work2`. Then, in the same chain, titles on `$S`
/// only (`set -t =$S:`, exact; never `-g`) with `tmuxTitlesFormat`: the app reads them
/// for the learning pause (privacy P-M6). Session options, so a desktop attached to `$S`
/// gets the same titles. The user's `window-size` is left alone. Contains no single quote;
/// `$S` is left unquoted (letters, digits, `-`, `_`).
/// With a valid `clientToken` the chain also adds the process id of the client it just
/// attached to that token's own session option.
private func plainTmuxAttach(clientToken: String?) -> String {
    let base = #"tmux new -A -s $S \; set -t =$S: set-titles on \; set -t =$S: set-titles-string "\#(tmuxTitlesFormat)""#
    guard let option = clientToken.flatMap(tmuxClientOption(token:)) else { return base }
    return base + ##" \; set -F -t =$S: \##(option) "\##(tmuxRecordClientValue(option: option))""##
}

/// The DIRECT launch: the same tmux launch, run by mosh-server as its session command
/// (`mosh-server new ... -- <this>`) instead of being typed into the user's login shell,
/// so the interactive shell's startup and the echoed launch line never appear. Same
/// sentinel and attach (`plainTmuxAttach`) as `plainTmuxLaunchCommand`. Differences,
/// because there is no interactive shell behind it:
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
///   digits only, 1...16), so both are safe to interpolate unquoted.
///
/// `clientToken` as in `plainTmuxLaunchCommand`.
public func plainTmuxDirectLaunchCommand(sessionName: String, nonce: String, clientToken: String? = nil) -> String {
    precondition(isValidTmuxSessionName(sessionName),
                 "plainTmuxDirectLaunchCommand: session name must pass isValidTmuxSessionName")
    precondition(isValidMoshLaunchNonce(nonce),
                 "plainTmuxDirectLaunchCommand: nonce must pass isValidMoshLaunchNonce")
    let loginShell = #"exec "${SHELL:-sh}" -l"#
    return #"sh -c 'S=\#(sessionName);F="SEMICOLYN_%s\r";printf $F LAUNCH;command -v tmux >/dev/null||{ printf "SEMICOLYN_%s_%s\n" NOTMUX \#(nonce);\#(loginShell);};\#(plainTmuxAttach(clientToken: clientToken));printf $F END;\#(loginShell)'"#
}
