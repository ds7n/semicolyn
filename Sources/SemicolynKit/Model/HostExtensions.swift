// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// OpenSSH `PreferredAuthentications` methods, in the spec's vocabulary.
public enum AuthMethod: String, Codable, Equatable, Sendable {
    case publicKey = "publickey"
    case password
    case keyboardInteractive = "keyboard-interactive"
}

/// `mosh.predictionMode`, mosh's local-echo prediction policy.
public enum MoshPredictionMode: String, Codable, Equatable, Sendable {
    case adaptive, always, never, experimental
}

/// `mosh.*` Semicolyn extension. `udpPortRange` is a two-element `[lo, hi]` (the
/// spec's `[number, number]`); round-trips losslessly through JSON.
public struct MoshConfig: Codable, Equatable, Sendable {
    public var enabled: Bool
    public var serverPath: String?
    public var udpPortRange: [Int]?
    public var predictionMode: MoshPredictionMode?

    public init(enabled: Bool, serverPath: String? = nil,
                udpPortRange: [Int]? = nil, predictionMode: MoshPredictionMode? = nil) {
        self.enabled = enabled
        self.serverPath = serverPath
        self.udpPortRange = udpPortRange
        self.predictionMode = predictionMode
    }
}

/// `tailscale.*` Semicolyn extension.
public struct TailscaleConfig: Codable, Equatable, Sendable {
    public var required: Bool
    public var tailnet: String?

    public init(required: Bool, tailnet: String? = nil) {
        self.required = required
        self.tailnet = tailnet
    }
}

/// `semicolyn.predictor.*`, per-host predictor controls.
public struct PredictorConfig: Codable, Equatable, Sendable {
    public var incognito: Bool?

    public init(incognito: Bool? = nil) {
        self.incognito = incognito
    }
}

/// `semicolyn.tmux.*`, per-host tmux controls.
public struct TmuxConfig: Codable, Equatable, Sendable {
    /// Whether this host drives tmux via native gestures. nil = inherit (-> Defaults -> true).
    public var useTmux: Bool?
    /// User-chosen tmux session name; nil = inherit (-> Defaults -> "semicolyn").
    public var sessionName: String?

    public init(useTmux: Bool? = nil, sessionName: String? = nil) {
        self.useTmux = useTmux
        self.sessionName = sessionName
    }

    private enum CodingKeys: String, CodingKey {
        case useTmux
        case attemptControlMode   // legacy key; decoded as a fallback, never encoded
        case sessionName
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        // Prefer the new key; fall back to the legacy key so saved hosts are preserved.
        if let v = try c.decodeIfPresent(Bool.self, forKey: .useTmux) {
            self.useTmux = v
        } else {
            self.useTmux = try c.decodeIfPresent(Bool.self, forKey: .attemptControlMode)
        }
        self.sessionName = try c.decodeIfPresent(String.self, forKey: .sessionName)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(useTmux, forKey: .useTmux)
        try c.encodeIfPresent(sessionName, forKey: .sessionName)
        // never encodes the legacy attemptControlMode key
    }
}

/// `semicolyn.osc52.*`, per-host clipboard policy.
public struct Osc52Config: Codable, Equatable, Sendable {
    public var allow: Bool?
    public init(allow: Bool? = nil) { self.allow = allow }
}

/// `semicolyn.*` Semicolyn-namespaced extension bundle.
public struct SemicolynConfig: Codable, Equatable, Sendable {
    public var predictor: PredictorConfig?
    public var tmux: TmuxConfig?
    public var osc52: Osc52Config?
    /// `semicolyn.allowLegacyAlgorithms`: offer the Tier 2 algorithms (SHA-256 group 14 and
    /// group-exchange key exchange, AES-CBC). nil = off. Per host only, never inherited.
    public var allowLegacyAlgorithms: Bool?
    /// `semicolyn.allowDeprecatedAlgorithms`: offer the Tier 3 algorithms (SHA-1 key
    /// exchange, `ssh-rsa`, HMAC-SHA1). nil = off. Per host only, never inherited.
    public var allowDeprecatedAlgorithms: Bool?
    /// The Tier 3 algorithm names the user has already accepted the warning for on this host.
    /// Cleared when the Tier 3 toggle is turned off, so turning it back on asks again.
    public var acknowledgedDeprecatedAlgorithms: [String]?

    public init(predictor: PredictorConfig? = nil, tmux: TmuxConfig? = nil, osc52: Osc52Config? = nil,
                allowLegacyAlgorithms: Bool? = nil, allowDeprecatedAlgorithms: Bool? = nil,
                acknowledgedDeprecatedAlgorithms: [String]? = nil) {
        self.predictor = predictor
        self.tmux = tmux
        self.osc52 = osc52
        self.allowLegacyAlgorithms = allowLegacyAlgorithms
        self.allowDeprecatedAlgorithms = allowDeprecatedAlgorithms
        self.acknowledgedDeprecatedAlgorithms = acknowledgedDeprecatedAlgorithms
    }
}
