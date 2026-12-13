// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only

/// The server's own names for sign-in methods, in words.
private func methodLabel(_ wireName: String) -> String {
    switch wireName {
    case "publickey": return "an SSH key"
    case "password": return "a password"
    case "keyboard-interactive": return "keyboard-interactive prompts"
    case "gssapi-with-mic": return "Kerberos"
    case "hostbased": return "host-based sign-in"
    default: return wireName
    }
}

/// Why the sign-in failed, from what `authenticateInOrder` did and what the server
/// said it would still accept.
///
/// - Parameters:
///   - outcome: the sequence result (which methods ran, which keys were skipped).
///   - remainingMethods: the server's method names after the last attempt
///     (`Connection.remainingAuthMethods()`); empty when unknown.
///   - keyName: the display name of the key that was tried, to name it in the message.
public func describeAuthFailure(outcome: AuthSequenceOutcome, remainingMethods: [String],
                                keyName: String?) -> ConnectFailure {
    // A key counts as rejected only if the server gave a verdict on it; a key that
    // threw while being used (listed in `keyErrors`) is a local problem.
    let keyTried = outcome.attempts.contains {
        if case .publickey(let id) = $0 { return !outcome.keyErrors.contains(id) }
        return false
    }
    let passwordTried = outcome.attempts.contains(.password)
    let keyboardTried = outcome.attempts.contains(.keyboardInteractive)
    let keyLabel = keyName.map { "\"\($0)\"" } ?? "this host's key"

    if outcome.result == .disconnected {
        return ConnectFailure(
            cause: .connectionClosed, title: "Sign-in interrupted",
            message: "The server closed the sign-in while waiting. Try again.")
    }
    if outcome.result == .partialSuccess {
        let message = keyboardTried
            ? "The server accepted the first step but not the next one. Try again and check each answer."
            : "The server accepted the first step and wants another one that semicolyn can't do"
              + (remainingMethods.isEmpty ? "." : " (it asked for \(englishList(remainingMethods.map(methodLabel)))).")
        return ConnectFailure(cause: .secondFactorIncomplete, title: "More sign-in steps needed",
                              message: message)
    }
    if keyboardTried {
        return ConnectFailure(
            cause: .keyboardInteractiveRejected, title: "Sign-in rejected",
            message: "The server didn't accept your answers. Check the code or password and try again.")
    }
    if keyTried && passwordTried {
        return ConnectFailure(
            cause: .keyAndPasswordRejected, title: "Sign-in rejected",
            message: "The server didn't accept the password or the key \(keyLabel). Check the password, and "
                + "make sure the key's public key is installed on the server (SSH Keys, Copy install command).")
    }
    if keyTried {
        return ConnectFailure(
            cause: .keyRejected, title: "Key not accepted",
            message: "The server didn't accept \(keyLabel). Install its public key on the server "
                + "(SSH Keys, Copy install command), or choose a different key for this host.")
    }
    if passwordTried {
        if !remainingMethods.isEmpty, !remainingMethods.contains("password") {
            return ConnectFailure(
                cause: .methodNotAccepted, title: "Password sign-in isn't allowed",
                message: "This server doesn't accept passwords. It accepts "
                    + "\(englishList(remainingMethods.map(methodLabel))). Add an SSH key to this host.")
        }
        return ConnectFailure(
            cause: .passwordRejected, title: "Wrong password",
            message: "The server didn't accept that password. Check it and try again.")
    }
    if !outcome.skippedWithoutKey.isEmpty {
        return ConnectFailure(
            cause: .keyNotOnDevice, title: "Key not on this device",
            message: "This host is set to sign in with an SSH key that isn't on this device. "
                + "Add the key in SSH Keys, or choose a different key for this host.")
    }
    if !outcome.keyErrors.isEmpty {
        return ConnectFailure(
            cause: .keyUnusable, title: "Couldn't use the key",
            message: "The SSH key for this host couldn't be used. Choose or add the key again.")
    }
    return ConnectFailure(cause: .unknown, title: "Sign-in failed",
                          message: "The server didn't accept the sign-in. Check the host's user name and key or password.")
}
