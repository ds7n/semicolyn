// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only

import Foundation

/// Whether connecting to `host` needs iOS's Local Network permission: a private or
/// link-local IP address, or a `.local` (Bonjour) name. Used to explain a
/// "no route to host" failure that is really a denied permission.
///
/// Covered: IPv4 10.0.0.0/8, 172.16.0.0/12, 192.168.0.0/16 and 169.254.0.0/16;
/// IPv6 fe80::/10 (link-local) and fc00::/7 (unique local); names ending in `.local`.
/// Not covered: loopback, and the carrier-grade NAT range 100.64.0.0/10, which VPNs
/// such as Tailscale use (those go through the VPN interface, not the local network).
///
/// `host` is a host name or address as typed: bare or bracketed IPv6, an optional
/// `%zone` suffix, a trailing dot and letter case are all tolerated. A port is not.
public func isLocalNetworkHost(_ host: String) -> Bool {
    var name = host.trimmingCharacters(in: .whitespaces).lowercased()
    if name.hasPrefix("["), name.hasSuffix("]") {
        name = String(name.dropFirst().dropLast())
    }
    if let zone = name.firstIndex(of: "%") { name = String(name[..<zone]) }
    if name.hasSuffix(".") { name.removeLast() }
    guard !name.isEmpty else { return false }

    if name.contains(":") { return isLocalIPv6(name) }
    if let octets = ipv4Octets(name) { return isLocalIPv4(octets) }
    return name.hasSuffix(".local") && name.count > ".local".count
}

/// The four octets of a dotted-quad, or nil when `text` is not one.
private func ipv4Octets(_ text: String) -> [Int]? {
    let parts = text.split(separator: ".", omittingEmptySubsequences: false)
    guard parts.count == 4 else { return nil }
    var octets: [Int] = []
    for part in parts {
        guard !part.isEmpty, part.count <= 3, part.allSatisfy(\.isASCII),
              part.allSatisfy(\.isNumber), let value = Int(part), value <= 255 else { return nil }
        octets.append(value)
    }
    return octets
}

private func isLocalIPv4(_ o: [Int]) -> Bool {
    switch (o[0], o[1]) {
    case (10, _): return true
    case (172, 16...31): return true
    case (192, 168): return true
    case (169, 254): return true
    default: return false
    }
}

/// Link-local (fe80::/10) or unique-local (fc00::/7) by the first group. Anything
/// that does not look like an IPv6 literal is not local.
private func isLocalIPv6(_ text: String) -> Bool {
    let allowed = Set("0123456789abcdef:.")
    guard text.allSatisfy({ allowed.contains($0) }) else { return false }
    let groups = text.split(separator: ":", omittingEmptySubsequences: false)
    guard groups.count >= 3, let first = groups.first, !first.isEmpty, first.count <= 4,
          let value = UInt16(first, radix: 16) else { return false }
    return (0xfc00...0xfdff).contains(value) || (0xfe80...0xfebf).contains(value)
}
