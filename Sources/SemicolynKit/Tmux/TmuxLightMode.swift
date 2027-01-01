// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only

// Telling tmux which of its clients shows a light theme, so a tmux config can draw a
// light status line on the phone and a dark one on a desktop attached to the same
// session. The app only sets user options (`@...`), which do nothing by themselves:
//
// - `@semicolyn_client_<token>` on the session, set by the launch (`plainTmuxAttach`):
//   the process id of this device's tmux client.
// - `@semicolyn_light`, global: the process ids of every client now in light mode,
//   `|12|34|`, or empty.
//
// A process id, not the client's tty: a tty name is soon given to another client, so an
// entry left by a dropped connection could turn a desktop light.

/// The global option that lists the light clients.
public let tmuxLightClientsOption = "@semicolyn_light"

/// Whether `token` may name this device in an option: 8 lowercase letters or digits.
public func isValidTmuxClientToken(_ token: String) -> Bool {
    token.utf8.count == 8 && token.utf8.allSatisfy { (0x61...0x7a).contains($0) || (0x30...0x39).contains($0) }
}

/// A new random token.
public func makeTmuxClientToken() -> String {
    let alphabet = Array("abcdefghijklmnopqrstuvwxyz0123456789")
    return String((0..<8).map { _ in alphabet[Int.random(in: 0..<alphabet.count)] })
}

/// The session option holding the process id of `token`'s client. Nil for a bad token.
public func tmuxClientOption(token: String) -> String? {
    isValidTmuxClientToken(token) ? "@semicolyn_client_" + token : nil
}

/// Lists every client of the server, with what `parseTmuxClients` needs. Nil for a bad
/// token. The session name is last: it may itself contain the separator.
public func tmuxClientListQuery(token: String) -> String? {
    guard let option = tmuxClientOption(token: token) else { return nil }
    return ##"list-clients -F "#{client_pid};#{client_name};#{\##(option)};#{\##(tmuxLightClientsOption)};#{session_name}""##
}

/// The server's clients as one `tmuxClientListQuery` reply described them.
public struct TmuxClients: Equatable, Sendable {
    /// This device's client on the session asked about; nil when it is not attached (yet)
    /// or was attached by a launch that did not record it.
    public let own: Own?
    /// Process ids of all clients.
    public let live: Set<Int>
    /// `@semicolyn_light` as it stands.
    public let lightOption: String

    public struct Own: Equatable, Sendable {
        public let pid: Int
        public let name: String
    }
}

/// Parses a `tmuxClientListQuery` reply. Malformed lines are skipped.
public func parseTmuxClients(_ lines: [String], session: String) -> TmuxClients {
    var own: TmuxClients.Own?
    var live: Set<Int> = []
    var light = ""
    for line in lines {
        let f = line.split(separator: ";", maxSplits: 4, omittingEmptySubsequences: false).map(String.init)
        guard f.count == 5, let pid = tmuxPID(f[0]) else { continue }
        live.insert(pid)
        light = f[3]
        if f[4] == session, tmuxPID(f[2]) == pid { own = .init(pid: pid, name: f[1]) }
    }
    return TmuxClients(own: own, live: live, lightOption: light)
}

/// What to send so that tmux has this device's mode right.
public enum TmuxLightModeUpdate: Equatable, Sendable {
    /// This device's client is not known; ask again shortly.
    case clientUnknown
    /// The option is already right.
    case unchanged
    case send(command: String)
}

/// Adds or removes this device in `@semicolyn_light`, keeping other devices' entries and
/// dropping those of clients that are gone.
public func tmuxLightModeUpdate(_ clients: TmuxClients, isLight: Bool) -> TmuxLightModeUpdate {
    guard let own = clients.own else { return .clientUnknown }
    var pids = Set(clients.lightOption.split(separator: "|").compactMap { tmuxPID(String($0)) })
        .intersection(clients.live)
    if isLight { pids.insert(own.pid) } else { pids.remove(own.pid) }
    let value = pids.isEmpty ? "" : "|" + pids.sorted().map(String.init).joined(separator: "|") + "|"
    guard value != clients.lightOption else { return .unchanged }
    return .send(command: #"set-option -g \#(tmuxLightClientsOption) "\#(value)""#)
}

/// Redraws the whole screen of one client. Nil for a name that is not a plain tty path.
public func tmuxRedrawCommand(clientName: String) -> String? {
    let allowed = clientName.utf8.allSatisfy {
        (0x61...0x7a).contains($0) || (0x41...0x5a).contains($0) || (0x30...0x39).contains($0)
            || $0 == UInt8(ascii: "/") || $0 == UInt8(ascii: ".") || $0 == UInt8(ascii: "_")
    }
    guard clientName.hasPrefix("/"), allowed else { return nil }
    return "refresh-client -t \(clientName)"
}

/// A process id: 1 to 10 digits, above zero.
private func tmuxPID(_ text: String) -> Int? {
    guard (1...10).contains(text.utf8.count), text.utf8.allSatisfy({ (0x30...0x39).contains($0) }),
          let pid = Int(text), pid > 0 else { return nil }
    return pid
}
