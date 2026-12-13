// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// Which part of the handshake had no algorithm in common (the SSH core's wording).
public enum AlgorithmKind: String, Equatable, Sendable {
    case kex = "Kex", key = "Key", cipher = "Cipher", mac = "Mac", compression = "Compression"
}

/// The wire names of the older tiers, per kind. A copy of the SSH core's lists (the Swift
/// side cannot import them on Linux); a Rust test fails if the two drift apart.
public enum AlgorithmTiers {
    // BEGIN TIERS
    public static let tier2: [AlgorithmKind: [String]] = [
        .kex: ["diffie-hellman-group14-sha256", "diffie-hellman-group-exchange-sha256"],
        .cipher: ["aes256-cbc", "aes192-cbc", "aes128-cbc"],
    ]
    public static let tier3: [AlgorithmKind: [String]] = [
        .kex: ["diffie-hellman-group14-sha1", "diffie-hellman-group-exchange-sha1"],
        .key: ["ssh-rsa"],
        .mac: ["hmac-sha1"],
    ]
    // END TIERS
}

/// A parsed "No common <Kind> algorithm - ours: [...], theirs: [...]" error.
public struct NoCommonAlgorithm: Equatable, Sendable {
    public let kind: AlgorithmKind
    /// What the server offered.
    public let theirs: [String]
}

/// Reads the SSH core's no-common-algorithm text. Nil when it is not in that shape, so the
/// caller falls back to a generic next step.
public func parseNoCommonAlgorithm(_ raw: String) -> NoCommonAlgorithm? {
    let prefix = "No common "
    guard let start = raw.range(of: prefix, options: .caseInsensitive),
          let algo = raw.range(of: " algorithm", range: start.upperBound..<raw.endIndex),
          let kind = AlgorithmKind(rawValue: String(raw[start.upperBound..<algo.lowerBound])),
          let theirsKey = raw.range(of: "theirs: [", range: algo.upperBound..<raw.endIndex),
          let close = raw.range(of: "]", range: theirsKey.upperBound..<raw.endIndex)
    else { return nil }
    let items = raw[theirsKey.upperBound..<close.lowerBound]
        .split(separator: ",")
        .map { $0.trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: "\""))) }
        .filter { !$0.isEmpty }
    return NoCommonAlgorithm(kind: kind, theirs: items)
}

/// Which tier would give this failed negotiation an algorithm in common.
public enum AlgorithmHelp: Equatable, Sendable {
    /// Tier 2 has one the server offers (preferred: no warning needed).
    case tier2
    /// Only Tier 3 has one.
    case tier3
    /// Neither has one: the server needs something semicolyn never offers.
    case neither
}

/// Classifies `failure` against the tiers the host has not allowed yet. A tier already
/// allowed is not offered again (it could not have failed to match).
public func algorithmHelp(for failure: NoCommonAlgorithm, policy: AlgorithmPolicy) -> AlgorithmHelp {
    let theirs = Set(failure.theirs)
    if !policy.allowLegacy, !theirs.isDisjoint(with: AlgorithmTiers.tier2[failure.kind] ?? []) {
        return .tier2
    }
    if !policy.allowDeprecated, !theirs.isDisjoint(with: AlgorithmTiers.tier3[failure.kind] ?? []) {
        return .tier3
    }
    return .neither
}
