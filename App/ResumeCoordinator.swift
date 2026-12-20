// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import SemicolynKit

/// App-side orchestrator for connection resume. Owns the `ResumableSessionStore`
/// (two-tier: encrypted metadata + Keychain secret) and turns the App's lifecycle
/// edges into store writes: `captureConnected` upserts a record at the connected
/// edge, `clear` removes it at every observable end, and `resumeOnLaunch` runs the
/// orphan sweep then the pure `resumeDecision` to tell the UI what to do.
///
/// Thin by design: no reconnect logic lives here (that is the executor in
/// `SessionView`/`ConnectionViewModel`), only persistence + the decision call.
/// SECURITY: the reconnect secret is passed straight to `store.upsert(secret:)`
/// and never logged; `.connect` lines record only lengths / parsed-ok.
@MainActor
final class ResumeCoordinator {
    private let store: ResumableSessionStore

    init(store: ResumableSessionStore) {
        self.store = store
    }

    /// Persist (or refresh) the resumable record for a session that just reached
    /// its connected edge. `secret` is the transport reattach credential (Mosh
    /// `MOSH_KEY`); nil for raw SSH (which always reconnects fresh
    /// after a prompt). `tmuxSessionName` is non-nil only for a plain-tmux session.
    /// `keptAfterUnansweredResume` carries that mark through a state-resume's first frame,
    /// before its server has answered (`ResumableSession.keptAfterUnansweredResume`).
    func captureConnected(sessionID: UUID, host: Host, transport: Transport,
                          endpoint: (host: String, port: Int), secret: Data?,
                          tmuxSessionName: String?, tmuxMobileSessionName: String? = nil,
                          keptAfterUnansweredResume: Bool = false) {
        let record = ResumableSession(
            sessionID: sessionID, hostID: host.id, transport: transport,
            host: endpoint.host, port: endpoint.port,
            tmuxSessionName: tmuxSessionName, tmuxMobileSessionName: tmuxMobileSessionName,
            lastConnectedAt: Date(), keptAfterUnansweredResume: keptAfterUnansweredResume)
        do {
            try store.upsert(record, secret: secret)
            DebugLog.shared.log(.connect,
                "resume:capture ok transport=\(transport.rawValue) hasSecret=\(secret != nil) "
                + "tmux=\(tmuxSessionName != nil) endpoint=\(endpoint.host):\(endpoint.port)")
        } catch {
            DebugLog.shared.log(.connect, "resume:capture FAILED error=\(error)")
        }
    }

    /// Rewrite `sessionID`'s record without its tmux session names, keeping its secret
    /// and saved Mosh state: tmux turned out to be missing on the host (the gesture
    /// layer was dropped), so a resume must bring back the plain shell instead of
    /// reinstalling gestures and a control channel. Metadata only; no-op without a
    /// record or when it has no tmux names. Reads only this session's record, so another
    /// record that can't be read never blocks it. Logs outcome only.
    func dropTmux(sessionID: UUID) {
        let read = store.record(sessionID: sessionID)
        guard case .found(let record) = read else {
            if case .absent = read { return }
            DebugLog.shared.log(.connect, "resume:dropTmux skipped record=\(read.label)")
            return
        }
        guard record.tmuxSessionName != nil || record.tmuxMobileSessionName != nil else { return }
        let plain = ResumableSession(
            sessionID: record.sessionID, hostID: record.hostID, transport: record.transport,
            host: record.host, port: record.port, tmuxSessionName: nil, tmuxMobileSessionName: nil,
            lastConnectedAt: record.lastConnectedAt,
            keptAfterUnansweredResume: record.keptAfterUnansweredResume)
        do {
            try store.upsert(plain, secret: nil)
            DebugLog.shared.log(.connect, "resume:dropTmux ok")
        } catch {
            DebugLog.shared.log(.connect, "resume:dropTmux FAILED error=\(error)")
        }
    }

    /// Keep `record` (its secret and saved Mosh state stay) marked as kept after an
    /// unanswered state-resume, so the next launch may resume it once more but not again
    /// (`unansweredResumeRecordAction`). Its `lastConnectedAt` stays the one it was read
    /// with: an unanswered resume is not a connection, so it does not make the record
    /// newer than a session opened since. Metadata only; logs outcome only.
    func markKeptAfterUnansweredResume(_ record: ResumableSession) {
        let marked = ResumableSession(
            sessionID: record.sessionID, hostID: record.hostID, transport: record.transport,
            host: record.host, port: record.port, tmuxSessionName: record.tmuxSessionName,
            tmuxMobileSessionName: record.tmuxMobileSessionName,
            lastConnectedAt: record.lastConnectedAt, keptAfterUnansweredResume: true)
        do {
            try store.upsert(marked, secret: nil)
            DebugLog.shared.log(.connect, "resume:markUnanswered ok")
        } catch {
            DebugLog.shared.log(.connect, "resume:markUnanswered FAILED error=\(error)")
        }
    }

    /// The saved resume record for `sessionID`, as read now. Its `mayExist` (true for a
    /// record that exists but can't be read this time: it is kept, not gone) decides
    /// whether a Mosh session with no first frame yet may be suspended (`moshPhaseAction`).
    func savedRecord(sessionID: UUID) -> SavedRead<ResumableSession> {
        store.record(sessionID: sessionID)
    }

    /// Remove the resumable record (and its secret slot) for `sessionID`. Called at
    /// every observable end: clean disconnect, teardown, and mid-flight error. Idempotent.
    func clear(sessionID: UUID) {
        do {
            try store.remove(sessionID: sessionID)
            DebugLog.shared.log(.connect, "resume:clear ok sessionID=\(sessionID)")
        } catch {
            DebugLog.shared.log(.connect, "resume:clear FAILED error=\(error)")
        }
    }

    /// Remove EVERY resume record (and secret slot) for `hostID`. Called when a host
    /// is deleted or materially edited: a deleted host has no target, and an edited
    /// host's stored endpoint may be stale, so the record must not survive to drive a
    /// resume. The store has no remove-by-host, so this iterates `all()` and removes by
    /// `sessionID`. Idempotent; logs outcome only (never a secret).
    func clear(hostID: UUID) {
        do {
            let victims = try store.all().filter { $0.hostID == hostID }
            for record in victims {
                try store.remove(sessionID: record.sessionID)
            }
            DebugLog.shared.log(.connect, "resume:clearHost hostID=\(hostID) removed=\(victims.count)")
        } catch {
            DebugLog.shared.log(.connect, "resume:clearHost FAILED hostID=\(hostID) error=\(error)")
        }
    }

    /// Run the launch resume flow: sweep orphans, then decide (pure) how to resume
    /// the most-recent readable record. Returns the action for the UI to execute. Never
    /// throws into launch: a store read error degrades to `.none` (normal launch).
    ///
    /// A record that can't be opened (corrupt) is pruned by the sweep; one that can't be
    /// read this time is kept for a later launch and skipped now, so neither hides the
    /// others. A secret that exists but can't be read counts as present: the reattach
    /// then shows the card (and keeps everything) instead of silently starting nothing.
    func resumeOnLaunch(isWarm: Bool) -> ResumeAction {
        var report: ResumeReconcileReport?
        do {
            report = try store.reconcileReport()
        } catch {
            // The sweep failed part-way (a delete threw): still resume what can be read.
            DebugLog.shared.log(.connect, "resume:onLaunch reconcile FAILED (\(error)), continuing")
        }
        do {
            let readable = try store.allReadable()
            let record = readable.records.first
            let secret = record.map { store.secretRead(sessionID: $0.sessionID) }
            let secretPresent = secret?.mayExist ?? false
            let action = resumeDecision(record: record, isWarm: isWarm, secretPresent: secretPresent)
            DebugLog.shared.log(.connect,
                "resume:onLaunch prunedCount=\(report?.pruned.count ?? 0) "
                + "corruptPruned=\(report?.corrupt.count ?? 0) unreadableKept=\(report?.unreadable.count ?? 0) "
                + "skipped=\(readable.skipped.count) hasRecord=\(record != nil) isWarm=\(isWarm) "
                + "secret=\(secret?.label ?? "none") action=\(actionLabel(action))")
            return action
        } catch {
            DebugLog.shared.log(.connect, "resume:onLaunch store read FAILED (\(error)) → none")
            return .none
        }
    }

    /// What a warm foreground re-homes for the session `sessionID`: its OWN record
    /// only, looked up by id (never the newest record in the store, which can be another
    /// screen's session). A record or secret that can't be read is logged and kept; the
    /// record yields `.none` (nothing to rebuild from) with `recordUnreadable` set, so
    /// the caller keeps the screen and says so instead of treating it as nothing saved;
    /// the secret counts as present so the reattach shows the card.
    func foregroundAction(sessionID: UUID) -> (action: ResumeAction, recordUnreadable: Bool) {
        let read = store.record(sessionID: sessionID)
        let secret = read.value.map { store.secretRead(sessionID: $0.sessionID) }
        let secretPresent = secret?.mayExist ?? false
        let action = foregroundResumeDecision(ownSessionID: sessionID, record: read.value,
                                              secretPresent: secretPresent)
        var recordUnreadable = false
        if case .unreadable(let reason) = read {
            recordUnreadable = true
            DebugLog.shared.log(.connect, "resume:foreground record unreadable (\(reason)), kept")
        }
        DebugLog.shared.log(.connect,
            "resume:foreground record=\(read.label) secret=\(secret?.label ?? "none") action=\(actionLabel(action))")
        return (action, recordUnreadable)
    }

    /// The reconnect secret for `sessionID`, read by the cold-reattach executor to
    /// rebuild the Mosh transport, telling a missing one apart from one that exists but
    /// could not be read. NEVER logged (only `label` is).
    func secretRead(sessionID: UUID) -> SavedRead<Data> {
        let read = store.secretRead(sessionID: sessionID)
        if case .unreadable(let reason) = read {
            DebugLog.shared.log(.connect, "resume:secret unreadable (\(reason))")
        }
        return read
    }

    /// Privacy-safe label for a `ResumeAction` (never carries a secret): the record's
    /// `coldReattach`/`promptRaw` payload is metadata-only by construction.
    private func actionLabel(_ action: ResumeAction) -> String {
        switch action {
        case .reforeground: return "reforeground"
        case .coldReattach: return "coldReattach"
        case .promptRaw: return "promptRaw"
        case .none: return "none"
        }
    }
}
