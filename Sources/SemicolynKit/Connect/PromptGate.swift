// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// Which prompt (host-key or outdated-encryption sheet) is currently waiting for an
/// answer. An answer counts only when it names that prompt, so the dismissal of an
/// earlier sheet or a second tap can never answer a later one.
public struct PromptGate: Equatable, Sendable {
    public private(set) var current: String?

    public init() {}

    /// A new prompt is now waiting. Returns true when it replaced one still unanswered
    /// (the caller declines that one).
    @discardableResult
    public mutating func begin(id: String) -> Bool {
        let replaced = current != nil
        current = id
        return replaced
    }

    /// An answer for prompt `id`. True exactly once, and only while `id` is the waiting
    /// prompt; a stale or repeated answer is ignored.
    public mutating func claim(id: String) -> Bool {
        guard current == id else { return false }
        current = nil
        return true
    }

    /// Answers whatever is waiting (the attempt ended). True when something was.
    public mutating func claimCurrent() -> Bool {
        guard current != nil else { return false }
        current = nil
        return true
    }
}

/// What to do after the post-handshake outdated-encryption check, before signing in.
public enum SignInGate: Equatable, Sendable {
    /// The attempt was superseded or closed while the user decided: stop silently.
    case abort
    /// The user declined: drop the connection, send nothing.
    case cancel
    /// Go on and sign in; `inUse` are the Tier 3 names the session carries.
    case authenticate(inUse: [String])
}

/// `decision` is the check's result (nil = declined, else the Tier 3 names in use);
/// `isCurrent` is whether this attempt is still the live one. A superseded attempt aborts
/// even if the user accepted.
public func signInGate(decision: [String]?, isCurrent: Bool) -> SignInGate {
    guard isCurrent else { return .abort }
    guard let inUse = decision else { return .cancel }
    return .authenticate(inUse: inUse)
}
