// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// A session that was connected when the app left, enough to restore it. The
/// reconnect SECRET (Mosh MOSH_KEY) is NOT here: it lives in the
/// Keychain-backed `SecretStore` under `SecretRef.resumeSecret(sessionID:)`, so
/// this metadata record can be stored/logged without exposing it. Raw SSH records
/// carry no secret (raw always reconnects fresh after a prompt).
public struct ResumableSession: Codable, Sendable, Equatable {
    public let sessionID: UUID
    public let hostID: UUID
    public let transport: Transport
    /// The reattach endpoint (Mosh server host and port).
    public let host: String
    public let port: Int
    /// The tmux session name if the session ran plain tmux, so a reconnect relaunches
    /// tmux on the same session and reattaches its windows and panes; nil otherwise.
    public let tmuxSessionName: String?
    /// The app's own tmux session for this connection (`<base>-mobile-<nonce>`), so a
    /// connection that cannot be resumed can retire it; nil when unknown.
    public let tmuxMobileSessionName: String?
    /// Timestamp for most-recent ordering. NOT used for expiry (records clear on
    /// failure, not on a timer).
    public let lastConnectedAt: Date
    /// True once a state-resume of this session went unanswered (the liveness check
    /// heard nothing from its server) and the record was kept, because the fresh
    /// connect that replaced it did not get through, so the next launch may try it once
    /// more. A second unanswered resume retires it (`unansweredResumeRecordAction`); a
    /// server that answers clears it. False for records saved before it existed.
    public let keptAfterUnansweredResume: Bool
    /// True for a record saved by a transport this build no longer has (Eternal
    /// Terminal, removed 2026-12; `transport` then reads `.ssh`). It is never resumed
    /// (`resumeDecision`) and `ResumableSessionStore.reconcile` prunes it with its
    /// secret. Not stored: derived from the raw transport on decode.
    public let isRetired: Bool

    public init(sessionID: UUID, hostID: UUID, transport: Transport, host: String,
                port: Int, tmuxSessionName: String?, tmuxMobileSessionName: String? = nil,
                lastConnectedAt: Date, keptAfterUnansweredResume: Bool = false) {
        self.sessionID = sessionID
        self.hostID = hostID
        self.transport = transport
        self.host = host
        self.port = port
        self.tmuxSessionName = tmuxSessionName
        self.tmuxMobileSessionName = tmuxMobileSessionName
        self.lastConnectedAt = lastConnectedAt
        self.keptAfterUnansweredResume = keptAfterUnansweredResume
        self.isRetired = false
    }

    private enum CodingKeys: String, CodingKey {
        case sessionID, hostID, transport, host, port, tmuxSessionName, tmuxMobileSessionName, lastConnectedAt
        case keptAfterUnansweredResume
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        sessionID = try c.decode(UUID.self, forKey: .sessionID)
        hostID = try c.decode(UUID.self, forKey: .hostID)
        let rawTransport = try c.decode(String.self, forKey: .transport)
        transport = Transport(rawValue: rawTransport) ?? .ssh
        isRetired = Transport(rawValue: rawTransport) == nil
        host = try c.decode(String.self, forKey: .host)
        port = try c.decode(Int.self, forKey: .port)
        tmuxSessionName = try c.decodeIfPresent(String.self, forKey: .tmuxSessionName)
        tmuxMobileSessionName = try c.decodeIfPresent(String.self, forKey: .tmuxMobileSessionName)
        lastConnectedAt = try c.decode(Date.self, forKey: .lastConnectedAt)
        keptAfterUnansweredResume = try c.decodeIfPresent(Bool.self, forKey: .keptAfterUnansweredResume) ?? false
    }
}
