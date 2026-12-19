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
        let expected = ##"sh -c 'S=semicolyn;F="SEMICOLYN_%s\r";printf $F LAUNCH;command -v tmux >/dev/null||exec tmux;M=$S-mobile-$$;tmux new -d -s $S 2>/dev/null;W=$(tmux display -p -t =$S: "#{window_id}");E=$(printf "\033");Q=$(printf "\047");N=$(printf "\nx");N=${N%x};set --;IFS=@;set -f;i=0;U=$N$(tmux show -s user-keys)&&for c in splitw@-h splitw@-v killp neww resizep@-Z next prev selectp@-t@+ "if@-F@#{?alternate_on,#{pane_in_mode},1}@copy-mode -e ; send -X -N 5 scroll-up" "if@-F@#{pane_in_mode}@send -X -N 5 scroll-down";do k=$((9900+i));for n in $((900+i)) $((800+i));do K="${N}user-keys[$n] ";v=;case "$U" in *"$K"*)v=${U#*"$K"};v=${v%%"$N"*};;esac;case "$v" in ""|"$Q$Q"|*"[$k~"|*"[$k~\"")set -- "$@" set -s "user-keys[$n]" "$E[$k~" \; bind -n "User$n" $c \;;break;;esac;done;i=$((i+1));done;[ $# -gt 0 ]&&tmux "$@" 2>/dev/null;tmux new -t =$S -s $M \; set destroy-unattached on \; set set-titles on \; set set-titles-string "#{window_id}#{?alternate_on,+, }#{pane_current_command}" \; selectw -t "=$M:$W";printf $F END'"##
        XCTAssertEqual(plainTmuxLaunchCommand(sessionName: "semicolyn"), expected)
    }

    /// The command is TYPED into an interactive shell on Mosh; macOS canonical-mode
    /// lines cap at 1024 bytes (MAX_CANON). Length is 999 + name, so the built-in name
    /// gives 1008 and a 1-char name gives 1000; a restore window adds 21 + its id.
    func testLaunchCommandLengthIsFixedOverheadPlusName() {
        let builtIn = plainTmuxLaunchCommand(sessionName: "semicolyn")
        XCTAssertEqual(builtIn.count, 1008)
        XCTAssertEqual(builtIn.utf8.count, 1008)
        XCTAssertEqual(plainTmuxLaunchCommand(sessionName: "a").count, 1000)
        XCTAssertEqual(plainTmuxLaunchCommand(sessionName: "a", restoreWindow: "@7").count, 1000 + 21 + 2)
        // Untyped: the same attach plus the 69-byte status-bar name.
        XCTAssertEqual(plainTmuxLaunchCommand(sessionName: "semicolyn", restoreWindow: "@14", typed: false).count,
                       1008 + 21 + 3 + 69)
    }

    /// The app session's status bar names the session the user chose, not the app's own
    /// session: an untyped launch sets this session's `status-left` with `#{session_name}`
    /// and `#S` replaced by `$S`, before the window selects (which may fail).
    func testUntypedLaunchShowsTheBaseSessionName() {
        let status = ##" \; set -F status-left "#{s/[#]([{]session_name.|S)/$S/:status-left}""##
        let ssh = plainTmuxLaunchCommand(sessionName: "semicolyn", restoreWindow: "@14", typed: false)
        let direct = plainTmuxDirectLaunchCommand(sessionName: "semicolyn", nonce: "Xy7Qk2Ma")
        for cmd in [ssh, direct] {
            let set = try! XCTUnwrap(cmd.range(of: status), cmd)
            let select = try! XCTUnwrap(cmd.range(of: "selectw"), cmd)
            XCTAssertLessThan(set.upperBound, select.lowerBound)
            XCTAssertEqual(cmd.components(separatedBy: "status-left").count, 3)   // one set, one read
            XCTAssertFalse(cmd.contains("set -g"))   // never the global option
        }
    }

    /// The typed launch never carries it: 69 bytes past even the shortest name's line.
    func testTypedLaunchLeavesTheStatusBarAlone() {
        for (name, window) in [("a", nil), ("a", "@7"), ("semicolyn", "@14"), (String(repeating: "n", count: 29), "@1")] {
            let cmd = plainTmuxLaunchCommand(sessionName: name, restoreWindow: window)
            XCTAssertFalse(cmd.contains("status-left"), cmd)
            XCTAssertLessThanOrEqual(cmd.utf8.count, maxTypedTmuxLaunchBytes)
        }
        let shortest = plainTmuxLaunchCommand(sessionName: "a", typed: false)
        XCTAssertGreaterThan(shortest.utf8.count, maxTypedTmuxLaunchBytes)
    }

    /// Typed launches that would pass `maxTypedTmuxLaunchBytes` step down, each time to
    /// the longest form that fits: both selects (1023, exactly the budget), the
    /// restore alone, `$S`'s current window alone, then no select at all.
    func testTypedLaunchStepsDownToFitTheLine() {
        let both = plainTmuxLaunchCommand(sessionName: "a", restoreWindow: "@7")
        XCTAssertEqual(both.utf8.count, maxTypedTmuxLaunchBytes)
        XCTAssertTrue(both.hasSuffix(#" \; selectw -t "=$M:$W" \; selectw -t "=$M:@7";printf $F END'"#), both)

        // "semicolyn" + "@14": both would be 1032, so the restore alone (1009).
        let restoreOnly = plainTmuxLaunchCommand(sessionName: "semicolyn", restoreWindow: "@14")
        XCTAssertEqual(restoreOnly.utf8.count, 1009)
        XCTAssertTrue(restoreOnly.hasSuffix(#"#{pane_current_command}" \; selectw -t "=$M:@14";printf $F END'"#), restoreOnly)
        XCTAssertFalse(restoreOnly.contains(#""=$M:$W""#))

        // 24 characters is the longest name that keeps the current-window select (1023);
        // 25 drops it (1001 with no select).
        let name24 = String(repeating: "n", count: 24)
        let keeps = plainTmuxLaunchCommand(sessionName: name24)
        XCTAssertEqual(keeps.utf8.count, maxTypedTmuxLaunchBytes)
        XCTAssertTrue(keeps.hasSuffix(#" \; selectw -t "=$M:$W";printf $F END'"#))
        let drops = plainTmuxLaunchCommand(sessionName: name24 + "n")
        XCTAssertEqual(drops.utf8.count, 1001)
        XCTAssertFalse(drops.contains("selectw"))
        XCTAssertTrue(drops.hasSuffix(#"#{pane_current_command}";printf $F END'"#))

        // Not typed: never stepped down.
        let untyped = plainTmuxLaunchCommand(sessionName: name24 + "n", restoreWindow: "@14", typed: false)
        XCTAssertTrue(untyped.hasSuffix(#" \; selectw -t "=$M:$W" \; selectw -t "=$M:@14";printf $F END'"#))
    }

    /// The MAX_CANON budget: the longest valid name with the longest valid window id
    /// steps down to the form with no select (1005 of 1023), which still fits. A longer
    /// launch script that breaks this must lower `maxTmuxSessionNameLength`.
    func testLongestNameAndWindowIDFitTheMaxCanonBudget() {
        let longest = String(repeating: "n", count: maxTmuxSessionNameLength)
        let longestID = "@" + String(repeating: "9", count: 9)
        XCTAssertEqual(maxTmuxSessionNameLength, 29)
        XCTAssertEqual(maxTypedTmuxLaunchBytes, 1023)
        XCTAssertTrue(isValidTmuxSessionName(longest))
        XCTAssertTrue(isValidTmuxWindowID(longestID))
        let worst = plainTmuxLaunchCommand(sessionName: longest, restoreWindow: longestID)
        XCTAssertEqual(worst.utf8.count, 1005)
        XCTAssertLessThanOrEqual(worst.utf8.count, maxTypedTmuxLaunchBytes)
        XCTAssertFalse(worst.contains("selectw"))
        XCTAssertFalse(isValidTmuxSessionName(longest + "n"))
        XCTAssertFalse(isValidTmuxWindowID(longestID + "9"))
    }

    /// Learning pause (privacy P-M6): the launch turns on tmux titles with
    /// `tmuxTitlesFormat` in the attach chain, so on the app's own session only (a `set`
    /// with no target after `new`; never `-g`), and no longer in the batched bind call.
    func testLaunchSetsTitlesOnTheAppSessionOnly() throws {
        let cmd = plainTmuxLaunchCommand(sessionName: "semicolyn")
        XCTAssertEqual(tmuxTitlesFormat, "#{window_id}#{?alternate_on,+, }#{pane_current_command}")
        let attach = try XCTUnwrap(cmd.range(of: ";tmux new -t =$S"))
        let titles = try XCTUnwrap(cmd.range(of: #"\; set set-titles on \; set set-titles-string "\#(tmuxTitlesFormat)""#))
        XCTAssertLessThan(attach.lowerBound, titles.lowerBound)
        XCTAssertTrue(cmd.contains(";set --;IFS=@;"))   // the bind call no longer carries them
        XCTAssertFalse(cmd.contains("set -g"))
        XCTAssertFalse(cmd.contains(#"set -t "$S""#))
        XCTAssertEqual(cmd.components(separatedBy: "set-titles").count, 3)   // exactly two options
    }

    /// The app attaches through its own session grouped with `$S` (`new -t`, never
    /// `attach-session`), named `$M` = `$S-mobile-<shell PID>`, destroyed when
    /// unattached, then moved to `$S`'s current window (`W`, read before; a new grouped
    /// session opens on its lowest window), scoped to `$M` so `$S` never moves.
    func testLaunchAttachesThroughAGroupedSessionOfItsOwn() {
        let cmd = plainTmuxLaunchCommand(sessionName: "work-1")
        XCTAssertTrue(cmd.contains(##";M=$S-mobile-$$;tmux new -d -s $S 2>/dev/null;W=$(tmux display -p -t =$S: "#{window_id}");"##))
        XCTAssertTrue(cmd.contains(#";tmux new -t =$S -s $M \; set destroy-unattached on \; "#))
        XCTAssertTrue(cmd.hasSuffix(#" \; selectw -t "=$M:$W";printf $F END'"#))
        XCTAssertFalse(cmd.contains("attach-session"))
        XCTAssertFalse(cmd.contains("window-size"))   // the user's sizing is left alone
        XCTAssertEqual(tmuxMobileSessionInfix, "-mobile-")
    }

    /// A valid restore window is selected LAST in the attach chain, after `$S`'s current
    /// window (a closed window fails `selectw`, and tmux stops the chain there, leaving
    /// `$W`), and only in the app's session (`=$M:@id`; a bare `:@id` resolves to
    /// whichever session last used the window).
    func testRestoreWindowIsSelectedLastInTheAppSession() {
        let cmd = plainTmuxLaunchCommand(sessionName: "semicolyn", restoreWindow: "@14", typed: false)
        XCTAssertTrue(cmd.hasSuffix(##"#{pane_current_command}" \; set -F status-left "#{s/[#]([{]session_name.|S)/$S/:status-left}" \; selectw -t "=$M:$W" \; selectw -t "=$M:@14";printf $F END'"##), cmd)
        XCTAssertEqual(cmd.components(separatedBy: "selectw").count, 3)
        XCTAssertFalse(cmd.contains("selectw -t :"))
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
    /// batched: `new -d`, `display`, ONE `show` of all slots, ONE call carrying every
    /// set/bind (skipped when there are none), and the final `tmux new` that attaches. The early `exec tmux;` (tmux-missing diagnostic) has no
    /// argument, so it is not counted. A regression back to per-action
    /// `show`/`set`/`bind` calls fails here.
    func testLaunchCommandSpawnsAtMostFiveTmuxClients() {
        let cmd = plainTmuxLaunchCommand(sessionName: "semicolyn")
        XCTAssertEqual(tmuxInvocations(in: cmd),
                       ["tmux new", "tmux display", "tmux show", #"tmux "$@""#,
                        "tmux new"])
        XCTAssertFalse(cmd.contains("show -sv"))
        XCTAssertFalse(cmd.contains("tmux set"))
        XCTAssertFalse(cmd.contains("tmux bind"))
    }

    /// tmux aborts a `\;` chain at its first failing command, so the attach must NOT
    /// ride in the set/bind chain: a failed bind would strand the user at a bare shell.
    /// The chain runs as its own call with failure ignored (`;`, not `&&`), only when it is
    /// non-empty, and the script always ends with a standalone attaching `new`, then the
    /// end marker once that client is gone.
    func testAttachIsItsOwnExecNeverChainedAfterBindings() {
        let cmd = plainTmuxLaunchCommand(sessionName: "semicolyn")
        XCTAssertTrue(cmd.contains(#";done;[ $# -gt 0 ]&&tmux "$@" 2>/dev/null;tmux new -t =$S "#))
        XCTAssertTrue(cmd.hasSuffix(#";printf $F END'"#))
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
        XCTAssertTrue(cmd.hasPrefix("sh -c 'S=work-1;F="))
    }

    /// On Mosh the shell ECHOES the typed command. The echo must never look like the
    /// executed sentinel, or a dead server's echo could pass the reattach liveness check.
    func testEchoedLaunchCommandDoesNotContainSentinel() {
        XCTAssertFalse(containsPlainTmuxLaunchSentinel(plainTmuxLaunchCommand(sessionName: "semicolyn")))
        // The end marker is printf-split the same way, in both variants.
        XCTAssertFalse(plainTmuxLaunchCommand(sessionName: "semicolyn", restoreWindow: "@1", typed: false)
            .contains(plainTmuxEndedMarker))
        XCTAssertFalse(plainTmuxDirectLaunchCommand(sessionName: "semicolyn", nonce: nonce).contains(plainTmuxEndedMarker))
    }

    func testSentinelDetection() {
        XCTAssertTrue(containsPlainTmuxLaunchSentinel("junk\r\nSEMICOLYN_LAUNCH\r\u{1b}[?1049h"))
        XCTAssertFalse(containsPlainTmuxLaunchSentinel(""))
        XCTAssertFalse(containsPlainTmuxLaunchSentinel("SEMICOLYN_LAUNC"))   // truncated chunk
        XCTAssertFalse(containsPlainTmuxLaunchSentinel("SEMICOLYN_PREFIX=C-a"))   // old sentinel
    }

    // MARK: - Direct launch (mosh-server session command)

    private let nonce = "Xy7Qk2Ma"

    private let directExpected = ##"sh -c 'S=semicolyn;F="SEMICOLYN_%s\r";printf $F LAUNCH;command -v tmux >/dev/null||{ printf "SEMICOLYN_%s_%s\n" NOTMUX Xy7Qk2Ma;exec "${SHELL:-sh}" -l;};M=$S-mobile-Xy7Qk2Ma;tmux new -d -s $S 2>/dev/null;W=$(tmux display -p -t =$S: "#{window_id}");E=$(printf "\033");Q=$(printf "\047");N=$(printf "\nx");N=${N%x};set --;IFS=@;set -f;i=0;U=$N$(tmux show -s user-keys)&&for c in splitw@-h splitw@-v killp neww resizep@-Z next prev selectp@-t@+ "if@-F@#{?alternate_on,#{pane_in_mode},1}@copy-mode -e ; send -X -N 5 scroll-up" "if@-F@#{pane_in_mode}@send -X -N 5 scroll-down";do k=$((9900+i));for n in $((900+i)) $((800+i));do K="${N}user-keys[$n] ";v=;case "$U" in *"$K"*)v=${U#*"$K"};v=${v%%"$N"*};;esac;case "$v" in ""|"$Q$Q"|*"[$k~"|*"[$k~\"")set -- "$@" set -s "user-keys[$n]" "$E[$k~" \; bind -n "User$n" $c \;;break;;esac;done;i=$((i+1));done;[ $# -gt 0 ]&&tmux "$@" 2>/dev/null;tmux new -t =$S -s $M \; set destroy-unattached on \; set set-titles on \; set set-titles-string "#{window_id}#{?alternate_on,+, }#{pane_current_command}" \; set -F status-left "#{s/[#]([{]session_name.|S)/$S/:status-left}" \; selectw -t "=$M:$W";printf $F END;exec "${SHELL:-sh}" -l'"##

    func testDirectLaunchCommandExactForDefaultSession() {
        XCTAssertEqual(plainTmuxDirectLaunchCommand(sessionName: "semicolyn", nonce: nonce), directExpected)
    }

    /// Not typed (it rides the SSH exec as mosh-server's command), but pinned so any
    /// change to the script is deliberate: 1141 + name length + 2 x nonce length
    /// (the nonce names the NOTMUX marker and the app session).
    func testDirectLaunchCommandLengthIsFixedOverheadPlusName() {
        XCTAssertEqual(plainTmuxDirectLaunchCommand(sessionName: "semicolyn", nonce: nonce).utf8.count, 1166)
        XCTAssertEqual(plainTmuxDirectLaunchCommand(sessionName: "a", nonce: nonce).utf8.count, 1158)
    }

    func testDirectLaunchCommandEmbedsSessionName() {
        XCTAssertTrue(plainTmuxDirectLaunchCommand(sessionName: "work-1", nonce: nonce).hasPrefix("sh -c 'S=work-1;F="))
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
        XCTAssertTrue(cmd.contains(#"&&tmux "$@" 2>/dev/null;tmux new -t =$S "#))
        XCTAssertTrue(cmd.hasSuffix(#" \; selectw -t "=$M:$W";printf $F END;exec "${SHELL:-sh}" -l'"#))
        XCTAssertFalse(cmd.contains("exec tmux"))
        XCTAssertEqual(cmd.components(separatedBy: "tmux new -t").count, 2)
        let restored = plainTmuxDirectLaunchCommand(sessionName: "semicolyn", nonce: nonce, restoreWindow: "@3")
        XCTAssertTrue(restored.hasSuffix(#" \; selectw -t "=$M:$W" \; selectw -t "=$M:@3";printf $F END;exec "${SHELL:-sh}" -l'"#), restored)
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
                       ["tmux new", "tmux display", "tmux show", #"tmux "$@""#,
                        "tmux new"])
    }

    /// The session-create + binding body is SHARED with the in-band launch, not a copy:
    /// both variants carry the identical text from `M=` through the attach, for any
    /// session name and restore window (in-band untyped, so it is not stepped down).
    func testDirectAndInBandShareTheBindingBody() throws {
        for (name, window) in [("semicolyn", nil), ("a", "@1"), ("work-1", "@123")] as [(String, String?)] {
            let inBand = try sharedBody(plainTmuxLaunchCommand(sessionName: name, restoreWindow: window, typed: false))
            let direct = try sharedBody(plainTmuxDirectLaunchCommand(sessionName: name, nonce: nonce,
                                                                     restoreWindow: window))
            // Identical except the app session's id: the direct launch names it after
            // the nonce (so the app can address it), the typed launch after its PID.
            XCTAssertEqual(direct, inBand.replacingOccurrences(of: "M=$S-mobile-$$;", with: "M=$S-mobile-\(nonce);"))
            XCTAssertTrue(inBand.hasPrefix("M=$S-mobile-$$;tmux new -d -s $S 2>/dev/null;W=$(tmux display"), inBand)
            let tail = #" \; selectw -t "=$M:$W""# + (window.map { #" \; selectw -t "=$M:\#($0)""# } ?? "")
            XCTAssertTrue(inBand.hasSuffix(tail), inBand)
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
        XCTAssertEqual(other.utf8.count, 1152)   // 1141 + 9 + 2 x 1
    }

    // MARK: - End marker scanner

    func testEndMarkerValue() {
        XCTAssertEqual(plainTmuxEndedMarker, "SEMICOLYN_END")
    }

    func testScannerFindsTheMarkerInOneChunk() {
        var scanner = TmuxEndedMarkerScanner()
        XCTAssertFalse(scanner.scan(Array("[detached (from session x)]\r\n".utf8)))
        XCTAssertTrue(scanner.scan(Array("SEMICOLYN_END\r$ ".utf8)))
    }

    /// Split at every position, the marker is still found exactly once, on its last byte.
    func testScannerFindsTheMarkerSplitAcrossChunks() {
        let marker = Array(plainTmuxEndedMarker.utf8)
        for cut in 1..<marker.count {
            var scanner = TmuxEndedMarkerScanner()
            XCTAssertFalse(scanner.scan(Array("xx".utf8) + marker[..<cut]), "cut \(cut)")
            XCTAssertTrue(scanner.scan(marker[cut...] + Array("yy".utf8)), "cut \(cut)")
            XCTAssertFalse(scanner.scan(Array("zz".utf8)), "found once, cut \(cut)")
        }
        // Three chunks: one byte in the middle.
        var scanner = TmuxEndedMarkerScanner()
        XCTAssertFalse(scanner.scan(marker[..<6]))
        XCTAssertFalse(scanner.scan(marker[6..<7]))
        XCTAssertTrue(scanner.scan(marker[7...]))
    }

    /// Near misses: one byte short, one byte different, and the launch's own text.
    func testScannerIgnoresNearMisses() {
        var scanner = TmuxEndedMarkerScanner()
        XCTAssertFalse(scanner.scan(Array("SEMICOLYN_EN".utf8)))
        XCTAssertFalse(scanner.scan(Array("\r\n".utf8)))
        XCTAssertFalse(scanner.scan(Array("SEMICOLYN_ENd SEMICOLYN_LAUNCH semicolyn_end".utf8)))
        XCTAssertFalse(scanner.scan(Array(plainTmuxLaunchCommand(sessionName: "semicolyn").utf8)))
        XCTAssertFalse(scanner.scan([UInt8]()))
    }

    /// The text from `M=` through the attach chain (excluding the variant's own
    /// `exec ` before it and its ending).
    private func sharedBody(_ cmd: String) throws -> String {
        let start = try XCTUnwrap(cmd.range(of: "M=$S-mobile-"))
        let bindCall = try XCTUnwrap(cmd.range(of: #"tmux "$@" 2>/dev/null;"#))
        let attachStart = try XCTUnwrap(cmd.range(of: "tmux new -t", range: bindCall.upperBound..<cmd.endIndex))
        let tail = cmd[attachStart.lowerBound...]
        let attachEnd = try XCTUnwrap(tail.range(of: ";printf $F END")).lowerBound
        return String(cmd[start.lowerBound..<bindCall.lowerBound]) + String(cmd[attachStart.lowerBound..<attachEnd])
    }

    // MARK: - App session name (control channel addressing)

    func testMobileSessionNameJoinsBaseInfixAndNonce() {
        XCTAssertEqual(tmuxMobileSessionName(base: "work", nonce: "Ab12"), "work-mobile-Ab12")
    }

    func testDirectLaunchUsesTheMobileSessionName() {
        let cmd = plainTmuxDirectLaunchCommand(sessionName: "work", nonce: "Ab12")
        XCTAssertTrue(cmd.contains(";M=$S-mobile-Ab12;"), cmd)
        XCTAssertFalse(cmd.contains("-mobile-$$"), cmd)
    }

    func testTypedLaunchKeepsThePIDName() {
        XCTAssertTrue(plainTmuxLaunchCommand(sessionName: "work").contains(";M=$S-mobile-$$;"))
    }

    func testAttachedMobileSessionPicksTheOnlyAttachedOne() {
        let listing = ["work 1", "work-mobile-Ab12 1", "work-mobile-old 0", "other-mobile-Zz 1"]
        XCTAssertEqual(attachedMobileSession(in: listing, base: "work"), "work-mobile-Ab12")
    }

    func testAttachedMobileSessionNilWhenTwoAreAttached() {
        XCTAssertNil(attachedMobileSession(in: ["work-mobile-a 1", "work-mobile-b 2"], base: "work"))
    }

    func testAttachedMobileSessionNilWhenNoneAttached() {
        XCTAssertNil(attachedMobileSession(in: ["work 1", "work-mobile-a 0"], base: "work"))
    }

    func testAttachedMobileSessionIgnoresBarePrefixAndMalformedLines() {
        XCTAssertNil(attachedMobileSession(in: ["work-mobile- 1", "work-mobile-a", "work-mobile-a x"], base: "work"))
    }

    /// A base that is a prefix of another base must not match the other's app session.
    func testAttachedMobileSessionDoesNotMatchLongerBase() {
        XCTAssertNil(attachedMobileSession(in: ["work2-mobile-a 1"], base: "work"))
    }
}

final class StaleMobileSessionCleanupTests: XCTestCase {
    /// Pinned exactly: the script was run against stub tmux/ps (kills only the
    /// ancestor named mosh-server, then the session) before being pinned here.
    func testCommandForAnAppSessionIsExact() {
        XCTAssertEqual(staleMobileSessionCleanupCommand(mobileSession: "work-mobile-Xy7Qk2Ma"),
                       ##"sh -c 'M=work-mobile-Xy7Qk2Ma;K=;for p in $(tmux list-clients -t "=$M" -F "#{client_pid}" 2>/dev/null);do s=$(ps -o ppid= -p "$p" 2>/dev/null);m=$(ps -o ppid= -p $s 2>/dev/null);[ "$(ps -o comm= -p $m 2>/dev/null)" = mosh-server ]&&kill $m&&K="$K $m";done;tmux kill-session -t "=$M" 2>/dev/null;echo "SEMICOLYN_CLEANUP ${K:-none}"'"##)
    }

    func testOnlyAppSessionsAreEverTargeted() {
        XCTAssertNil(staleMobileSessionCleanupCommand(mobileSession: "work"))            // the user's own session
        XCTAssertNil(staleMobileSessionCleanupCommand(mobileSession: "-mobile-Xy7Qk2Ma"))  // no base
        XCTAssertNil(staleMobileSessionCleanupCommand(mobileSession: "work-mobile-"))    // no nonce
        XCTAssertNil(staleMobileSessionCleanupCommand(mobileSession: "work-mobile-a'b")) // would break the quoting
        XCTAssertNil(staleMobileSessionCleanupCommand(mobileSession: ""))
        XCTAssertNotNil(staleMobileSessionCleanupCommand(mobileSession: "s-mobile-Q"))     // shortest valid
    }

    func testNameRoundTripsThroughTheResumeRecord() throws {
        let r = ResumableSession(sessionID: UUID(), hostID: UUID(), transport: .mosh, host: "h", port: 60001,
                                 tmuxSessionName: "work", tmuxMobileSessionName: "work-mobile-Xy7Qk2Ma",
                                 lastConnectedAt: Date(timeIntervalSince1970: 0))
        let back = try JSONDecoder().decode(ResumableSession.self, from: JSONEncoder().encode(r))
        XCTAssertEqual(back.tmuxMobileSessionName, "work-mobile-Xy7Qk2Ma")
        // A record saved by an older build has no such field.
        let old = #"{"sessionID":"\#(UUID().uuidString)","hostID":"\#(UUID().uuidString)","transport":"mosh","host":"h","port":1,"lastConnectedAt":0}"#
        XCTAssertNil(try JSONDecoder().decode(ResumableSession.self, from: Data(old.utf8)).tmuxMobileSessionName)
    }
}
