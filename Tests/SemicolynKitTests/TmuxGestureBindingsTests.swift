// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import SemicolynKit

/// Pure checks for the plain-tmux launch and its markers. The real-tmux behavior is
/// covered by `TmuxGestureBindingsIntegrationTests`.
final class TmuxGestureBindingsTests: XCTestCase {
    func testLaunchCommandExactForDefaultSession() {
        let expected = ##"sh -c 'S=semicolyn;F="SEMICOLYN_%s\r";printf $F LAUNCH;command -v tmux >/dev/null||exec tmux;M=$S-mobile-$$;tmux new -d -s $S 2>/dev/null;W=$(tmux display -p -t =$S: "#{window_id}");tmux new -t =$S -s $M \; set destroy-unattached on \; set set-titles on \; set set-titles-string "#{window_id}#{?alternate_on,+, }#{pane_current_command}" \; set -F status-left "#{s/[#]([{]session_name.|S)/$S/:status-left}" \; selectw -t "=$M:$W";printf $F END'"##
        XCTAssertEqual(plainTmuxLaunchCommand(sessionName: "semicolyn"), expected)
    }

    /// Length is 434 + name; a restore window adds 21 + its id.
    func testLaunchCommandLengthIsFixedOverheadPlusName() {
        let builtIn = plainTmuxLaunchCommand(sessionName: "semicolyn")
        XCTAssertEqual(builtIn.count, 443)
        XCTAssertEqual(builtIn.utf8.count, 443)
        XCTAssertEqual(plainTmuxLaunchCommand(sessionName: "a").count, 435)
        XCTAssertEqual(plainTmuxLaunchCommand(sessionName: "a", restoreWindow: "@7").count, 435 + 21 + 2)
    }

    /// The app session's status bar names the session the user chose, not the app's own
    /// session: every launch sets this session's `status-left` with `#{session_name}`
    /// and `#S` replaced by `$S`, before the window selects (which may fail).
    func testLaunchShowsTheBaseSessionName() throws {
        let status = ##" \; set -F status-left "#{s/[#]([{]session_name.|S)/$S/:status-left}""##
        let typed = plainTmuxLaunchCommand(sessionName: "semicolyn", restoreWindow: "@14")
        let direct = plainTmuxDirectLaunchCommand(sessionName: "semicolyn", nonce: "Xy7Qk2Ma")
        for cmd in [typed, direct] {
            let set = try XCTUnwrap(cmd.range(of: status), cmd)
            let select = try XCTUnwrap(cmd.range(of: "selectw"), cmd)
            XCTAssertLessThan(set.upperBound, select.lowerBound)
            XCTAssertEqual(cmd.components(separatedBy: "status-left").count, 3)   // one set, one read
            XCTAssertFalse(cmd.contains("set -g"))   // never the global option
        }
    }

    /// The MAX_CANON budget: the launch is TYPED into an interactive shell on Mosh's
    /// fallback path, whose line caps at 1024 bytes. The longest valid name with the
    /// longest valid window id keeps both selects and fits with room to spare.
    func testLongestNameAndWindowIDFitTheMaxCanonBudget() {
        let longest = String(repeating: "n", count: maxTmuxSessionNameLength)
        let longestID = "@" + String(repeating: "9", count: 9)
        XCTAssertEqual(maxTmuxSessionNameLength, 29)
        XCTAssertEqual(maxTypedTmuxLaunchBytes, 1023)
        XCTAssertTrue(isValidTmuxSessionName(longest))
        XCTAssertTrue(isValidTmuxWindowID(longestID))
        let worst = plainTmuxLaunchCommand(sessionName: longest, restoreWindow: longestID)
        XCTAssertEqual(worst.utf8.count, 434 + 29 + 21 + 10)
        XCTAssertLessThanOrEqual(worst.utf8.count, maxTypedTmuxLaunchBytes)
        XCTAssertTrue(worst.hasSuffix(#" \; selectw -t "=$M:$W" \; selectw -t "=$M:\#(longestID)";printf $F END'"#), worst)
        XCTAssertFalse(isValidTmuxSessionName(longest + "n"))
        XCTAssertFalse(isValidTmuxWindowID(longestID + "9"))
    }

    /// Learning pause (privacy P-M6): the launch turns on tmux titles with
    /// `tmuxTitlesFormat` in the attach chain, so on the app's own session only (a `set`
    /// with no target after `new`; never `-g`).
    func testLaunchSetsTitlesOnTheAppSessionOnly() throws {
        let cmd = plainTmuxLaunchCommand(sessionName: "semicolyn")
        XCTAssertEqual(tmuxTitlesFormat, "#{window_id}#{?alternate_on,+, }#{pane_current_command}")
        let attach = try XCTUnwrap(cmd.range(of: ";tmux new -t =$S"))
        let titles = try XCTUnwrap(cmd.range(of: #"\; set set-titles on \; set set-titles-string "\#(tmuxTitlesFormat)""#))
        XCTAssertLessThan(attach.lowerBound, titles.lowerBound)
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
        let cmd = plainTmuxLaunchCommand(sessionName: "semicolyn", restoreWindow: "@14")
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

    /// Every tmux client spawn costs a round trip before tmux paints: `new -d`,
    /// `display` and the final `tmux new` that attaches, nothing else. The launch installs
    /// nothing on the server (no `user-keys`, no `bind`): gestures go over the control
    /// connection. The early `exec tmux;` (tmux-missing diagnostic) has no argument, so
    /// it is not counted.
    func testLaunchCommandSpawnsThreeTmuxClientsAndInstallsNothing() {
        let cmd = plainTmuxLaunchCommand(sessionName: "semicolyn")
        XCTAssertEqual(tmuxInvocations(in: cmd), ["tmux new", "tmux display", "tmux new"])
        for word in ["user-keys", "bind", "tmux show", "tmux set"] {
            XCTAssertFalse(cmd.contains(word), word)
        }
        XCTAssertTrue(cmd.hasSuffix(#";printf $F END'"#))
        XCTAssertEqual(cmd.components(separatedBy: "tmux new -t").count, 2)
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

    func testLaunchCommandEmbedsSessionName() {
        let cmd = plainTmuxLaunchCommand(sessionName: "work-1")
        XCTAssertTrue(cmd.hasPrefix("sh -c 'S=work-1;F="))
    }

    /// On Mosh the shell ECHOES the typed command. The echo must never look like the
    /// executed sentinel, or a dead server's echo could pass the reattach liveness check.
    func testEchoedLaunchCommandDoesNotContainSentinel() {
        XCTAssertFalse(containsPlainTmuxLaunchSentinel(plainTmuxLaunchCommand(sessionName: "semicolyn")))
        // The end marker is printf-split the same way, in both variants.
        XCTAssertFalse(plainTmuxLaunchCommand(sessionName: "semicolyn", restoreWindow: "@1")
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

    private let directExpected = ##"sh -c 'S=semicolyn;F="SEMICOLYN_%s\r";printf $F LAUNCH;command -v tmux >/dev/null||{ printf "SEMICOLYN_%s_%s\n" NOTMUX Xy7Qk2Ma;exec "${SHELL:-sh}" -l;};M=$S-mobile-Xy7Qk2Ma;tmux new -d -s $S 2>/dev/null;W=$(tmux display -p -t =$S: "#{window_id}");tmux new -t =$S -s $M \; set destroy-unattached on \; set set-titles on \; set set-titles-string "#{window_id}#{?alternate_on,+, }#{pane_current_command}" \; set -F status-left "#{s/[#]([{]session_name.|S)/$S/:status-left}" \; selectw -t "=$M:$W";printf $F END;exec "${SHELL:-sh}" -l'"##

    func testDirectLaunchCommandExactForDefaultSession() {
        XCTAssertEqual(plainTmuxDirectLaunchCommand(sessionName: "semicolyn", nonce: nonce), directExpected)
    }

    /// Not typed (it rides the SSH exec as mosh-server's command), but pinned so any
    /// change to the script is deliberate: 507 + name length + 2 x nonce length
    /// (the nonce names the NOTMUX marker and the app session).
    func testDirectLaunchCommandLengthIsFixedOverheadPlusName() {
        XCTAssertEqual(plainTmuxDirectLaunchCommand(sessionName: "semicolyn", nonce: nonce).utf8.count, 532)
        XCTAssertEqual(plainTmuxDirectLaunchCommand(sessionName: "a", nonce: nonce).utf8.count, 524)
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
        XCTAssertTrue(cmd.contains(##""#{window_id}");tmux new -t =$S "##))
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

    /// Same spawn budget as the in-band launch: the attach is a plain call.
    func testDirectLaunchCommandSpawnsThreeTmuxClients() {
        XCTAssertEqual(tmuxInvocations(in: plainTmuxDirectLaunchCommand(sessionName: "semicolyn", nonce: nonce)),
                       ["tmux new", "tmux display", "tmux new"])
    }

    /// The session-create body is SHARED with the in-band launch, not a copy:
    /// both variants carry the identical text from `M=` through the attach, for any
    /// session name and restore window.
    func testDirectAndInBandShareTheSessionBody() throws {
        for (name, window) in [("semicolyn", nil), ("a", "@1"), ("work-1", "@123")] as [(String, String?)] {
            let inBand = try sharedBody(plainTmuxLaunchCommand(sessionName: name, restoreWindow: window))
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
        XCTAssertEqual(other.utf8.count, 518)   // 507 + 9 + 2 x 1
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
        let end = try XCTUnwrap(cmd.range(of: ";printf $F END")).lowerBound
        return String(cmd[start.lowerBound..<end])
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

    // MARK: - App session name rule (base + infix + 1...16-character id)

    /// The C1 crash input: a valid 14-character base gives a 30-character app session,
    /// past the base cap. It builds (no trap) and passes the app session rule only.
    func testMobileSessionNameForBaseOfFourteenBuildsThirtyCharacters() throws {
        let name = try XCTUnwrap(tmuxMobileSessionName(base: "my-project-dev", nonce: "abcd1234"))
        XCTAssertEqual(name, "my-project-dev-mobile-abcd1234")
        XCTAssertEqual(name.count, 30)
        XCTAssertFalse(isValidTmuxSessionName(name))
        XCTAssertTrue(isValidTmuxMobileSessionName(name))
    }

    /// Bad inputs are refused with nil instead of trapping: a base or nonce that fails
    /// its own rule (one past each cap, injection, surrounding space).
    func testMobileSessionNameRefusesInvalidInputs() {
        XCTAssertNil(tmuxMobileSessionName(base: String(repeating: "a", count: 30), nonce: "Ab12"))  // base max + 1
        XCTAssertNil(tmuxMobileSessionName(base: "", nonce: "Ab12"))
        XCTAssertNil(tmuxMobileSessionName(base: "w;x", nonce: "Ab12"))
        XCTAssertNil(tmuxMobileSessionName(base: " work", nonce: "Ab12"))
        XCTAssertNil(tmuxMobileSessionName(base: "work", nonce: String(repeating: "Z", count: 17)))  // nonce max + 1
        XCTAssertNil(tmuxMobileSessionName(base: "work", nonce: ""))
        XCTAssertNil(tmuxMobileSessionName(base: "work", nonce: "a-b"))
        XCTAssertEqual(tmuxMobileSessionName(base: String(repeating: "a", count: 29), nonce: String(repeating: "Z", count: 16)),
                       String(repeating: "a", count: 29) + "-mobile-" + String(repeating: "Z", count: 16))   // both at max
    }

    /// The rule, by partition and at each boundary, with the base it recovers.
    func testMobileSessionBaseByPartition() {
        let base29 = String(repeating: "b", count: 29)
        XCTAssertEqual(tmuxMobileSessionBase("work-mobile-Ab12"), "work")
        XCTAssertEqual(tmuxMobileSessionBase("s-mobile-Q"), "s")                                         // shortest
        XCTAssertEqual(tmuxMobileSessionBase(base29 + "-mobile-" + String(repeating: "9", count: 16)), base29)  // longest
        XCTAssertEqual(tmuxMobileSessionBase("abcdefghijklmno-mobile-1234567"), "abcdefghijklmno")       // typed launch PID
        XCTAssertEqual(tmuxMobileSessionBase("a-mobile-b-mobile-1"), "a-mobile-b")                       // base holds the infix
        XCTAssertEqual(tmuxMobileSessionBase("a-mobile-mobile-1"), "a-mobile")
        XCTAssertEqual(tmuxMobileSessionBase("my_dev-mobile-x"), "my_dev")
        XCTAssertNil(tmuxMobileSessionBase(base29 + "b-mobile-1"))                                      // base max + 1
        XCTAssertNil(tmuxMobileSessionBase("work-mobile-" + String(repeating: "9", count: 17)))          // id max + 1
        XCTAssertNil(tmuxMobileSessionBase("work-mobile-"))                                             // id min - 1
        XCTAssertNil(tmuxMobileSessionBase("-mobile-Ab12"))                                             // base min - 1
        XCTAssertNil(tmuxMobileSessionBase("work"))                                                     // a plain name
        XCTAssertNil(tmuxMobileSessionBase("work-Ab12"))                                                // no infix
        XCTAssertNil(tmuxMobileSessionBase("work-mobile-a_b"))                                          // id not alnum
        XCTAssertNil(tmuxMobileSessionBase("work-mobile-a-b"))                                          // id with a hyphen
        XCTAssertNil(tmuxMobileSessionBase("work-mobile-Ab;kill"))
        XCTAssertNil(tmuxMobileSessionBase("wo rk-mobile-Ab12"))
        XCTAssertNil(tmuxMobileSessionBase(" work-mobile-Ab12"))
        XCTAssertNil(tmuxMobileSessionBase("work-mobile-Ab12 "))
        XCTAssertNil(tmuxMobileSessionBase("work-mobile-Ab12\n"))
        XCTAssertNil(tmuxMobileSessionBase("work-mobile-é"))
        XCTAssertNil(tmuxMobileSessionBase(""))
    }

    func testIsValidMobileSessionNameAgreesWithTheBaseLookup() {
        XCTAssertTrue(isValidTmuxMobileSessionName("work-mobile-Ab12"))
        XCTAssertFalse(isValidTmuxMobileSessionName("work"))
        XCTAssertFalse(isValidTmuxMobileSessionName("work-mobile-"))
    }

    /// Discovery finds an app session whose name is past the base cap (a 15-character
    /// base with a 7-digit PID: 30 characters).
    func testAttachedMobileSessionFindsAppSessionPastTheBaseCap() {
        let listing = ["abcdefghijklmno 1", "abcdefghijklmno-mobile-1234567 1"]
        XCTAssertEqual(attachedMobileSession(in: listing, base: "abcdefghijklmno"), "abcdefghijklmno-mobile-1234567")
    }

    /// Discovered names are validated: an invalid one is never returned, and it does not
    /// count toward the "exactly one" rule; another base's app session that starts with
    /// this base's prefix never matches.
    func testAttachedMobileSessionSkipsInvalidAndForeignNames() {
        XCTAssertNil(attachedMobileSession(in: ["work-mobile-Ab;kill 1"], base: "work"))
        XCTAssertNil(attachedMobileSession(in: ["work-mobile-" + String(repeating: "9", count: 17) + " 1"], base: "work"))
        XCTAssertNil(attachedMobileSession(in: ["work-mobile-a-mobile-b 1"], base: "work"))
        XCTAssertEqual(attachedMobileSession(in: ["work-mobile-a-mobile-b 1"], base: "work-mobile-a"), "work-mobile-a-mobile-b")
        XCTAssertEqual(attachedMobileSession(in: ["work-mobile-Ab;kill 1", "work-mobile-Ab12 1"], base: "work"),
                       "work-mobile-Ab12")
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

    /// An app session past the base cap (30 characters) is still retired (it used to
    /// return nil), and so is one whose base contains the infix.
    func testAppSessionsPastTheBaseCapAreRetired() throws {
        let long = try XCTUnwrap(staleMobileSessionCleanupCommand(mobileSession: "my-project-dev-mobile-abcd1234"))
        XCTAssertTrue(long.hasPrefix("sh -c 'M=my-project-dev-mobile-abcd1234;K=;"), long)
        let nested = try XCTUnwrap(staleMobileSessionCleanupCommand(mobileSession: "a-mobile-b-mobile-Q"))
        XCTAssertTrue(nested.hasPrefix("sh -c 'M=a-mobile-b-mobile-Q;K=;"), nested)
        XCTAssertNil(staleMobileSessionCleanupCommand(mobileSession: "work-mobile-" + String(repeating: "9", count: 17)))
        XCTAssertNil(staleMobileSessionCleanupCommand(mobileSession: " work-mobile-Xy7Qk2Ma"))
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
