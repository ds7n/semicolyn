// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import SemicolynKit

/// Pure checks for the private gesture bindings. The real-tmux behavior is covered by
/// `TmuxGestureBindingsIntegrationTests`.
final class TmuxGestureBindingsTests: XCTestCase {
    /// The shell script derives the preferred slot = 900 + position in the `for` list, and the list is
    /// built from `allCases` order, so slots MUST be contiguous 900...909 in that order.
    func testSlotsAreContiguousInDeclarationOrder() {
        XCTAssertEqual(TmuxAction.allCases.map(\.bindingSlot), Array(900...909))
    }

    func testGestureSequenceExactBytesAtBothEnds() {
        // ESC [ 9 9 0 0 ~
        XCTAssertEqual(TmuxAction.splitHorizontal.gestureSequence,
                       [0x1b, 0x5b, 0x39, 0x39, 0x30, 0x30, 0x7e])
        // ESC [ 9 9 0 7 ~
        XCTAssertEqual(TmuxAction.cyclePane.gestureSequence,
                       [0x1b, 0x5b, 0x39, 0x39, 0x30, 0x37, 0x7e])
    }

    func testEveryGestureSequenceIsDistinctAndSevenBytes() {
        let seqs = TmuxAction.allCases.map(\.gestureSequence)
        XCTAssertEqual(Set(seqs).count, 10)
        XCTAssertEqual(Set(seqs.map(\.count)), [7])
    }

    func testLaunchCommandExactForDefaultSession() {
        let expected = ##"sh -c 'S=semicolyn;printf "SEMICOLYN_%s\r" LAUNCH;command -v tmux >/dev/null||exec tmux;tmux has -t "=$S" 2>/dev/null||tmux new -d -s "$S";E=$(printf "\033");Q=$(printf "\047");N=$(printf "\nx");N=${N%x};set --;IFS=@;set -f;i=0;U=$N$(tmux show -s user-keys 2>/dev/null)&&for c in splitw@-h splitw@-v killp neww resizep@-Z next prev selectp@-t@+ "if@-F@#{?alternate_on,#{pane_in_mode},1}@copy-mode -e ; send -X -N 5 scroll-up" "if@-F@#{pane_in_mode}@send -X -N 5 scroll-down";do k=$((9900+i));for n in $((900+i)) $((800+i));do K="${N}user-keys[$n] ";v=;case "$U" in *"$K"*)v=${U#*"$K"};v=${v%%"$N"*};;esac;case "$v" in ""|"$Q$Q"|*"[$k~"|*"[$k~\"")set -- "$@" set -s "user-keys[$n]" "$E[$k~" \; bind -n "User$n" $c \;;break;;esac;done;i=$((i+1));done;[ $# -gt 0 ]&&tmux "$@" 2>/dev/null;exec tmux new -t "=$S" -s "$S-mobile-$$" \; set destroy-unattached on \; set set-titles on \; set set-titles-string "#{window_id} #{pane_current_command}#{?alternate_on, (full screen),}"'"##
        XCTAssertEqual(plainTmuxLaunchCommand(sessionName: "semicolyn"), expected)
    }

    /// The command is TYPED into an interactive shell on Mosh; macOS canonical-mode
    /// lines cap at 1024 bytes (MAX_CANON). Length is 963 + name, so the built-in name
    /// gives 972 and a 1-char name gives 964; a restore window adds 16 + its id.
    func testLaunchCommandLengthIsFixedOverheadPlusName() {
        let builtIn = plainTmuxLaunchCommand(sessionName: "semicolyn")
        XCTAssertEqual(builtIn.count, 972)
        XCTAssertEqual(builtIn.utf8.count, 972)
        XCTAssertEqual(plainTmuxLaunchCommand(sessionName: "a").count, 964)
        XCTAssertEqual(plainTmuxLaunchCommand(sessionName: "a", restoreWindow: "@7").count, 964 + 16 + 2)
    }

    /// The MAX_CANON budget: the longest valid name with the longest valid window id still
    /// fits under `maxTypedTmuxLaunchBytes` (1018 of 1023), so a restore is never dropped.
    /// A longer launch script that breaks this must lower `maxTmuxSessionNameLength`.
    func testLongestNameAndWindowIDFitTheMaxCanonBudget() {
        let longest = String(repeating: "n", count: maxTmuxSessionNameLength)
        let longestID = "@" + String(repeating: "9", count: 9)
        XCTAssertEqual(maxTmuxSessionNameLength, 29)
        XCTAssertEqual(maxTypedTmuxLaunchBytes, 1023)
        XCTAssertTrue(isValidTmuxSessionName(longest))
        XCTAssertTrue(isValidTmuxWindowID(longestID))
        let worst = plainTmuxLaunchCommand(sessionName: longest, restoreWindow: longestID)
        XCTAssertEqual(worst.utf8.count, 1018)
        XCTAssertLessThanOrEqual(worst.utf8.count, maxTypedTmuxLaunchBytes)
        XCTAssertTrue(worst.hasSuffix(#" \; selectw -t :\#(longestID)'"#))
        XCTAssertFalse(isValidTmuxSessionName(longest + "n"))
        XCTAssertFalse(isValidTmuxWindowID(longestID + "9"))
    }

    /// Learning pause (privacy P-M6): the launch turns on tmux titles with
    /// `tmuxTitlesFormat` in the attach chain, so on the app's own session only (a `set`
    /// with no target after `new`; never `-g`), and no longer in the batched bind call.
    func testLaunchSetsTitlesOnTheAppSessionOnly() throws {
        let cmd = plainTmuxLaunchCommand(sessionName: "semicolyn")
        XCTAssertEqual(tmuxTitlesFormat, "#{window_id} #{pane_current_command}#{?alternate_on, (full screen),}")
        let attach = try XCTUnwrap(cmd.range(of: "exec tmux new -t"))
        let titles = try XCTUnwrap(cmd.range(of: #"\; set set-titles on \; set set-titles-string "\#(tmuxTitlesFormat)""#))
        XCTAssertLessThan(attach.lowerBound, titles.lowerBound)
        XCTAssertTrue(cmd.contains(";set --;IFS=@;"))   // the bind call no longer carries them
        XCTAssertFalse(cmd.contains("set -g"))
        XCTAssertFalse(cmd.contains(#"set -t "$S""#))
        XCTAssertEqual(cmd.components(separatedBy: "set-titles").count, 3)   // exactly two options
    }

    /// The app attaches through its own session grouped with `$S` (`new -t`, never
    /// `attach-session`), named `$S-mobile-<shell PID>`, destroyed when unattached.
    func testLaunchAttachesThroughAGroupedSessionOfItsOwn() {
        let cmd = plainTmuxLaunchCommand(sessionName: "work-1")
        XCTAssertTrue(cmd.contains(#";exec tmux new -t "=$S" -s "$S-mobile-$$" \; set destroy-unattached on \; "#))
        XCTAssertFalse(cmd.contains("attach-session"))
        XCTAssertFalse(cmd.contains("window-size"))   // the user's sizing is left alone
        XCTAssertEqual(tmuxMobileSessionInfix, "-mobile-")
    }

    /// A valid restore window is selected LAST in the attach chain (a closed window fails
    /// `selectw`, and tmux stops the chain there), in the app's session (`:@id`).
    func testRestoreWindowIsSelectedLastInTheAppSession() {
        let cmd = plainTmuxLaunchCommand(sessionName: "semicolyn", restoreWindow: "@14")
        XCTAssertTrue(cmd.hasSuffix(#" (full screen),}" \; selectw -t :@14'"#), cmd)
        XCTAssertEqual(cmd.components(separatedBy: "selectw").count, 2)
    }

    /// An invalid restore window is never typed: the launch is exactly the one without it.
    func testInvalidRestoreWindowIsIgnored() {
        let plain = plainTmuxLaunchCommand(sessionName: "semicolyn")
        for bad in ["", "@", "14", "@1a", "@-1", "@14;rm", "@1234567890", " @14", "@14 ", "@１"] {
            XCTAssertEqual(plainTmuxLaunchCommand(sessionName: "semicolyn", restoreWindow: bad), plain, bad)
            XCTAssertEqual(plainTmuxDirectLaunchCommand(sessionName: "semicolyn", nonce: nonce, restoreWindow: bad),
                           plainTmuxDirectLaunchCommand(sessionName: "semicolyn", nonce: nonce), bad)
        }
    }

    /// Window ids: `@` then 1...9 ASCII digits.
    func testWindowIDValidation() {
        XCTAssertTrue(isValidTmuxWindowID("@0"))                                   // min
        XCTAssertTrue(isValidTmuxWindowID("@14"))
        XCTAssertTrue(isValidTmuxWindowID("@" + String(repeating: "9", count: 9)))  // max
        XCTAssertFalse(isValidTmuxWindowID("@"))                                    // min - 1
        XCTAssertFalse(isValidTmuxWindowID("@" + String(repeating: "9", count: 10))) // max + 1
        XCTAssertFalse(isValidTmuxWindowID("14"))
        XCTAssertFalse(isValidTmuxWindowID("%14"))                                  // a pane id
        XCTAssertFalse(isValidTmuxWindowID("$14"))                                  // a session id
        XCTAssertFalse(isValidTmuxWindowID("@1'4"))
        XCTAssertFalse(isValidTmuxWindowID("@١٤"))                                  // non-ASCII digits
    }

    /// Every tmux client spawn costs a round trip before tmux paints, so the launch is
    /// batched: `has`, `new -d` (only if absent), ONE `show` of all slots, ONE call
    /// carrying every set/bind (skipped when there are none), and the final `exec tmux new`
    /// that attaches. The early `exec tmux;` (tmux-missing diagnostic) has no
    /// argument, so it is not counted. A regression back to per-action
    /// `show`/`set`/`bind` calls fails here.
    func testLaunchCommandSpawnsAtMostFiveTmuxClients() {
        let cmd = plainTmuxLaunchCommand(sessionName: "semicolyn")
        XCTAssertEqual(tmuxInvocations(in: cmd),
                       ["tmux has", "tmux new", "tmux show", #"tmux "$@""#,
                        "exec tmux new"])
        XCTAssertFalse(cmd.contains("show -sv"))
        XCTAssertFalse(cmd.contains("tmux set"))
        XCTAssertFalse(cmd.contains("tmux bind"))
    }

    /// tmux aborts a `\;` chain at its first failing command, so the attach must NOT
    /// ride in the set/bind chain: a failed bind would strand the user at a bare shell.
    /// The chain runs as its own call with failure ignored (`;`, not `&&`), only when it is
    /// non-empty, and the script always ends with a standalone attaching `new`.
    func testAttachIsItsOwnExecNeverChainedAfterBindings() {
        let cmd = plainTmuxLaunchCommand(sessionName: "semicolyn")
        XCTAssertTrue(cmd.contains(#";done;[ $# -gt 0 ]&&tmux "$@" 2>/dev/null;exec tmux new -t "=$S" "#))
        XCTAssertFalse(cmd.contains(#""$@" new"#))
        XCTAssertEqual(cmd.components(separatedBy: "tmux new -t").count, 2)
    }

    /// The per-action loop decides every slot in pure sh: no tmux spawn inside it.
    func testLaunchCommandLoopBodySpawnsNoTmux() throws {
        let cmd = plainTmuxLaunchCommand(sessionName: "semicolyn")
        let loopStart = try XCTUnwrap(cmd.range(of: "for c in "))
        let loopEnd = try XCTUnwrap(cmd.range(of: ";done;[ $#"))
        let body = cmd[loopStart.upperBound..<loopEnd.lowerBound]
        XCTAssertFalse(body.contains("tmux"), "tmux spawned inside the per-action loop: \(body)")
    }

    /// The `tmux` command words at command position (start of a `;`/`|`/`&`/`(`-separated
    /// segment), with an `exec ` prefix kept, each trimmed to its first two words after
    /// any `exec`.
    private func tmuxInvocations(in cmd: String) -> [String] {
        cmd.split(whereSeparator: { ";|&()".contains($0) })
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { $0.hasPrefix("tmux ") || $0.hasPrefix("exec tmux ") }
            .map { seg in
                let words = seg.split(separator: " ")
                return words.prefix(words.first == "exec" ? 3 : 2).joined(separator: " ")
            }
    }

    /// The script tries slot 900+i then 800+i, so the fallbacks must be contiguous
    /// 800...809 in `allCases` order, exactly 100 below each preferred slot.
    func testFallbackSlotsAreContiguous800To809() {
        XCTAssertEqual(TmuxAction.allCases.map(\.fallbackBindingSlot), Array(800...809))
    }

    func testLaunchCommandEmbedsSessionName() {
        let cmd = plainTmuxLaunchCommand(sessionName: "work-1")
        XCTAssertTrue(cmd.hasPrefix("sh -c 'S=work-1;printf "))
    }

    /// On Mosh the shell ECHOES the typed command. The echo must never look like the
    /// executed sentinel, or a dead server's echo could pass the reattach liveness check.
    func testEchoedLaunchCommandDoesNotContainSentinel() {
        XCTAssertFalse(containsPlainTmuxLaunchSentinel(plainTmuxLaunchCommand(sessionName: "semicolyn")))
    }

    func testSentinelDetection() {
        XCTAssertTrue(containsPlainTmuxLaunchSentinel("junk\r\nSEMICOLYN_LAUNCH\r\u{1b}[?1049h"))
        XCTAssertFalse(containsPlainTmuxLaunchSentinel(""))
        XCTAssertFalse(containsPlainTmuxLaunchSentinel("SEMICOLYN_LAUNC"))   // truncated chunk
        XCTAssertFalse(containsPlainTmuxLaunchSentinel("SEMICOLYN_PREFIX=C-a"))   // old sentinel
    }

    // MARK: - Direct launch (mosh-server session command)

    private let nonce = "Xy7Qk2Ma"

    private let directExpected = ##"sh -c 'S=semicolyn;printf "SEMICOLYN_%s\r" LAUNCH;command -v tmux >/dev/null||{ printf "SEMICOLYN_%s_%s\n" NOTMUX Xy7Qk2Ma;exec "${SHELL:-sh}" -l;};tmux has -t "=$S" 2>/dev/null||tmux new -d -s "$S";E=$(printf "\033");Q=$(printf "\047");N=$(printf "\nx");N=${N%x};set --;IFS=@;set -f;i=0;U=$N$(tmux show -s user-keys 2>/dev/null)&&for c in splitw@-h splitw@-v killp neww resizep@-Z next prev selectp@-t@+ "if@-F@#{?alternate_on,#{pane_in_mode},1}@copy-mode -e ; send -X -N 5 scroll-up" "if@-F@#{pane_in_mode}@send -X -N 5 scroll-down";do k=$((9900+i));for n in $((900+i)) $((800+i));do K="${N}user-keys[$n] ";v=;case "$U" in *"$K"*)v=${U#*"$K"};v=${v%%"$N"*};;esac;case "$v" in ""|"$Q$Q"|*"[$k~"|*"[$k~\"")set -- "$@" set -s "user-keys[$n]" "$E[$k~" \; bind -n "User$n" $c \;;break;;esac;done;i=$((i+1));done;[ $# -gt 0 ]&&tmux "$@" 2>/dev/null;tmux new -t "=$S" -s "$S-mobile-$$" \; set destroy-unattached on \; set set-titles on \; set set-titles-string "#{window_id} #{pane_current_command}#{?alternate_on, (full screen),}";exec "${SHELL:-sh}" -l'"##

    func testDirectLaunchCommandExactForDefaultSession() {
        XCTAssertEqual(plainTmuxDirectLaunchCommand(sessionName: "semicolyn", nonce: nonce), directExpected)
    }

    /// Not typed (it rides the SSH exec as mosh-server's command), but pinned so any
    /// change to the script is deliberate: 1033 + name length + nonce length.
    func testDirectLaunchCommandLengthIsFixedOverheadPlusName() {
        XCTAssertEqual(plainTmuxDirectLaunchCommand(sessionName: "semicolyn", nonce: nonce).utf8.count, 1050)
        XCTAssertEqual(plainTmuxDirectLaunchCommand(sessionName: "a", nonce: nonce).utf8.count, 1042)
    }

    func testDirectLaunchCommandEmbedsSessionName() {
        XCTAssertTrue(plainTmuxDirectLaunchCommand(sessionName: "work-1", nonce: nonce).hasPrefix("sh -c 'S=work-1;printf "))
    }

    /// The whole script is ONE single-quoted `sh -c` argument, so it must contain no
    /// single quote of its own: exactly the two delimiters, at the ends.
    func testDirectLaunchCommandHasOnlyTheTwoOuterSingleQuotes() {
        let cmd = plainTmuxDirectLaunchCommand(sessionName: "semicolyn", nonce: nonce)
        XCTAssertEqual(cmd.filter { $0 == "'" }.count, 2)
        XCTAssertTrue(cmd.hasPrefix("sh -c '"))
        XCTAssertTrue(cmd.hasSuffix("'"))
    }

    /// Detaching or exiting tmux must leave the user at their login shell, not end the
    /// Mosh session: attach is NOT exec'd, and is followed by the shell fallback.
    func testDirectAttachIsNotExecAndIsFollowedByLoginShell() {
        let cmd = plainTmuxDirectLaunchCommand(sessionName: "semicolyn", nonce: nonce)
        XCTAssertTrue(cmd.contains(#"&&tmux "$@" 2>/dev/null;tmux new -t "=$S" "#))
        XCTAssertTrue(cmd.hasSuffix(#" (full screen),}";exec "${SHELL:-sh}" -l'"#))
        XCTAssertFalse(cmd.contains("exec tmux"))
        XCTAssertEqual(cmd.components(separatedBy: "tmux new -t").count, 2)
        let restored = plainTmuxDirectLaunchCommand(sessionName: "semicolyn", nonce: nonce, restoreWindow: "@3")
        XCTAssertTrue(restored.hasSuffix(#" \; selectw -t :@3;exec "${SHELL:-sh}" -l'"#), restored)
    }

    /// tmux missing from the non-interactive PATH prints the distinct marker and hands the
    /// user their interactive login shell instead of a `tmux: not found` line.
    func testDirectMissingTmuxPrintsMarkerThenExecsLoginShell() {
        let cmd = plainTmuxDirectLaunchCommand(sessionName: "semicolyn", nonce: nonce)
        XCTAssertTrue(cmd.contains(#"command -v tmux >/dev/null||{ printf "SEMICOLYN_%s_%s\n" NOTMUX Xy7Qk2Ma;exec "${SHELL:-sh}" -l;};"#))
        XCTAssertFalse(containsPlainTmuxNoTmuxMarker(cmd, nonce: nonce))   // printf-split, like the sentinel
    }

    /// Same batched spawn budget as the in-band launch: the attach is a plain call.
    func testDirectLaunchCommandSpawnsAtMostFiveTmuxClients() {
        XCTAssertEqual(tmuxInvocations(in: plainTmuxDirectLaunchCommand(sessionName: "semicolyn", nonce: nonce)),
                       ["tmux has", "tmux new", "tmux show", #"tmux "$@""#,
                        "tmux new"])
    }

    /// The session-create + binding body is SHARED with the in-band launch, not a copy:
    /// both variants carry the identical text from `tmux has` through the attach, for any
    /// session name and restore window.
    func testDirectAndInBandShareTheBindingBody() throws {
        for (name, window) in [("semicolyn", nil), ("a", "@1"), ("work-1", "@123")] as [(String, String?)] {
            let inBand = try sharedBody(plainTmuxLaunchCommand(sessionName: name, restoreWindow: window))
            let direct = try sharedBody(plainTmuxDirectLaunchCommand(sessionName: name, nonce: nonce,
                                                                     restoreWindow: window))
            XCTAssertEqual(direct, inBand)
            XCTAssertTrue(inBand.hasPrefix(#"tmux has -t "=$S""#), inBand)
            XCTAssertTrue(inBand.hasSuffix(window.map { " \\; selectw -t :" + $0 } ?? "(full screen),}\""), inBand)
        }
    }

    func testNoTmuxMarkerDetection() {
        XCTAssertEqual(plainTmuxNoTmuxMarker(nonce: nonce), "SEMICOLYN_NOTMUX_Xy7Qk2Ma")
        XCTAssertTrue(containsPlainTmuxNoTmuxMarker("SEMICOLYN_LAUNCH\rSEMICOLYN_NOTMUX_Xy7Qk2Ma\r\n$ ", nonce: nonce))
        XCTAssertTrue(containsPlainTmuxNoTmuxMarker("SEMICOLYN_NOTMUX_Xy7Qk2Ma", nonce: nonce))   // at end
        XCTAssertFalse(containsPlainTmuxNoTmuxMarker("", nonce: nonce))
        XCTAssertFalse(containsPlainTmuxNoTmuxMarker("SEMICOLYN_NOTMUX_Xy7Qk2M", nonce: nonce))   // truncated
        XCTAssertFalse(containsPlainTmuxNoTmuxMarker("SEMICOLYN_NOTMUX\r\n", nonce: nonce))   // bare, no nonce
        XCTAssertFalse(containsPlainTmuxNoTmuxMarker("SEMICOLYN_NOTMUX_Zz9Pp1Qq\n", nonce: nonce))   // other nonce
        XCTAssertFalse(containsPlainTmuxNoTmuxMarker("SEMICOLYN_NOTMUX_Xy7Qk2Ma7\n", nonce: nonce))   // longer token
        XCTAssertTrue(containsPlainTmuxNoTmuxMarker("SEMICOLYN_NOTMUX_Xy7Qk2Ma7 SEMICOLYN_NOTMUX_Xy7Qk2Ma\n", nonce: nonce))
        XCTAssertFalse(containsPlainTmuxNoTmuxMarker("SEMICOLYN_LAUNCH\r", nonce: nonce))   // sentinel only
        // The in-band launch never prints it, so its tmux-missing path stays the probe's.
        XCTAssertFalse(containsPlainTmuxNoTmuxMarker(plainTmuxLaunchCommand(sessionName: "semicolyn"), nonce: nonce))
    }

    /// The nonce is interpolated unquoted into the single-quoted script: only ASCII
    /// letters/digits, 1...16 long.
    func testLaunchNonceValidation() {
        XCTAssertTrue(isValidMoshLaunchNonce("a"))                       // min length
        XCTAssertTrue(isValidMoshLaunchNonce("Xy7Qk2Ma"))
        XCTAssertTrue(isValidMoshLaunchNonce(String(repeating: "Z", count: 16)))   // max
        XCTAssertFalse(isValidMoshLaunchNonce(""))                       // min - 1
        XCTAssertFalse(isValidMoshLaunchNonce(String(repeating: "Z", count: 17)))  // max + 1
        XCTAssertFalse(isValidMoshLaunchNonce("ab'c"))                   // would break the quoting
        XCTAssertFalse(isValidMoshLaunchNonce("ab c"))
        XCTAssertFalse(isValidMoshLaunchNonce("ab-c"))
        XCTAssertFalse(isValidMoshLaunchNonce("ab;c"))
        XCTAssertFalse(isValidMoshLaunchNonce("abé"))
    }

    /// The direct script prints exactly `SEMICOLYN_NOTMUX_<nonce>` (different nonces give
    /// different scripts) while keeping the only-two-single-quotes property.
    func testDirectLaunchCommandCarriesTheNonce() {
        let other = plainTmuxDirectLaunchCommand(sessionName: "semicolyn", nonce: "Q")
        XCTAssertTrue(other.contains(#"printf "SEMICOLYN_%s_%s\n" NOTMUX Q;"#))
        XCTAssertEqual(other.filter { $0 == "'" }.count, 2)
        XCTAssertEqual(other.utf8.count, 1043)   // 1033 + 9 + 1
    }

    /// The text from `tmux has` through the attach chain (excluding the variant's own
    /// `exec ` before it and its ending).
    private func sharedBody(_ cmd: String) throws -> String {
        let start = try XCTUnwrap(cmd.range(of: "tmux has -t"))
        let bindCall = try XCTUnwrap(cmd.range(of: #"tmux "$@" 2>/dev/null;"#))
        let attachStart = try XCTUnwrap(cmd.range(of: "tmux new -t", range: bindCall.upperBound..<cmd.endIndex))
        let tail = cmd[attachStart.lowerBound...]
        let attachEnd = tail.range(of: ";exec \"${SHELL")?.lowerBound ?? cmd.index(before: cmd.endIndex)
        return String(cmd[start.lowerBound..<bindCall.lowerBound]) + String(cmd[attachStart.lowerBound..<attachEnd])
    }
}
