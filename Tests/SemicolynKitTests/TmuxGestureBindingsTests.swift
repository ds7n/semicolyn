// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import SemicolynKit

/// Pure checks for the plain-tmux launch and its markers. The real-tmux behavior is
/// covered by `TmuxGestureBindingsIntegrationTests`.
final class TmuxGestureBindingsTests: XCTestCase {
    /// The attach both launches share, with `$S` left for the shell.
    private let attach = ##"tmux new -A -s $S \; set -t =$S: set-titles on \; set -t =$S: set-titles-string "#{window_id}#{?alternate_on,+, }#{pane_current_command}""##

    func testLaunchCommandExactForDefaultSession() {
        let expected = ##"sh -c 'S=semicolyn;F="SEMICOLYN_%s\r";printf $F LAUNCH;command -v tmux >/dev/null||exec tmux;tmux new -A -s $S \; set -t =$S: set-titles on \; set -t =$S: set-titles-string "#{window_id}#{?alternate_on,+, }#{pane_current_command}";printf $F END'"##
        XCTAssertEqual(plainTmuxLaunchCommand(sessionName: "semicolyn"), expected)
    }

    /// Length is 236 + name.
    func testLaunchCommandLengthIsFixedOverheadPlusName() {
        let builtIn = plainTmuxLaunchCommand(sessionName: "semicolyn")
        XCTAssertEqual(builtIn.count, 245)
        XCTAssertEqual(builtIn.utf8.count, 245)
        XCTAssertEqual(plainTmuxLaunchCommand(sessionName: "a").utf8.count, 237)
    }

    /// The MAX_CANON budget: the launch is TYPED into an interactive shell on Mosh's
    /// fallback path, whose line caps at 1024 bytes. The longest valid name fits with
    /// room to spare.
    func testLongestNameFitsTheMaxCanonBudget() {
        let longest = String(repeating: "n", count: maxTmuxSessionNameLength)
        XCTAssertEqual(maxTmuxSessionNameLength, 29)
        XCTAssertEqual(maxTypedTmuxLaunchBytes, 1023)
        XCTAssertTrue(isValidTmuxSessionName(longest))
        let worst = plainTmuxLaunchCommand(sessionName: longest)
        XCTAssertEqual(worst.utf8.count, 236 + 29)
        XCTAssertLessThanOrEqual(worst.utf8.count, maxTypedTmuxLaunchBytes)
        XCTAssertTrue(worst.hasPrefix("sh -c 'S=\(longest);F="), worst)
        XCTAssertFalse(isValidTmuxSessionName(longest + "n"))
    }

    /// The app attaches to `$S` itself (`new -A`: attach, or create then attach), the
    /// session a desktop uses, so both show the same current window. No session of its
    /// own (no `new -t`, no `-mobile-` name), no window select, no status bar rewrite, and
    /// never `-D` (that would detach the desktop).
    func testLaunchAttachesToTheSessionItself() {
        let typed = plainTmuxLaunchCommand(sessionName: "work-1")
        let direct = plainTmuxDirectLaunchCommand(sessionName: "work-1", nonce: nonce)
        for cmd in [typed, direct] {
            XCTAssertTrue(cmd.contains(#";tmux new -A -s $S \; set -t =$S: "#), cmd)
            XCTAssertEqual(cmd.components(separatedBy: "tmux new").count, 2, cmd)   // one attach
            for word in ["-mobile-", "new -t", "M=", "destroy-unattached", "selectw", "status-left",
                         "attach-session", "window-size", " -D", "kill", "has-session"] {
                XCTAssertFalse(cmd.contains(word), "\(word) in \(cmd)")
            }
        }
    }

    /// Learning pause (privacy P-M6): the attach chain turns on tmux titles with
    /// `tmuxTitlesFormat`, on `$S` only (`-t =$S:`, exact), never globally.
    func testLaunchSetsTitlesOnTheSessionOnly() throws {
        let cmd = plainTmuxLaunchCommand(sessionName: "semicolyn")
        XCTAssertEqual(tmuxTitlesFormat, "#{window_id}#{?alternate_on,+, }#{pane_current_command}")
        let attachAt = try XCTUnwrap(cmd.range(of: ";tmux new -A -s $S"))
        let titles = try XCTUnwrap(cmd.range(of: #" \; set -t =$S: set-titles on \; set -t =$S: set-titles-string "\#(tmuxTitlesFormat)""#))
        XCTAssertLessThan(attachAt.lowerBound, titles.lowerBound)
        XCTAssertFalse(cmd.contains("set -g"))
        XCTAssertFalse(cmd.contains("set set-titles"))   // never an untargeted set
        XCTAssertEqual(cmd.components(separatedBy: "set-titles").count, 3)   // exactly two options
        XCTAssertEqual(cmd.components(separatedBy: "-t =$S:").count, 3)       // both on $S, exact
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

    /// Every tmux client spawn costs a round trip before tmux paints: the launch starts
    /// one, the `tmux new` that attaches. It installs nothing on the server (no
    /// `user-keys`, no `bind`): gestures go over the control connection. The early
    /// `exec tmux;` (tmux-missing diagnostic) has no argument, so it is not counted.
    func testLaunchCommandSpawnsOneTmuxClientAndInstallsNothing() {
        let cmd = plainTmuxLaunchCommand(sessionName: "semicolyn")
        XCTAssertEqual(tmuxInvocations(in: cmd), ["tmux new"])
        for word in ["user-keys", "bind", "tmux show", "tmux set", "tmux display"] {
            XCTAssertFalse(cmd.contains(word), word)
        }
        XCTAssertTrue(cmd.hasSuffix(#";printf $F END'"#))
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
        XCTAssertEqual(cmd.components(separatedBy: "work-1").count, 2)   // only in `S=`; `$S` after
    }

    /// On Mosh the shell ECHOES the typed command. The echo must never look like the
    /// executed sentinel, or a dead server's echo could pass the reattach liveness check.
    func testEchoedLaunchCommandDoesNotContainSentinel() {
        XCTAssertFalse(containsPlainTmuxLaunchSentinel(plainTmuxLaunchCommand(sessionName: "semicolyn")))
        // The end marker is printf-split the same way, in both variants.
        XCTAssertFalse(plainTmuxLaunchCommand(sessionName: "semicolyn").contains(plainTmuxEndedMarker))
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

    private let directExpected = ##"sh -c 'S=semicolyn;F="SEMICOLYN_%s\r";printf $F LAUNCH;command -v tmux >/dev/null||{ printf "SEMICOLYN_%s_%s\n" NOTMUX Xy7Qk2Ma;exec "${SHELL:-sh}" -l;};tmux new -A -s $S \; set -t =$S: set-titles on \; set -t =$S: set-titles-string "#{window_id}#{?alternate_on,+, }#{pane_current_command}";printf $F END;exec "${SHELL:-sh}" -l'"##

    func testDirectLaunchCommandExactForDefaultSession() {
        XCTAssertEqual(plainTmuxDirectLaunchCommand(sessionName: "semicolyn", nonce: nonce), directExpected)
    }

    /// Not typed (it rides the SSH exec as mosh-server's command), but pinned so any
    /// change to the script is deliberate: 311 + name length + nonce length (the nonce
    /// names the NOTMUX marker only).
    func testDirectLaunchCommandLengthIsFixedOverheadPlusName() {
        XCTAssertEqual(plainTmuxDirectLaunchCommand(sessionName: "semicolyn", nonce: nonce).utf8.count, 328)
        XCTAssertEqual(plainTmuxDirectLaunchCommand(sessionName: "a", nonce: nonce).utf8.count, 320)
    }

    func testDirectLaunchCommandEmbedsSessionName() {
        XCTAssertTrue(plainTmuxDirectLaunchCommand(sessionName: "work-1", nonce: nonce).hasPrefix("sh -c 'S=work-1;F="))
    }

    /// The whole script is ONE single-quoted `sh -c` argument, so it must contain no
    /// single quote of its own: exactly the two delimiters, at the ends. The typed
    /// launch too.
    func testDirectLaunchCommandHasOnlyTheTwoOuterSingleQuotes() {
        let longest = String(repeating: "n", count: maxTmuxSessionNameLength)
        for cmd in [plainTmuxDirectLaunchCommand(sessionName: "semicolyn", nonce: nonce),
                    plainTmuxLaunchCommand(sessionName: longest)] {
            XCTAssertEqual(cmd.filter { $0 == "'" }.count, 2, cmd)
            XCTAssertTrue(cmd.hasPrefix("sh -c '"))
            XCTAssertTrue(cmd.hasSuffix("'"))
        }
    }

    /// Detaching or exiting tmux must leave the user at their login shell, not end the
    /// Mosh session: attach is NOT exec'd, and is followed by the shell fallback.
    func testDirectAttachIsNotExecAndIsFollowedByLoginShell() {
        let cmd = plainTmuxDirectLaunchCommand(sessionName: "semicolyn", nonce: nonce)
        XCTAssertTrue(cmd.contains(#"-l;};tmux new -A -s $S "#))
        XCTAssertTrue(cmd.hasSuffix(##"#{pane_current_command}";printf $F END;exec "${SHELL:-sh}" -l'"##), cmd)
        XCTAssertFalse(cmd.contains("exec tmux"))
    }

    /// tmux missing from the non-interactive PATH prints the distinct marker and hands the
    /// user their interactive login shell instead of a `tmux: not found` line.
    func testDirectMissingTmuxPrintsMarkerThenExecsLoginShell() {
        let cmd = plainTmuxDirectLaunchCommand(sessionName: "semicolyn", nonce: nonce)
        XCTAssertTrue(cmd.contains(#"command -v tmux >/dev/null||{ printf "SEMICOLYN_%s_%s\n" NOTMUX Xy7Qk2Ma;exec "${SHELL:-sh}" -l;};"#))
        XCTAssertFalse(containsPlainTmuxNoTmuxMarker(cmd, nonce: nonce))   // printf-split, like the sentinel
    }

    /// Same spawn budget as the in-band launch: the attach is a plain call.
    func testDirectLaunchCommandSpawnsOneTmuxClient() {
        XCTAssertEqual(tmuxInvocations(in: plainTmuxDirectLaunchCommand(sessionName: "semicolyn", nonce: nonce)),
                       ["tmux new"])
    }

    /// The attach is SHARED with the in-band launch, not a copy: both variants carry the
    /// identical text from `tmux new` up to the end marker, for any session name, and it
    /// names the session only through `$S`.
    func testDirectAndInBandShareTheAttach() throws {
        for name in ["semicolyn", "a", "work-1", String(repeating: "n", count: maxTmuxSessionNameLength)] {
            let inBand = try sharedBody(plainTmuxLaunchCommand(sessionName: name))
            let direct = try sharedBody(plainTmuxDirectLaunchCommand(sessionName: name, nonce: nonce))
            XCTAssertEqual(inBand, attach, name)
            XCTAssertEqual(direct, attach, name)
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
        XCTAssertEqual(other.utf8.count, 321)   // 311 + 9 + 1
        XCTAssertEqual(other.components(separatedBy: "NOTMUX Q").count, 2)   // the nonce appears once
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

    /// The text from the attach's `tmux new` up to the end marker (excluding the
    /// variant's own prologue and ending).
    private func sharedBody(_ cmd: String) throws -> String {
        let start = try XCTUnwrap(cmd.range(of: "tmux new"))
        let end = try XCTUnwrap(cmd.range(of: ";printf $F END")).lowerBound
        return String(cmd[start.lowerBound..<end])
    }
}
