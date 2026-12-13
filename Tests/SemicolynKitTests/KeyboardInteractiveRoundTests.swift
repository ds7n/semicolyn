// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import SemicolynKit

/// `KeyboardInteractiveRound` and its fields: how a server round is shown and when it can be sent.
final class KeyboardInteractiveRoundTests: XCTestCase {
    func testLabelStripsTheTrailingColonAndSpaces() {
        XCTAssertEqual(KeyboardInteractiveField(prompt: "Password: ", echo: false).label, "Password")
        XCTAssertEqual(KeyboardInteractiveField(prompt: "Verification code:", echo: false).label, "Verification code")
        XCTAssertEqual(KeyboardInteractiveField(prompt: "Enter PIN::", echo: false).label, "Enter PIN")
    }

    func testBlankPromptGetsAGenericLabel() {
        XCTAssertEqual(KeyboardInteractiveField(prompt: "", echo: true).label, "Response")
        XCTAssertEqual(KeyboardInteractiveField(prompt: " : ", echo: true).label, "Response")
    }

    func testTitleUsesTheServersNameOrDefaults() {
        XCTAssertEqual(KeyboardInteractiveRound(name: "Two-factor", instructions: "", fields: []).title, "Two-factor")
        XCTAssertEqual(KeyboardInteractiveRound(name: "  \n", instructions: "", fields: []).title, "Sign in")
        XCTAssertEqual(KeyboardInteractiveRound(name: "", instructions: "", fields: []).title, "Sign in")
    }

    func testInstructionTextIsTrimmedOrNil() {
        XCTAssertEqual(KeyboardInteractiveRound(name: "", instructions: "\nUse your app.\n", fields: []).instructionText,
                       "Use your app.")
        XCTAssertNil(KeyboardInteractiveRound(name: "", instructions: " \n ", fields: []).instructionText)
    }

    func testCanSubmitNeedsOneAnswerPerFieldAndAllowsEmptyOnes() {
        let round = KeyboardInteractiveRound(
            name: "", instructions: "",
            fields: [KeyboardInteractiveField(prompt: "Password:", echo: false),
                     KeyboardInteractiveField(prompt: "Code:", echo: false)])
        XCTAssertTrue(round.canSubmit(answers: ["a", "b"]))
        XCTAssertTrue(round.canSubmit(answers: ["a", ""]), "an empty answer is valid")
        XCTAssertTrue(round.canSubmit(answers: ["", ""]))
        XCTAssertFalse(round.canSubmit(answers: ["a"]))
        XCTAssertFalse(round.canSubmit(answers: ["a", "b", "c"]))
        XCTAssertFalse(round.canSubmit(answers: []))
    }
}
