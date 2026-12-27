// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import SemicolynKit

/// Smart punctuation (D1, D1a, D1b): the chip's auto-space retracts before the very next
/// key when it is one retracting mark.
final class AutoSpaceRetractionTests: XCTestCase {
    private func armed(_ kind: LineKind) -> AutoSpaceRetraction {
        var r = AutoSpaceRetraction()
        r.arm(lineKind: kind)
        return r
    }

    private func byte(_ c: Character) -> UInt8 { c.asciiValue! }

    func testProseAndUndecidedSwapTheSpaceAfterSixMarks() {
        for kind in [LineKind.prose, .undecided] { for mark in ".,;:!?" {
            var r = armed(kind)
            let out = r.bytes(for: [byte(mark)])
            XCTAssertEqual(out.bytes, [0x7f, byte(mark), 0x20], "\(kind) \(mark)")
            XCTAssertEqual(out.action, .swapped)
            XCTAssertTrue(r.isArmed, "the moved space is still the keyboard's")
        } }
    }

    func testProseParenOnlyRetracts() {
        var r = armed(.prose)
        let out = r.bytes(for: [byte(")")])
        XCTAssertEqual(out.bytes, [0x7f, byte(")")])
        XCTAssertEqual(out.action, .retracted)
        XCTAssertFalse(r.isArmed)
    }

    func testRepeatedMarksKeepJoiningTheWord() {
        // `word ` + `?` + `!` reads `word?! `; `word ` + `...` reads `word... `.
        var r = armed(.prose)
        XCTAssertEqual(r.bytes(for: [byte("?")]).bytes, [0x7f, byte("?"), 0x20])
        XCTAssertEqual(r.bytes(for: [byte("!")]).bytes, [0x7f, byte("!"), 0x20])
        // A closing paren after a swap retracts the moved space: `(see word.)`.
        XCTAssertEqual(r.bytes(for: [byte(")")]).bytes, [0x7f, byte(")")])
        XCTAssertFalse(r.isArmed)
    }

    func testLetterAfterASwapKeepsTheMovedSpace() {
        var r = armed(.prose)
        _ = r.bytes(for: [byte(".")])
        let out = r.bytes(for: [byte("T")])
        XCTAssertEqual(out.bytes, [byte("T")])
        XCTAssertEqual(out.action, .kept)
        XCTAssertFalse(r.isArmed)
    }

    func testCommandLinesRetractOnlyCommaSemicolonColonParen() {
        for kind in [LineKind.command] {
            for mark in ",;:)" {
                var r = armed(kind)
                let out = r.bytes(for: [byte(mark)])
                XCTAssertEqual(out.bytes, [0x7f, byte(mark)], "\(kind) \(mark): no space added")
                XCTAssertEqual(out.action, .retracted)
            }
            for mark in ".!?" {
                var r = armed(kind)
                let out = r.bytes(for: [byte(mark)])
                XCTAssertEqual(out.bytes, [byte(mark)], "\(kind) \(mark): D1a/D1b keep the space")
                XCTAssertEqual(out.action, .kept)
                XCTAssertFalse(r.isArmed)
            }
        }
    }

    func testUnarmedPassesEveryMarkThrough() {
        var r = AutoSpaceRetraction()
        for mark in ".,;:!?)" {
            let out = r.bytes(for: [byte(mark)])
            XCTAssertEqual(out.bytes, [byte(mark)])
            XCTAssertEqual(out.action, .none)
        }
    }

    func testAnyOtherKeyKeepsTheSpaceAndDisarms() {
        for key in ["\"", "(", "|", "-", "/", "a", " ", ".x"] {
            var r = armed(.prose)
            let out = r.bytes(for: Array(key.utf8))
            XCTAssertEqual(out.bytes, Array(key.utf8), key)
            XCTAssertEqual(out.action, .kept, key)
            // The second key, even a mark, is never retracted.
            let second = r.bytes(for: [byte(".")])
            XCTAssertEqual(second.bytes, [byte(".")], key)
            XCTAssertEqual(second.action, .none, key)
        }
    }

    func testTerminalReportsPassThroughWithoutDisarming() {
        for report in ["\u{1b}[?1;2c", "\u{1b}[12;5R", "\u{1b}[I", "\u{1b}[O", "\u{1b}]11;rgb:0/0/0\u{07}",
                       "\u{1b}P1$r0m\u{1b}\\"] {
            var r = armed(.prose)
            let out = r.bytes(for: Array(report.utf8))
            XCTAssertEqual(out.bytes, Array(report.utf8))
            XCTAssertEqual(out.action, .reportPassedThrough, report.debugDescription)
            XCTAssertEqual(r.bytes(for: [byte(".")]).bytes, [0x7f, byte("."), 0x20], "still armed")
        }
    }

    func testCursorKeysAndMouseReportsAreKeys() {
        for key in ["\u{1b}[D", "\u{1b}[<0;10;5M", "\u{1b}OD"] {
            var r = armed(.prose)
            XCTAssertEqual(r.bytes(for: Array(key.utf8)).action, .kept, key.debugDescription)
            XCTAssertFalse(r.isArmed)
        }
    }

    func testEmptyChunkKeepsItArmed() {
        var r = armed(.prose)
        XCTAssertEqual(r.bytes(for: []).action, .none)
        XCTAssertTrue(r.isArmed)
    }

    func testReportLengthBoundIs64Bytes() {
        // `ESC ] ` + body + BEL: 64 bytes is a report, 65 is a key.
        let body64 = [UInt8](repeating: UInt8(ascii: "a"), count: 61)
        var r = armed(.prose)
        XCTAssertEqual(r.bytes(for: [0x1b, 0x5d] + body64 + [0x07]).action, .reportPassedThrough)
        var r2 = armed(.prose)
        XCTAssertEqual(r2.bytes(for: [0x1b, 0x5d] + body64 + [0x61, 0x07]).action, .kept)
        XCTAssertFalse(r2.isArmed)
    }

    func testDisarm() {
        var r = armed(.prose)
        r.disarm()
        let out = r.bytes(for: [byte(".")])
        XCTAssertEqual(out.bytes, [byte(".")])
        XCTAssertEqual(out.action, .none)
    }

    func testEndsWithAutoSpace() throws {
        let completion = try XCTUnwrap(acceptanceEdit(for: Suggestion(text: "github", kind: .completion, score: 1),
                                                      line: "git"))
        XCTAssertTrue(completion.endsWithAutoSpace)
        let path = try XCTUnwrap(acceptanceEdit(for: Suggestion(text: "src/", kind: .completion, score: 1),
                                                line: "cd sr"))
        XCTAssertFalse(path.endsWithAutoSpace, "no space after `/`")
        let flag = try XCTUnwrap(acceptanceEdit(for: Suggestion(text: "--name=", kind: .completion, score: 1),
                                                line: "x --na"))
        XCTAssertFalse(flag.endsWithAutoSpace, "no space after `=`")
    }
}

/// The tracker re-joins a token whose committing space a DEL took back (one level).
final class TrackerReopenTests: XCTestCase {
    private func bytes(_ s: String) -> [UInt8] { Array(s.utf8) }

    func testDelAfterSpaceRejoinsTheTokenInOneChunk() {
        var t = InputTokenTracker()
        let committed = t.observe(bytes("word \u{7f}. next\r"))
        XCTAssertEqual(committed, [CommittedToken(token: "word.", previous: nil),
                                   CommittedToken(token: "next", previous: "word.")])
        XCTAssertEqual(t.reopenedTokens, 0, "withdrawn from its own chunk")
    }

    func testDelInALaterChunkCountsAReopenedToken() {
        var t = InputTokenTracker()
        XCTAssertEqual(t.observe(bytes("echo word ")), [CommittedToken(token: "echo", previous: nil),
                                                       CommittedToken(token: "word", previous: "echo")])
        XCTAssertEqual(t.observe([0x7f]), [])
        XCTAssertEqual(t.reopenedTokens, 1)
        XCTAssertEqual(t.current, "word")
        XCTAssertEqual(t.line, "echo word")
        XCTAssertEqual(t.observe(bytes(". x ")),
                       [CommittedToken(token: "word.", previous: "echo"),
                        CommittedToken(token: "x", previous: "word.", previous2: "echo")])
    }

    func testReportBetweenSpaceAndDelStillReopens() {
        var t = InputTokenTracker()
        _ = t.observe(bytes("word "))
        _ = t.observe(bytes("\u{1b}[?1;2c"))
        _ = t.observe([0x7f])
        XCTAssertEqual(t.reopenedTokens, 1)
        XCTAssertEqual(t.current, "word")
    }

    func testHeaderReopenKeepsTheCredentialDropped() {
        var t = InputTokenTracker()
        var kept = t.observe(bytes("curl -H \"Authorization "))
        _ = t.observe([0x7f])
        XCTAssertEqual(t.reopenedTokens, 1)
        kept.removeLast()   // the App's pop for a reopened token
        let dropsBefore = t.droppedAsSecret
        kept += t.observe(bytes(": Bearer abc\r"))
        XCTAssertEqual(kept.map(\.token), ["curl", "-H", "\"Authorization:"])
        XCTAssertEqual(t.droppedAsSecret - dropsBefore, 2, "`Bearer` and `abc`")
    }

    func testReopenedSecretValueStaysDropped() {
        var t = InputTokenTracker()
        var kept = t.observe(bytes("mysql -p hunter2 "))
        XCTAssertEqual(kept.map(\.token), ["mysql", "-p"])
        kept += t.observe([0x7f])
        XCTAssertEqual(t.reopenedTokens, 0, "a dropped secret was never returned")
        XCTAssertEqual(t.current, "", "the secret's text is not restored")
        kept += t.observe(bytes("x ok\r"))
        XCTAssertEqual(kept, [CommittedToken(token: "mysql", previous: nil),
                              CommittedToken(token: "-p", previous: "mysql"),
                              CommittedToken(token: "ok", previous: "-p", previous2: "mysql")])
    }

    func testOnlyTheByteRightAfterTheSpaceReopens() {
        var t = InputTokenTracker()
        _ = t.observe(bytes("word  "))
        _ = t.observe([0x7f])
        XCTAssertEqual(t.reopenedTokens, 0, "two spaces: the DEL removes the second")
        XCTAssertEqual(t.current, "")

        var u = InputTokenTracker()
        _ = u.observe(bytes("word a"))
        _ = u.observe([0x7f, 0x7f])
        XCTAssertEqual(u.reopenedTokens, 0, "deleting back over a typed letter, then the space")
        XCTAssertEqual(u.current, "")
    }
}
