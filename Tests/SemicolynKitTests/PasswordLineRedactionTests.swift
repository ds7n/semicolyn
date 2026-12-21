// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import SemicolynKit

/// The keystroke-log redaction predicate (`currentLineRedaction`): redact a line with
/// positive evidence of a secret (a password prompt, or keystrokes that did not echo),
/// and only those. Deliberately NOT the learn gate, which fails closed and so marked
/// every tmux/Mosh line and the first key of every line as a password line.
final class PasswordLineRedactionTests: XCTestCase {
    /// A detector primed with `prompt` as the output before the line.
    private func primed(_ prompt: String) -> PasswordEntryDetector {
        var d = PasswordEntryDetector()
        d.noteOutput(Array(prompt.utf8))
        d.resetLine()
        return d
    }

    /// Types `typed` against a scripted oracle, settles the batch with `cellFor` and
    /// `finalCursor`, and returns the detector.
    private func oracleLine(typed: String, alt: Bool, echoBytes: Bool,
                            cellFor: @escaping (Int, Unicode.Scalar) -> EchoCell?,
                            finalCursor: EchoCursor?) -> PasswordEntryDetector {
        var d = PasswordEntryDetector()
        let oracle = ScriptedEchoOracle()
        oracle.isAlternateBuffer = alt
        d.setOracle(oracle)
        d.noteOutput(Array("$ ".utf8))
        d.resetLine()
        let scalars = Array(typed.unicodeScalars)
        for ch in scalars {
            d.noteInput(Array(String(ch).utf8))
            if echoBytes { d.noteOutput(Array(String(ch).utf8)) }
        }
        oracle.cellAt = { r, c in
            guard r == 0, c >= 0, c < scalars.count else { return EchoCell(scalar: nil) }
            return cellFor(c, scalars[c])
        }
        oracle.nextCursor = finalCursor
        d.settleLine(scalars: scalars, from: EchoCursor(row: 0, col: 0))
        return d
    }

    /// Byte-count path (no oracle): `typed` printable characters, of which `echoed`
    /// came back in output.
    private func byteLine(typed: Int, echoed: Int) -> PasswordEntryDetector {
        var d = primed("$ ")
        for i in 0..<typed {
            d.noteInput([UInt8(ascii: "a")])
            if i < echoed { d.noteOutput([UInt8(ascii: "a")]) }
        }
        return d
    }

    // MARK: - Prompt-detected lines are redacted from the first key

    func testPasswordPromptRedactsBeforeTheFirstKey() {
        XCTAssertEqual(primed("Password: ").currentLineRedaction(), .prompt)
    }

    func testSudoPromptRedacts() {
        XCTAssertEqual(primed("[sudo] password for alice: ").currentLineRedaction(), .prompt)
    }

    func testSSHPassphrasePromptRedacts() {
        XCTAssertEqual(primed("Enter passphrase for key '/home/a/.ssh/id_ed25519': ").currentLineRedaction(),
                       .prompt)
    }

    func testVerificationCodePromptRedacts() {
        XCTAssertEqual(primed("Verification code: ").currentLineRedaction(), .prompt)
    }

    // The prompt stays in force while the (hidden) answer is typed.
    func testPromptLineStaysRedactedWhileTyping() {
        var d = primed("alice@host's password: ")
        for b in Array("hunter2".utf8) { d.noteInput([b]) }
        XCTAssertEqual(d.currentLineRedaction(), .prompt)
    }

    // A prompt that lands after typing started (`read -p "Password: "`).
    func testPromptArrivingMidLineRedacts() {
        var d = primed("$ ")
        d.noteInput(Array("x".utf8))
        d.noteOutput(Array("x".utf8))
        d.noteOutput(Array("\r\nPassword: ".utf8))
        XCTAssertEqual(d.currentLineRedaction(), .prompt)
    }

    // An ordinary prompt mentioning a password mid-line is not a password prompt.
    func testWordPasswordMidOutputDoesNotRedact() {
        XCTAssertNil(primed("password manager ready\r\n$ ").currentLineRedaction())
    }

    // MARK: - Ordinary lines are not flagged (the fixed false positives)

    // tmux / Mosh: the outer terminal sits on the alternate buffer all session. An
    // ordinary echoed line is not flagged, though the learn gate (fail-closed) still
    // declines it for `.alt`.
    func testOrdinaryAltScreenLineIsNotFlagged() {
        let typed = "ls -la"
        let d = oracleLine(typed: typed, alt: true, echoBytes: true,
                           cellFor: { _, scalar in EchoCell(scalar: scalar) },
                           finalCursor: EchoCursor(row: 0, col: typed.unicodeScalars.count))
        XCTAssertNil(d.currentLineRedaction())
        XCTAssertEqual(d.committedLineVerdict(), .init(learn: false, reason: .alt))
    }

    // Outside tmux, the first key of a line has no evidence either way: not flagged,
    // though the learn gate declines an empty line.
    func testFirstKeyOutsideTmuxIsNotFlagged() {
        let fresh = primed("$ ")
        XCTAssertNil(fresh.currentLineRedaction())
        XCTAssertFalse(fresh.shouldLearnCommittedLine())
        var one = fresh
        one.noteInput(Array("l".utf8))   // typed, echo not back yet
        XCTAssertNil(one.currentLineRedaction())
    }

    // With an oracle, a line whose keystrokes have not been checked yet is not flagged.
    func testUncheckedOracleLineIsNotFlagged() {
        var d = PasswordEntryDetector()
        let oracle = ScriptedEchoOracle()
        d.setOracle(oracle)
        d.noteOutput(Array("$ ".utf8))
        d.resetLine()
        d.noteInput(Array("g".utf8))
        XCTAssertNil(d.currentLineRedaction())
    }

    func testFullyEchoedOracleLineIsNotFlagged() {
        let typed = "kubectl"
        let d = oracleLine(typed: typed, alt: false, echoBytes: true,
                           cellFor: { _, scalar in EchoCell(scalar: scalar) },
                           finalCursor: EchoCursor(row: 0, col: typed.unicodeScalars.count))
        XCTAssertNil(d.currentLineRedaction())
    }

    // Boundary: a strict majority echoed (2 of 3) is not flagged.
    func testMajorityEchoedOracleLineIsNotFlagged() {
        let d = oracleLine(typed: "abc", alt: false, echoBytes: true,
                           cellFor: { i, scalar in i < 2 ? EchoCell(scalar: scalar) : EchoCell(scalar: nil) },
                           finalCursor: EchoCursor(row: 0, col: 3))
        XCTAssertNil(d.currentLineRedaction())
    }

    // MARK: - Hidden echo is redacted

    // Echo off: the cursor never moved.
    func testHiddenOracleLineIsRedacted() {
        let d = oracleLine(typed: "hunter2", alt: false, echoBytes: false,
                           cellFor: { _, _ in EchoCell(scalar: nil) },
                           finalCursor: EchoCursor(row: 0, col: 0))
        XCTAssertEqual(d.currentLineRedaction(), .hiddenEcho)
    }

    // Also on the alternate buffer (a hidden prompt inside tmux).
    func testHiddenOracleLineOnAltScreenIsRedacted() {
        let d = oracleLine(typed: "hunter2", alt: true, echoBytes: false,
                           cellFor: { _, _ in EchoCell(scalar: nil) },
                           finalCursor: EchoCursor(row: 0, col: 0))
        XCTAssertEqual(d.currentLineRedaction(), .hiddenEcho)
    }

    // A mask (`*`) instead of the characters.
    func testMaskedOracleLineIsRedacted() {
        let typed = "hunter2"
        let d = oracleLine(typed: typed, alt: false, echoBytes: false,
                           cellFor: { _, _ in EchoCell(scalar: "*") },
                           finalCursor: EchoCursor(row: 0, col: typed.unicodeScalars.count))
        XCTAssertEqual(d.currentLineRedaction(), .hiddenEcho)
    }

    // Boundary: a tie (1 of 2 echoed) is redacted (exclusion wins ties, like the learn gate).
    func testTieOracleLineIsRedacted() {
        let d = oracleLine(typed: "ab", alt: false, echoBytes: true,
                           cellFor: { i, scalar in i == 0 ? EchoCell(scalar: scalar) : EchoCell(scalar: "*") },
                           finalCursor: EchoCursor(row: 0, col: 2))
        XCTAssertEqual(d.currentLineRedaction(), .hiddenEcho)
    }

    // MARK: - Byte-count fallback (no oracle): boundaries

    func testBytesOneTypedNoneEchoedIsNotFlagged() {
        XCTAssertNil(byteLine(typed: 1, echoed: 0).currentLineRedaction())
    }

    func testBytesTwoTypedNoneEchoedIsRedacted() {
        XCTAssertEqual(byteLine(typed: 2, echoed: 0).currentLineRedaction(), .hiddenEcho)
    }

    func testBytesOneBehindIsNotFlagged() {
        XCTAssertNil(byteLine(typed: 3, echoed: 2).currentLineRedaction())
    }

    func testBytesTwoBehindIsRedacted() {
        XCTAssertEqual(byteLine(typed: 3, echoed: 1).currentLineRedaction(), .hiddenEcho)
    }

    func testBytesFullyEchoedIsNotFlagged() {
        XCTAssertNil(byteLine(typed: 5, echoed: 5).currentLineRedaction())
    }

    // MARK: - Per line

    // A hidden line's evidence does not carry into the next line.
    func testNextLineStartsClean() {
        var d = byteLine(typed: 4, echoed: 0)
        XCTAssertEqual(d.currentLineRedaction(), .hiddenEcho)
        d.noteInput([0x0d])
        d.noteOutput(Array("\r\n$ ".utf8))
        d.resetLine()
        XCTAssertNil(d.currentLineRedaction())
    }

    // The keystroke log marks a redacted line with its length only.
    func testRedactedLineLogsLengthOnly() {
        XCTAssertEqual(keystrokeLogDecision(event: "key", content: "s3cret", logContent: true,
                                            isPasswordLine: primed("Password: ").currentLineRedaction() != nil),
                       "key(REDACTED len=6 reason=password-line)")
        XCTAssertEqual(keystrokeLogDecision(event: "key", content: "ls", logContent: true,
                                            isPasswordLine: primed("$ ").currentLineRedaction() != nil),
                       "key(\"ls\")")
    }
}
