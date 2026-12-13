// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import SemicolynKit

/// `describeAuthFailure` and `shouldTryKeyboardInteractive`: specific sign-in failure copy.
final class AuthFailureTests: XCTestCase {
    private let key = UUID(uuidString: "00000000-0000-0000-0000-00000000000A")!

    private func outcome(_ attempts: [AuthAttempt], skipped: [UUID] = [], keyErrors: [UUID] = [],
                         result: AuthAttemptResult = .failure) -> AuthSequenceOutcome {
        AuthSequenceOutcome(attempts: attempts, skippedWithoutKey: skipped, keyErrors: keyErrors, result: result)
    }

    // MARK: describeAuthFailure

    func testWrongPasswordOnlyAsksToRecheckThePassword() {
        let f = describeAuthFailure(outcome: outcome([.password]),
                                    remainingMethods: ["password", "keyboard-interactive"], keyName: nil)
        XCTAssertEqual(f.cause, .passwordRejected)
        XCTAssertEqual(f.title, "Wrong password")
        XCTAssertEqual(f.message, "The server didn't accept that password. Check it and try again.")
        XCTAssertTrue(f.isPasswordProblem)
    }

    func testPasswordWithUnknownServerMethodsIsStillWrongPassword() {
        let f = describeAuthFailure(outcome: outcome([.password]), remainingMethods: [], keyName: nil)
        XCTAssertEqual(f.cause, .passwordRejected)
    }

    func testServerThatDoesNotAcceptPasswordsSaysSoAndListsWhatItAccepts() {
        let f = describeAuthFailure(outcome: outcome([.password]), remainingMethods: ["publickey"], keyName: nil)
        XCTAssertEqual(f.cause, .methodNotAccepted)
        XCTAssertEqual(f.title, "Password sign-in isn't allowed")
        XCTAssertTrue(f.message.contains("accepts an SSH key"), f.message)
        XCTAssertFalse(f.isPasswordProblem)
    }

    func testRejectedKeyNamesTheKeyAndPointsToInstalling() {
        let f = describeAuthFailure(outcome: outcome([.publickey(key)]),
                                    remainingMethods: ["publickey"], keyName: "Work laptop")
        XCTAssertEqual(f.cause, .keyRejected)
        XCTAssertEqual(f.title, "Key not accepted")
        XCTAssertTrue(f.message.contains("\"Work laptop\""), f.message)
        XCTAssertTrue(f.message.contains("Copy install command"), f.message)
        XCTAssertFalse(f.isPasswordProblem)
    }

    func testRejectedKeyWithoutANameFallsBackToGenericWording() {
        let f = describeAuthFailure(outcome: outcome([.publickey(key)]), remainingMethods: [], keyName: nil)
        XCTAssertEqual(f.cause, .keyRejected)
        XCTAssertTrue(f.message.contains("this host's key"), f.message)
    }

    func testKeyAndPasswordBothRejected() {
        let f = describeAuthFailure(outcome: outcome([.publickey(key), .password]),
                                    remainingMethods: ["publickey", "password"], keyName: "Phone")
        XCTAssertEqual(f.cause, .keyAndPasswordRejected)
        XCTAssertTrue(f.message.contains("password or the key \"Phone\""), f.message)
        XCTAssertTrue(f.isPasswordProblem)
    }

    func testKeyNotOnThisDevice() {
        let f = describeAuthFailure(outcome: outcome([], skipped: [key]), remainingMethods: [], keyName: nil)
        XCTAssertEqual(f.cause, .keyNotOnDevice)
        XCTAssertEqual(f.title, "Key not on this device")
        XCTAssertTrue(f.message.contains("isn't on this device"), f.message)
    }

    func testWrongPasswordWinsOverAMissingKey() {
        // A password was sent and refused: that is what the user can act on right now.
        let f = describeAuthFailure(outcome: outcome([.password], skipped: [key]),
                                    remainingMethods: ["password"], keyName: nil)
        XCTAssertEqual(f.cause, .passwordRejected)
    }

    func testUnusableKey() {
        let f = describeAuthFailure(outcome: outcome([], keyErrors: [key]), remainingMethods: [], keyName: nil)
        XCTAssertEqual(f.cause, .keyUnusable)
    }

    func testKeyboardInteractiveRejected() {
        let f = describeAuthFailure(outcome: outcome([.password, .keyboardInteractive]),
                                    remainingMethods: ["keyboard-interactive"], keyName: nil)
        XCTAssertEqual(f.cause, .keyboardInteractiveRejected)
        XCTAssertTrue(f.message.contains("didn't accept your answers"), f.message)
        XCTAssertFalse(f.isPasswordProblem)
    }

    func testPartialSuccessWithoutKeyboardInteractiveNamesTheMissingMethod() {
        let f = describeAuthFailure(outcome: outcome([.publickey(key)], result: .partialSuccess),
                                    remainingMethods: ["gssapi-with-mic"], keyName: nil)
        XCTAssertEqual(f.cause, .secondFactorIncomplete)
        XCTAssertEqual(f.title, "More sign-in steps needed")
        XCTAssertTrue(f.message.contains("it asked for Kerberos"), f.message)
    }

    func testPartialSuccessAfterKeyboardInteractiveAsksToCheckAnswers() {
        let f = describeAuthFailure(outcome: outcome([.publickey(key), .keyboardInteractive], result: .partialSuccess),
                                    remainingMethods: ["keyboard-interactive"], keyName: nil)
        XCTAssertEqual(f.cause, .secondFactorIncomplete)
        XCTAssertTrue(f.message.contains("check each answer"), f.message)
    }

    func testNothingTriedIsAGenericSignInFailure() {
        let f = describeAuthFailure(outcome: outcome([]), remainingMethods: [], keyName: nil)
        XCTAssertEqual(f.cause, .unknown)
        XCTAssertEqual(f.title, "Sign-in failed")
    }

    // MARK: shouldTryKeyboardInteractive

    func testKeyboardInteractiveOnlyServerAfterFailure() {
        XCTAssertTrue(shouldTryKeyboardInteractive(after: .failure, remainingMethods: ["keyboard-interactive"]))
        XCTAssertTrue(shouldTryKeyboardInteractive(after: .failure,
                                                   remainingMethods: ["publickey", "keyboard-interactive"]))
    }

    func testServerThatStillAcceptsPasswordIsNotAskedAgain() {
        XCTAssertFalse(shouldTryKeyboardInteractive(after: .failure,
                                                    remainingMethods: ["password", "keyboard-interactive"]))
    }

    func testPartialSuccessGoesToKeyboardInteractiveEvenIfPasswordIsListed() {
        XCTAssertTrue(shouldTryKeyboardInteractive(after: .partialSuccess,
                                                   remainingMethods: ["password", "keyboard-interactive"]))
    }

    func testNotOfferedMeansNotTried() {
        XCTAssertFalse(shouldTryKeyboardInteractive(after: .failure, remainingMethods: ["publickey"]))
        XCTAssertFalse(shouldTryKeyboardInteractive(after: .partialSuccess, remainingMethods: []))
        XCTAssertFalse(shouldTryKeyboardInteractive(after: .failure, remainingMethods: []))
    }

    func testSuccessIsNeverFollowedByPrompts() {
        XCTAssertFalse(shouldTryKeyboardInteractive(after: .success, remainingMethods: ["keyboard-interactive"]))
    }
}
