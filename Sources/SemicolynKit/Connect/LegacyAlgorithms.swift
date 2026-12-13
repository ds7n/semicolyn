// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// Which older SSH algorithm tiers a host may negotiate (the SSH-algorithms spec).
/// Tier 1 is always on. The two toggles are independent: Tier 3 does not imply Tier 2.
public struct AlgorithmPolicy: Equatable, Sendable {
    /// Tier 2: SHA-256 group 14 and group-exchange key exchange, AES-CBC.
    public var allowLegacy: Bool
    /// Tier 3: SHA-1 key exchange, `ssh-rsa`, HMAC-SHA1.
    public var allowDeprecated: Bool

    public init(allowLegacy: Bool = false, allowDeprecated: Bool = false) {
        self.allowLegacy = allowLegacy; self.allowDeprecated = allowDeprecated
    }

    /// Modern algorithms only.
    public static let modern = AlgorithmPolicy()
}

/// The algorithm tiers this host opted into. Read from the host alone, never from the
/// Connection Defaults: older algorithms are a per-host decision and must not switch on
/// for a host because a shared default says so.
public func resolveAlgorithmPolicy(host: Host) -> AlgorithmPolicy {
    let cfg = host.semicolyn.value
    return AlgorithmPolicy(allowLegacy: cfg?.allowLegacyAlgorithms ?? false,
                           allowDeprecated: cfg?.allowDeprecatedAlgorithms ?? false)
}

extension SemicolynConfig {
    /// Sets the Tier 2 toggle (off is stored as nil, so an untouched host stays unchanged).
    public mutating func setAllowLegacyAlgorithms(_ on: Bool) {
        allowLegacyAlgorithms = on ? true : nil
    }

    /// Sets the Tier 3 toggle. Turning it off forgets the accepted warning, so turning it
    /// on again asks again.
    public mutating func setAllowDeprecatedAlgorithms(_ on: Bool) {
        allowDeprecatedAlgorithms = on ? true : nil
        if !on { acknowledgedDeprecatedAlgorithms = nil }
    }

    /// This config with both toggles off and no accepted warnings (other settings kept).
    public func resettingAlgorithms() -> SemicolynConfig {
        var copy = self
        copy.allowLegacyAlgorithms = nil
        copy.allowDeprecatedAlgorithms = nil
        copy.acknowledgedDeprecatedAlgorithms = nil
        return copy
    }

    /// Records that the user accepted the warning for `names` (kept sorted, no repeats).
    ///
    /// Acceptance is per algorithm name and accumulates (a union): accepting `ssh-rsa` on
    /// one connect and `hmac-sha1` on another leaves both accepted, so a server that later
    /// negotiates exactly those is not asked again, while any new name is.
    public mutating func acknowledgeDeprecatedAlgorithms(_ names: [String]) {
        let merged = Set(acknowledgedDeprecatedAlgorithms ?? []).union(names)
        acknowledgedDeprecatedAlgorithms = merged.isEmpty ? nil : merged.sorted()
    }
}

extension Inherited where T == SemicolynConfig {
    /// The same reset applied to a host's `semicolyn` value (unset stays unset).
    public func resettingAlgorithms() -> Inherited<SemicolynConfig> {
        guard case .explicit(let cfg?) = self else { return self }
        return .explicit(cfg.resettingAlgorithms())
    }
}

/// `new` with its accepted outdated-encryption warnings forgotten when it points at a
/// different server than `old` (host name or port changed): what the user accepted was
/// for the old endpoint. The toggles themselves are kept.
public func forgettingAcceptedAlgorithmsIfEndpointChanged(old: Host, new: Host) -> Host {
    guard old.hostName != new.hostName || old.port.value != new.port.value,
          case .explicit(var cfg?) = new.semicolyn,
          cfg.acknowledgedDeprecatedAlgorithms != nil else { return new }
    cfg.acknowledgedDeprecatedAlgorithms = nil
    var out = new
    out.semicolyn = .explicit(cfg)
    return out
}

/// What to tell the user about the Tier 3 algorithms a handshake actually negotiated.
public enum Tier3Notice: Equatable, Sendable {
    /// None in use: say nothing.
    case none
    /// In use and already accepted for this host: just the persistent banner.
    case banner
    /// In use and not yet accepted: ask first (before any password or key is sent), then
    /// the banner.
    case askThenBanner
}

/// Decides the Tier 3 notice. `inUse` is what the core reports as negotiated (not what was
/// merely offered), so a host with the toggle on that negotiated a modern algorithm is
/// never nagged. A name not yet accepted (the server changed what it picks) asks again.
public func tier3Notice(inUse: [String], acknowledged: [String]?) -> Tier3Notice {
    guard !inUse.isEmpty else { return .none }
    let known = Set(acknowledged ?? [])
    return inUse.allSatisfy(known.contains) ? .banner : .askThenBanner
}

/// A plain-words name for a Tier 3 wire name, for the banner and the warning.
public func tier3DisplayName(_ wireName: String) -> String {
    switch wireName {
    case "diffie-hellman-group14-sha1": return "SHA-1 key exchange"
    case "diffie-hellman-group-exchange-sha1": return "SHA-1 key exchange"
    case "ssh-rsa": return "SHA-1 server key (ssh-rsa)"
    case "hmac-sha1": return "SHA-1 integrity check"
    default: return wireName
    }
}

/// The distinct plain names for `names`, in first-seen order.
private func distinctDisplayNames(_ names: [String]) -> [String] {
    var seen: [String] = []
    for name in names.map(tier3DisplayName) where !seen.contains(name) { seen.append(name) }
    return seen
}

/// The first-connect warning for Tier 3 algorithms.
public struct Tier3Warning: Equatable, Sendable {
    public let title: String
    public let message: String
    public let continueLabel: String
    public let cancelLabel: String
}

/// Words for the modal shown before signing in over Tier 3 algorithms.
public func tier3Warning(hostLabel: String, inUse: [String]) -> Tier3Warning {
    let list = distinctDisplayNames(inUse).joined(separator: ", ")
    return Tier3Warning(
        title: "Outdated encryption",
        message: "\(hostLabel) is using outdated, weak algorithms: \(list). Someone on the network "
            + "may be able to read or change what you send. Only continue on a network you trust, "
            + "and update the server when you can.",
        continueLabel: "Continue",
        cancelLabel: "Cancel")
}

/// The amber banner that stays over a session while Tier 3 algorithms are in use. It
/// cannot be dismissed: the weak link lasts as long as the session does.
public func tier3Banner(inUse: [String]) -> SessionBanner {
    let list = distinctDisplayNames(inUse).joined(separator: ", ")
    return SessionBanner(
        id: BannerSlot.deprecatedAlgorithms, priority: BannerSlot.deprecatedAlgorithmsPriority,
        severity: .warning, text: "Outdated encryption in use: \(list)",
        isDismissible: false)
}
