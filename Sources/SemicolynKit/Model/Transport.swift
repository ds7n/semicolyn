// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only

/// The connection transport for a host ("Connection type" in the editors): chosen
/// explicitly by the user (no Auto). SSH is the universally-available default; Mosh
/// stays connected across network changes but needs mosh-server installed.
/// Gesture-driven tmux works on both.
public enum Transport: String, Codable, Sendable, CaseIterable, Equatable {
    case ssh, mosh

    /// Short label for the picker.
    public var displayName: String {
        switch self {
        case .ssh: return "SSH"
        case .mosh: return "Mosh"
        }
    }

    /// One-line tradeoff guidance shown under the picker.
    public var summary: String {
        switch self {
        case .ssh:
            return "Works with any server. Drops when your network changes."
        case .mosh:
            return "Stays connected when your network changes or the phone sleeps. Needs mosh-server and open UDP ports."
        }
    }
}

extension Transport {
    /// Decodes a stored raw value. Anything that is not a current case decodes as
    /// `.ssh` instead of throwing: `"et"` from builds before Eternal Terminal was
    /// removed (every ET host also ran sshd, since ET bootstrapped over SSH), or any
    /// other unknown value, so saved hosts and Defaults keep loading. A non-string
    /// value still throws.
    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = Transport(rawValue: raw) ?? .ssh
    }
}
