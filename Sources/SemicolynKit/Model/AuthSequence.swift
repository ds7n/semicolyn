// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// The result of one SSH authentication attempt, mirroring the Rust core's
/// `AuthOutcome` so the ordering logic below can live (and be tested) here
/// without the UniFFI bridge.
public enum AuthAttemptResult: Equatable, Sendable {
    /// Authentication fully succeeded; the session is usable.
    case success
    /// The method was accepted but the server wants a further method (MFA).
    case partialSuccess
    /// The method was rejected.
    case failure
    /// The user dismissed the keyboard-interactive prompts (not a rejection).
    case cancelled
    /// The connection dropped while the keyboard-interactive prompts waited for the user.
    case disconnected
}

/// One step `authenticateInOrder` performed, in order. Returned so the caller
/// can log the sequence and tests can assert on it.
public enum AuthAttempt: Equatable, Sendable {
    /// A public-key attempt with this identity's private key.
    case publickey(IdentityRef)
    /// A password attempt.
    case password
    /// A keyboard-interactive attempt (server prompts, for example a one-time code).
    case keyboardInteractive
}

/// What `authenticateInOrder` did and how it ended.
public struct AuthSequenceOutcome: Equatable, Sendable {
    /// Every attempt made, in order.
    public var attempts: [AuthAttempt]
    /// Identities skipped because their private key is not on this device.
    public var skippedWithoutKey: [IdentityRef]
    /// Identities skipped because reading or using their key threw (a Keychain read
    /// error, or a stored key the SSH core can't parse), in order.
    public var keyErrors: [IdentityRef]
    /// The final result: `.success` as soon as any attempt succeeds, otherwise
    /// the result of the last attempt made (`.failure` when nothing was tried).
    public var result: AuthAttemptResult

    public init(attempts: [AuthAttempt], skippedWithoutKey: [IdentityRef],
                keyErrors: [IdentityRef] = [], result: AuthAttemptResult) {
        self.attempts = attempts
        self.skippedWithoutKey = skippedWithoutKey
        self.keyErrors = keyErrors
        self.result = result
    }
}

/// Whether to offer the server's keyboard-interactive prompts after `result`.
///
/// True when the server listed `keyboard-interactive` as a way to continue and either
/// it wants a further step after a partial success (a second factor), or it does not
/// accept `password` at all (the prompts are then the only way to type a password, as
/// on servers that disable password authentication for PAM). A server that still
/// accepts `password` is not asked again: a wrong password must not turn into a second,
/// confusing prompt.
public func shouldTryKeyboardInteractive(after result: AuthAttemptResult,
                                         remainingMethods: [String]) -> Bool {
    guard result == .failure || result == .partialSuccess,
          remainingMethods.contains("keyboard-interactive") else { return false }
    return result == .partialSuccess || !remainingMethods.contains("password")
}

/// Authenticate by trying each resolved identity's key in order, then the
/// password, then (when the server asks for it, see `shouldTryKeyboardInteractive`)
/// keyboard-interactive prompts.
///
/// - Each identity whose private key is on this device (`loadKey` returns
///   non-nil) is tried with `tryKey`, in the order given. The first `.success`
///   ends the sequence. A rejected key (or a key the server only partially
///   accepts) moves on to the next identity.
/// - An identity with no stored key (`loadKey` returns nil) is skipped.
/// - After the keys, a non-empty password is tried with `tryPassword`. An empty
///   password is never sent or recorded as an attempt (it cannot succeed and
///   only spends one of the server's limited auth attempts), so a sequence with
///   nothing to try ends with no attempts and the skipped/errored keys say why.
///
/// One bad key never ends the sequence: a `loadKey` throw (for example a Keychain
/// read failure) or a `tryKey` throw (for example a stored key the SSH core can't
/// parse) skips that identity, is reported through `onKeyError` and `keyErrors`,
/// and the next key (then the password) is tried. A `tryPassword` throw propagates,
/// since nothing is left to try after it. When there is no password to try and
/// every key attempt threw (no server verdict at all, e.g. the connection dropped),
/// the last key error propagates rather than reading as a plain auth failure.
///
/// `tryKeyboardInteractive` runs last, only when `remainingMethods` (the methods the
/// server named after the latest attempt) say so; without it the sequence ends after
/// the password as before.
///
/// A `KeyAccessError` from `loadKey` (the identity's Face ID / passcode check was
/// cancelled, failed or can't run) is different: it ends the sequence and propagates,
/// with no later key or password tried, since the user refused this sign-in.
public func authenticateInOrder(
    identities: [IdentityRef],
    password: String,
    loadKey: (IdentityRef) async throws -> String?,
    tryKey: (IdentityRef, String) async throws -> AuthAttemptResult,
    tryPassword: (String) async throws -> AuthAttemptResult,
    remainingMethods: () -> [String] = { [] },
    tryKeyboardInteractive: (() async throws -> AuthAttemptResult)? = nil,
    onKeyError: (IdentityRef, any Error) -> Void = { _, _ in },
    isolation: isolated (any Actor)? = #isolation
) async throws -> AuthSequenceOutcome {
    var attempts: [AuthAttempt] = []
    var skipped: [IdentityRef] = []
    var keyErrors: [IdentityRef] = []
    var last: AuthAttemptResult = .failure
    var gotKeyVerdict = false
    var lastKeyError: (any Error)?
    func outcome(_ result: AuthAttemptResult) -> AuthSequenceOutcome {
        AuthSequenceOutcome(attempts: attempts, skippedWithoutKey: skipped,
                            keyErrors: keyErrors, result: result)
    }
    for id in identities {
        let key: String?
        do {
            key = try await loadKey(id)
        } catch let refusal as KeyAccessError {
            throw refusal
        } catch {
            keyErrors.append(id)
            onKeyError(id, error)
            continue
        }
        guard let key else {
            skipped.append(id)
            continue
        }
        attempts.append(.publickey(id))
        do {
            last = try await tryKey(id, key)
        } catch {
            keyErrors.append(id)
            onKeyError(id, error)
            lastKeyError = error
            last = .failure
            continue
        }
        gotKeyVerdict = true
        if last == .success { return outcome(.success) }
    }
    // An empty password is never sent or recorded as an attempt: it cannot succeed, it
    // only spends one of the server's limited tries, and it would hide why nothing
    // else was tried (no key on this device, an unreadable key).
    if password.isEmpty {
        if !gotKeyVerdict, let lastKeyError { throw lastKeyError }
    } else {
        attempts.append(.password)
        last = try await tryPassword(password)
        if last == .success { return outcome(.success) }
    }
    if let tryKeyboardInteractive,
       shouldTryKeyboardInteractive(after: last, remainingMethods: remainingMethods()) {
        attempts.append(.keyboardInteractive)
        last = try await tryKeyboardInteractive()
    }
    return outcome(last)
}
