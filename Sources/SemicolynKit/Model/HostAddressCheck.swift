// Sources/SemicolynKit/Model/HostAddressCheck.swift
// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// The pieces of a pasted connection string such as `alice@example.com:2222`.
public struct HostAddressParts: Equatable, Sendable {
    public var user: String?
    public var host: String
    public var port: Int?

    public init(user: String? = nil, host: String, port: Int? = nil) {
        self.user = user
        self.host = host
        self.port = port
    }
}

/// Why an address cannot be saved as typed.
public enum HostAddressProblem: Equatable, Sendable {
    /// Spaces or line breaks inside the address.
    case containsSpaces
    /// A path such as `host/dir`.
    case containsPath
    /// Characters a host name or IP address cannot contain.
    case badCharacters
    /// A `:port` part that is not a number from 1 to 65535.
    case invalidPort
    /// Nothing left once the user or port part is taken out.
    case missingHost

    public var message: String {
        switch self {
        case .containsSpaces: return "The address can't contain spaces."
        case .containsPath: return "Enter just the address, without a / or path."
        case .badCharacters:
            return "That isn't a valid host name or IP address. Use letters, digits, dots and dashes."
        case .invalidPort: return "The port after the colon must be a number from 1 to 65535."
        case .missingHost: return "Enter the server's address."
        }
    }
}

/// The verdict on what was typed in the Address field.
public enum HostAddressCheck: Equatable, Sendable {
    /// Nothing typed (the required-field message covers this).
    case empty
    /// Usable as a host name or IP address (surrounding spaces are trimmed on save).
    case valid
    /// A connection string (`user@host`, `host:port`, `ssh://...`, `[v6]:port`) that
    /// holds more than an address; the parts show what to put where.
    case movable(HostAddressParts)
    /// Cannot be a host address.
    case invalid(HostAddressProblem)

    /// The inline message for an unusable value; nil when the address is fine.
    public var message: String? {
        switch self {
        case .empty, .valid: return nil
        case .invalid(let problem): return problem.message
        case .movable:
            return "Enter just the address here. The user and port go in their own fields."
        }
    }
}

/// Checks an Address field value. A single colon is read as `host:port` and a
/// bracketed `[v6]:port` as an IPv6 address with a port; two or more colons without
/// brackets is a bare IPv6 address (`fe80::1`) and is left whole, never split.
public func checkHostAddress(_ text: String) -> HostAddressCheck {
    var s = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !s.isEmpty else { return .empty }
    guard !s.contains(where: \.isWhitespace) else { return .invalid(.containsSpaces) }

    var moved = false
    if s.lowercased().hasPrefix("ssh://") {
        s.removeFirst("ssh://".count)
        moved = true
        if let slash = s.firstIndex(of: "/") { s = String(s[..<slash]) }
    } else if s.contains("/") {
        return .invalid(.containsPath)
    }

    var user: String?
    if let at = s.lastIndex(of: "@") {
        let name = String(s[..<at])
        user = name.isEmpty ? nil : name
        s = String(s[s.index(after: at)...])
        moved = true
    }
    guard !s.isEmpty else { return .invalid(.missingHost) }

    var host = s
    var port: Int?
    if s.hasPrefix("[") {
        guard let close = s.firstIndex(of: "]") else { return .invalid(.badCharacters) }
        host = String(s[s.index(after: s.startIndex)..<close])
        let rest = s[s.index(after: close)...]
        moved = true
        if !rest.isEmpty {
            guard rest.hasPrefix(":") else { return .invalid(.badCharacters) }
            guard let p = parsePortText(rest.dropFirst()) else { return .invalid(.invalidPort) }
            port = p
        }
        guard isIPv6Literal(host) else { return .invalid(.badCharacters) }
    } else {
        let colons = s.filter { $0 == ":" }.count
        if colons == 1, let colon = s.firstIndex(of: ":") {
            host = String(s[..<colon])
            guard !host.isEmpty else { return .invalid(.missingHost) }
            guard let p = parsePortText(s[s.index(after: colon)...]) else { return .invalid(.invalidPort) }
            port = p
            moved = true
        } else if colons >= 2 {
            guard isIPv6Literal(s) else { return .invalid(.badCharacters) }
        }
        if colons < 2 {
            guard isHostName(host) else { return .invalid(.badCharacters) }
        }
    }
    return moved ? .movable(HostAddressParts(user: user, host: host, port: port)) : .valid
}

/// ASCII digits only, 1 to 65535.
private func parsePortText(_ text: Substring) -> Int? {
    guard !text.isEmpty, text.allSatisfy({ ("0"..."9").contains($0) }),
          let n = Int(text), (1...65535).contains(n) else { return nil }
    return n
}

/// Punctuation that can never be part of a host name or address.
private let illegalHostScalars = Set("/\\@?#[]<>\"'|^`{}*;,&=+$!()~%:".unicodeScalars)

/// A name with no spaces, control characters or URL punctuation, at most 253
/// characters. A denylist, not "letters and digits", so international names keep their
/// combining marks (Devanagari virama, Thai tone marks) and joiners (ZWNJ).
private func isHostName(_ name: String) -> Bool {
    guard !name.isEmpty, name.count <= 253 else { return false }
    return name.unicodeScalars.allSatisfy { scalar in
        !illegalHostScalars.contains(scalar)
            && scalar.properties.generalCategory != .control
            && !scalar.properties.isWhitespace
    }
}

/// Hex digits, colons and dots (an embedded IPv4 tail), with at least two colons and an
/// optional `%zone` suffix.
private func isIPv6Literal(_ text: String) -> Bool {
    let parts = text.split(separator: "%", maxSplits: 1, omittingEmptySubsequences: false)
    let address = parts[0]
    guard address.filter({ $0 == ":" }).count >= 2,
          address.allSatisfy({ $0 == ":" || $0 == "." || $0.isHexDigit }) else { return false }
    if parts.count == 2 {
        let zone = parts[1]
        return !zone.isEmpty && zone.allSatisfy { $0.isLetter || $0.isNumber || "-._".contains($0) }
    }
    return true
}

// MARK: - Ports

/// The message for a port outside 1 to 65535; nil for no port or a valid one.
public func portProblem(_ port: Int?) -> String? {
    guard let port, !(1...65535).contains(port) else { return nil }
    return "A port must be a number from 1 to 65535."
}

/// Why a Mosh UDP port range cannot be used.
public enum UDPPortRangeProblem: Equatable, Sendable {
    /// Only one of the two ends is filled in.
    case needsBoth
    /// An end outside 1 to 65535.
    case outOfRange
    /// "From" is above "To".
    case reversed

    public var message: String {
        switch self {
        case .needsBoth: return "Fill in both ends of the range, or clear both."
        case .outOfRange: return "Ports must be numbers from 1 to 65535."
        case .reversed: return "The first port must not be higher than the last."
        }
    }
}

/// Validates a stored Mosh UDP range `[from, to]`. `nil` (no range) is fine. An end
/// of `0` means "left blank" while the user is still typing.
public func udpPortRangeProblem(_ range: [Int]?) -> UDPPortRangeProblem? {
    guard let range else { return nil }
    guard range.count == 2 else { return .needsBoth }
    let (low, high) = (range[0], range[1])
    if low == 0 && high == 0 { return nil }
    if low == 0 || high == 0 { return .needsBoth }
    guard (1...65535).contains(low), (1...65535).contains(high) else { return .outOfRange }
    return low <= high ? nil : .reversed
}
