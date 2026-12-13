// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import SemicolynKit

/// `describeAuthFailure` and `shouldTryKeyboardInteractive`: specific sign-in failure copy.
/// Every case below is driven through the real `authenticateInOrder`, so the outcomes
/// fed to the wording are ones the app can actually produce.
final class AuthFailureTests: XCTestCase {
    private let key = UUID(uuidString: "00000000-0000-0000-0000-00000000000A")!

    private struct Broken: Error {}

    /// What the fake server and device do in one sign-in.
    private struct Scenario {
        var identities: [UUID] = []
        /// Identities whose key is on this device (others are skipped).
        var onDevice: Set<UUID> = []
        /// Identities whose key can't be read (a Keychain error).
        var unreadable: Set<UUID> = []
        var keyVerdict: AuthAttemptResult = .failure
        var password = ""
        var passwordVerdict: AuthAttemptResult = .failure
        var remaining: [String] = []
        var promptsVerdict: AuthAttemptResult = .failure
        var keyName: String?
    }

    private func failure(_ s: Scenario) async throws -> ConnectFailure {
        let outcome = try await authenticateInOrder(
            identities: s.identities, password: s.password,
            loadKey: { id in
                if s.unreadable.contains(id) { throw Broken() }
                return s.onDevice.contains(id) ? "KEY" : nil
            },
            tryKey: { _, _ in s.keyVerdict },
            tryPassword: { _ in s.passwordVerdict },
            remainingMethods: { s.remaining },
            tryKeyboardInteractive: { s.promptsVerdict })
        return describeAuthFailure(outcome: outcome, remainingMethods: s.remaining, keyName: s.keyName)
    }

    // MARK: describeAuthFailure

    func testWrongPasswordOnlyAsksToRecheckThePassword() async throws {
        let f = try await failure(Scenario(password: "pw", remaining: ["password", "keyboard-interactive"]))
        XCTAssertEqual(f.cause, .passwordRejected)
        XCTAssertEqual(f.title, "Wrong password")
        XCTAssertEqual(f.message, "The server didn't accept that password. Check it and try again.")
        XCTAssertTrue(f.isPasswordProblem)
    }

    func testPasswordWithUnknownServerMethodsIsStillWrongPassword() async throws {
        let f = try await failure(Scenario(password: "pw"))
        XCTAssertEqual(f.cause, .passwordRejected)
    }

    func testServerThatDoesNotAcceptPasswordsSaysSoAndListsWhatItAccepts() async throws {
        let f = try await failure(Scenario(password: "pw", remaining: ["publickey"]))
        XCTAssertEqual(f.cause, .methodNotAccepted)
        XCTAssertEqual(f.title, "Password sign-in isn't allowed")
        XCTAssertTrue(f.message.contains("accepts an SSH key"), f.message)
        XCTAssertFalse(f.isPasswordProblem)
    }

    func testRejectedKeyNamesTheKeyAndPointsToInstalling() async throws {
        let f = try await failure(Scenario(identities: [key], onDevice: [key], remaining: ["publickey"],
                                           keyName: "Work laptop"))
        XCTAssertEqual(f.cause, .keyRejected)
        XCTAssertEqual(f.title, "Key not accepted")
        XCTAssertTrue(f.message.contains("\"Work laptop\""), f.message)
        XCTAssertTrue(f.message.contains("Copy install command"), f.message)
        XCTAssertFalse(f.isPasswordProblem)
    }

    func testRejectedKeyWithoutANameFallsBackToGenericWording() async throws {
        let f = try await failure(Scenario(identities: [key], onDevice: [key]))
        XCTAssertEqual(f.cause, .keyRejected)
        XCTAssertTrue(f.message.contains("this host's key"), f.message)
    }

    func testKeyAndPasswordBothRejected() async throws {
        let f = try await failure(Scenario(identities: [key], onDevice: [key], password: "pw",
                                           remaining: ["publickey", "password"], keyName: "Phone"))
        XCTAssertEqual(f.cause, .keyAndPasswordRejected)
        XCTAssertTrue(f.message.contains("password or the key \"Phone\""), f.message)
        XCTAssertTrue(f.isPasswordProblem)
    }

    func testKeyNotOnThisDeviceWithNoPassword() async throws {
        let f = try await failure(Scenario(identities: [key]))
        XCTAssertEqual(f.cause, .keyNotOnDevice)
        XCTAssertEqual(f.title, "Key not on this device")
        XCTAssertTrue(f.message.contains("isn't on this device"), f.message)
    }

    func testWrongPasswordWinsOverAMissingKey() async throws {
        // A password was sent and refused: that is what the user can act on right now.
        let f = try await failure(Scenario(identities: [key], password: "pw", remaining: ["password"]))
        XCTAssertEqual(f.cause, .passwordRejected)
    }

    func testUnreadableKeyWithNoPasswordIsAKeyProblemNotAWrongPassword() async throws {
        let f = try await failure(Scenario(identities: [key], onDevice: [key], unreadable: [key]))
        XCTAssertEqual(f.cause, .keyUnusable)
        XCTAssertEqual(f.title, "Couldn't use the key")
        XCTAssertFalse(f.isPasswordProblem)
    }

    func testNothingToTryIsAGenericSignInFailure() async throws {
        let f = try await failure(Scenario())
        XCTAssertEqual(f.cause, .unknown)
        XCTAssertEqual(f.title, "Sign-in failed")
    }

    func testKeyboardInteractiveRejected() async throws {
        let f = try await failure(Scenario(password: "pw", remaining: ["keyboard-interactive"]))
        XCTAssertEqual(f.cause, .keyboardInteractiveRejected)
        XCTAssertTrue(f.message.contains("didn't accept your answers"), f.message)
        XCTAssertFalse(f.isPasswordProblem)
    }

    func testPartialSuccessWithoutKeyboardInteractiveNamesTheMissingMethod() async throws {
        let f = try await failure(Scenario(identities: [key], onDevice: [key], keyVerdict: .partialSuccess,
                                           remaining: ["gssapi-with-mic"]))
        XCTAssertEqual(f.cause, .secondFactorIncomplete)
        XCTAssertEqual(f.title, "More sign-in steps needed")
        XCTAssertTrue(f.message.contains("it asked for Kerberos"), f.message)
    }

    func testPartialSuccessAfterKeyboardInteractiveAsksToCheckAnswers() async throws {
        let f = try await failure(Scenario(identities: [key], onDevice: [key], keyVerdict: .partialSuccess,
                                           remaining: ["keyboard-interactive"], promptsVerdict: .partialSuccess))
        XCTAssertEqual(f.cause, .secondFactorIncomplete)
        XCTAssertTrue(f.message.contains("check each answer"), f.message)
    }

    func testConnectionLostDuringPromptsHasItsOwnCopy() async throws {
        let f = try await failure(Scenario(password: "pw", remaining: ["keyboard-interactive"],
                                           promptsVerdict: .disconnected))
        XCTAssertEqual(f.cause, .connectionClosed)
        XCTAssertEqual(f.title, "Sign-in interrupted")
        XCTAssertEqual(f.message, "The server closed the sign-in while waiting. Try again.")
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

    func testSuccessCancelAndDisconnectAreNeverFollowedByPrompts() {
        for result in [AuthAttemptResult.success, .cancelled, .disconnected] {
            XCTAssertFalse(shouldTryKeyboardInteractive(after: result, remainingMethods: ["keyboard-interactive"]),
                           "\(result)")
        }
    }
}
