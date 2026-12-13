// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// The Hosts list order: by name the way Finder sorts it (case-insensitive, numbers by
/// value, so "web 2" comes before "web 10"). Hosts with the same name keep a stable
/// order (by address, then id), so the list never reshuffles between loads.
public func sortedHosts(_ hosts: [Host]) -> [Host] {
    hosts.sorted { a, b in
        let byLabel = a.label.localizedStandardCompare(b.label)
        if byLabel != .orderedSame { return byLabel == .orderedAscending }
        let byAddress = a.hostName.localizedStandardCompare(b.hostName)
        if byAddress != .orderedSame { return byAddress == .orderedAscending }
        return a.id.uuidString < b.id.uuidString
    }
}

/// The Hosts list search: hosts whose name, address or own user contains `query`
/// (case-insensitive, surrounding spaces ignored), in their original order. A blank
/// query returns every host.
public func filterHosts(_ hosts: [Host], query: String) -> [Host] {
    let q = query.trimmingCharacters(in: .whitespaces).lowercased()
    guard !q.isEmpty else { return hosts }
    return hosts.filter { host in
        [host.label, host.hostName, host.user.value ?? ""]
            .contains { $0.lowercased().contains(q) }
    }
}

/// A copy of `host` for the Hosts list "Duplicate" action: a new `id`, the label
/// "<label> copy" (then "copy 2", "copy 3", ... while taken), and no saved password
/// (the password secret is keyed to the original host). Everything else is kept.
public func duplicateHost(_ host: Host, id: UUID, existingLabels: [String]) -> Host {
    let taken = Set(existingLabels)
    let base = "\(host.label) copy"
    var label = base
    var n = 2
    while taken.contains(label) {
        label = "\(base) \(n)"
        n += 1
    }
    return Host(id: id, label: label, hostName: host.hostName,
                user: host.user, port: host.port, identities: host.identities,
                proxyJump: host.proxyJump, passwordRef: .inherit,
                localForwards: host.localForwards, remoteForwards: host.remoteForwards,
                dynamicForwards: host.dynamicForwards,
                serverAliveInterval: host.serverAliveInterval,
                serverAliveCountMax: host.serverAliveCountMax,
                compression: host.compression,
                strictHostKeyChecking: host.strictHostKeyChecking,
                forwardAgent: host.forwardAgent,
                preferredAuthentications: host.preferredAuthentications,
                mosh: host.mosh, tailscale: host.tailscale,
                // A copy may point at a new server: it starts on modern algorithms, with no
                // accepted outdated-encryption warnings carried over.
                semicolyn: host.semicolyn.resettingAlgorithms(),
                transport: host.transport)
}

/// Parse what the user typed in "Connect to user@host…": `[user@]host[:port]`, or a
/// full `ssh://` link, optionally after a leading `ssh `. Nil for anything
/// `parseSSHURL` rejects (empty host, bad port, embedded spaces or a path-only
/// string). A bare IPv6 address (`fe80::1`, two or more colons, no brackets) is kept
/// whole as the host rather than read as `host:port`.
public func parseQuickConnectAddress(_ text: String) -> SSHConnectTarget? {
    var trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmed.lowercased().hasPrefix("ssh ") {
        trimmed = String(trimmed.dropFirst(4)).trimmingCharacters(in: .whitespaces)
    }
    guard !trimmed.isEmpty, !trimmed.contains(where: \.isWhitespace) else { return nil }
    if trimmed.lowercased().hasPrefix("ssh://") { return validHost(parseSSHURL(trimmed)) }
    guard !trimmed.contains("/") else { return nil }
    // Bare IPv6: bracket it so the URL parser does not split at the last colon.
    let hostPart = trimmed.split(separator: "@", maxSplits: 1, omittingEmptySubsequences: false).last
        .map(String.init) ?? trimmed
    if !hostPart.hasPrefix("["), hostPart.filter({ $0 == ":" }).count >= 2 {
        let userPart = trimmed.dropLast(hostPart.count)
        return validHost(parseSSHURL("ssh://\(userPart)[\(hostPart)]"))
    }
    return validHost(parseSSHURL("ssh://" + trimmed))
}

/// `target` only when its host passes the same check as the host editor's Address field.
private func validHost(_ target: SSHConnectTarget?) -> SSHConnectTarget? {
    guard let target, checkHostAddress(target.host) == .valid else { return nil }
    return target
}

/// What the "Connect to user@host" sheet should do with the typed text.
public enum QuickConnectInput: Equatable, Sendable {
    /// Nothing typed yet.
    case empty
    /// The text can't be used; the message says why and what to type.
    case invalid(String)
    /// A valid address with no user, and no default user to fall back on: the sheet asks
    /// for a user before connecting.
    case needsUser(SSHConnectTarget)
    /// Ready to connect.
    case ready(SSHConnectTarget)
}

/// Interprets the quick-connect text. `defaultUser` is the Connection Defaults user
/// (nil when unset): an address with no user and no default can never connect, so it
/// is `.needsUser` instead of silently saving a host that fails.
public func quickConnectInput(_ text: String, defaultUser: String?) -> QuickConnectInput {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return .empty }
    guard let target = parseQuickConnectAddress(trimmed) else {
        return .invalid(quickConnectProblem(trimmed))
    }
    let hasUser = target.user != nil || !(defaultUser ?? "").isEmpty
    return hasUser ? .ready(target) : .needsUser(target)
}

/// The reason `parseQuickConnectAddress` refused `text` (already trimmed, non-empty).
private func quickConnectProblem(_ text: String) -> String {
    var body = text
    if body.lowercased().hasPrefix("ssh ") { body = String(body.dropFirst(4)) }
    if body.contains(where: \.isWhitespace) {
        return "Enter just user@host or host:port, with no spaces or options."
    }
    if body.lowercased().hasPrefix("ssh://") {
        return "That link isn't a valid ssh:// address. Use ssh://user@host:port."
    }
    if body.contains("/") { return "Enter just user@host or host:port, without a path." }
    return "That isn't a valid address. Use user@host or host:port, with a port from 1 to 65535."
}

/// The target with `user` filled in when it has none (blank `user` leaves it unchanged).
public func quickConnectTarget(_ target: SSHConnectTarget, user: String) -> SSHConnectTarget {
    let name = user.trimmingCharacters(in: .whitespaces)
    guard target.user == nil, !name.isEmpty else { return target }
    return SSHConnectTarget(host: target.host, user: name, port: target.port)
}

/// The saved host a quick-connect target refers to: same address, same port (unset
/// counts as 22) and same own user (nil matches a host with no user of its own).
public func savedHost(for target: SSHConnectTarget, in hosts: [Host]) -> Host? {
    let port = target.port ?? 22
    return hosts.first {
        $0.hostName == target.host && ($0.port.value ?? 22) == port && $0.user.value == target.user
    }
}

/// A new host record for a quick-connect target with no saved match: labelled
/// `user@host` (just the host with no user), explicit port (22 when unset), and the
/// target's user (a target with no user inherits the default user).
public func newHost(for target: SSHConnectTarget, id: UUID) -> Host {
    Host(id: id, label: target.user.map { "\($0)@\(target.host)" } ?? target.host,
         hostName: target.host,
         user: target.user.map { Inherited.explicit($0) } ?? .inherit,
         port: .explicit(target.port ?? 22))
}

/// The second line of a Hosts list row: `user@host:port` plus the connection type when
/// it is not plain SSH, leaving out what is already the default (port 22, SSH) and
/// what the title already says. Nil when nothing is left to add, so a quick-connected
/// host named `alice@example.com` does not repeat itself. A host with no user of its
/// own shows the Connection Defaults user.
public func hostRowSubtitle(_ host: Host, defaults: Defaults) -> String? {
    let user = host.user.value ?? defaults.user.value
    let port = host.port.value ?? defaults.port.value ?? 22
    // An IPv6 address needs brackets to carry a port.
    var address = host.hostName.contains(":") && port != 22 ? "[\(host.hostName)]" : host.hostName
    if let user, !user.isEmpty { address = "\(user)@\(address)" }
    if port != 22 { address += ":\(port)" }
    var parts: [String] = []
    if address != host.label { parts.append(address) }
    let transport = resolveTransport(host: host, defaults: defaults)
    if transport != .ssh { parts.append(transport.displayName) }
    return parts.isEmpty ? nil : parts.joined(separator: " \u{00B7} ")
}

/// What the Hosts list shows.
public enum HostListLoad: Equatable, Sendable {
    /// At least one host to list.
    case hosts
    /// Hosts from an earlier load, kept on screen because the latest reload failed: show
    /// them with a "couldn't refresh" notice.
    case hostsStale
    /// A readable, genuinely empty library: offer "Add your first host".
    case empty
    /// The library could not be read (a read error, or no hosts while the device's
    /// protected data is locked): say so rather than showing "Add your first host",
    /// which would make a user think their hosts are gone.
    case unreadable
}

/// Decides what the Hosts list shows after a load. `hostCount` is how many hosts are
/// held after the attempt (a failed reload keeps the previous ones). `readFailed` is a
/// thrown read error; `protectedDataAvailable` is false while the device is locked and the store's
/// files cannot be opened (an early prewarm launch), where an empty result means
/// "not readable yet", not "no hosts".
public func hostListLoad(hostCount: Int, readFailed: Bool, protectedDataAvailable: Bool) -> HostListLoad {
    if hostCount > 0 { return readFailed ? .hostsStale : .hosts }
    if readFailed { return .unreadable }
    return protectedDataAvailable ? .empty : .unreadable
}
