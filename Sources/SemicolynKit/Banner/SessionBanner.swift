// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// How loudly a banner speaks. Drives its colors (`bannerColors`) and nothing else.
public enum BannerSeverity: Int, Comparable, Sendable {
    /// Information or a normal end (a clean exit): panel colors, no alarm.
    case neutral = 0
    /// Something is degraded but working (amber).
    case warning = 1
    /// Something is broken or lost (red).
    case error = 2

    public static func < (a: BannerSeverity, b: BannerSeverity) -> Bool { a.rawValue < b.rawValue }
}

/// A button on a banner. `id` is what the app maps back to a handler.
public struct BannerAction: Equatable, Sendable, Identifiable {
    public let id: String
    public let label: String
    /// The main choice (drawn filled); the others are plain.
    public let isPrimary: Bool

    public init(id: String, label: String, isPrimary: Bool = false) {
        self.id = id; self.label = label; self.isPrimary = isPrimary
    }
}

/// One banner over a live session: what it says, how important it is, what the user can
/// do about it and when it goes away. A generic model so every kind of banner (link
/// status, session ended, tmux/Mosh fallbacks, and later the legacy-algorithms notice)
/// shares one stack, one look and one announcement path.
public struct SessionBanner: Equatable, Sendable, Identifiable {
    /// Stable per kind of banner. Posting a banner with an id already in the stack
    /// replaces it.
    public let id: String
    /// Higher wins when more banners are posted than fit on screen.
    public var priority: Int
    public var severity: BannerSeverity
    public var text: String
    /// When set, the banner shows a live "last seen Ns ago" counter built from this
    /// monotonic timestamp (same clock as the `now` passed to `displayText`).
    public var lastSeenAt: TimeInterval?
    public var actions: [BannerAction]
    /// False for a banner that must stay up (a session that has ended).
    public var isDismissible: Bool
    /// Seconds on screen before it goes away on its own; nil = until cleared or dismissed.
    public var autoDismissAfter: TimeInterval?

    public init(id: String, priority: Int, severity: BannerSeverity, text: String,
                lastSeenAt: TimeInterval? = nil, actions: [BannerAction] = [],
                isDismissible: Bool = true, autoDismissAfter: TimeInterval? = nil) {
        self.id = id; self.priority = priority; self.severity = severity; self.text = text
        self.lastSeenAt = lastSeenAt; self.actions = actions
        self.isDismissible = isDismissible; self.autoDismissAfter = autoDismissAfter
    }

    /// The line drawn at `now`: the text, plus the live "last seen" counter when it has one.
    public func displayText(now: TimeInterval) -> String {
        guard let lastSeenAt else { return text }
        return "\(text) \u{00B7} last seen \(lastSeenAgo(now - lastSeenAt)) ago"
    }

    /// What VoiceOver is told when the banner appears: the text without the counter
    /// (a counter that changes every second must not be re-read).
    public var announcement: String { text }
}

/// Ids and priorities of the banners the app posts, in one place so the order is a
/// single decision.
public enum BannerSlot {
    public static let sessionEnded = "session-ended"
    public static let connectionStatus = "connection-status"
    public static let moshFallback = "mosh-fallback"
    public static let tmuxDegraded = "tmux-degraded"
    public static let resumeNotice = "resume-notice"
    public static let notice = "notice"
    public static let deprecatedAlgorithms = "deprecated-algorithms"

    public static let sessionEndedPriority = 100
    public static let connectionStatusPriority = 80
    /// Below the link status, above the fallbacks: a weak link is worth seeing all session.
    public static let deprecatedAlgorithmsPriority = 70
    public static let moshFallbackPriority = 60
    public static let resumeNoticePriority = 50
    public static let tmuxDegradedPriority = 40
    public static let noticePriority = 20
}

/// The banners posted over a session and which of them are on screen.
///
/// At most `maxVisible` show at once, highest priority first (equal priority: the
/// older one first), laid out top to bottom so none draws over another. The rest wait
/// in line and appear as room frees up. A banner's auto-dismiss clock starts when it
/// becomes visible, not when it is posted, so a failure that was queued behind others
/// is never gone before anyone saw it. A timed banner that waits in the queue longer
/// than its own duration is dropped instead (it would be stale by the time it showed).
public struct BannerStack: Equatable, Sendable {
    public static let defaultMaxVisible = 2

    private struct Entry: Equatable, Sendable {
        var banner: SessionBanner
        var seq: Int
        /// When it became visible; nil while queued.
        var shownAt: TimeInterval?
        /// When it started waiting in the queue; nil while visible.
        var queuedSince: TimeInterval?
        /// Re-posted unchanged: restart the auto-dismiss clock at the next `advance`
        /// without announcing it again.
        var restartClock = false
    }

    public let maxVisible: Int
    private var entries: [Entry] = []
    private var nextSeq = 0

    public init(maxVisible: Int = BannerStack.defaultMaxVisible) {
        precondition(maxVisible >= 1, "a stack must show at least one banner")
        self.maxVisible = maxVisible
    }

    /// Posts `banner`, replacing any banner with the same id. A replacement that says
    /// the same thing (only the "last seen" time moved) keeps its place; if it is timed,
    /// its clock restarts (the condition just happened again) but it is not announced
    /// again. One that says something new starts over and is announced again.
    public mutating func post(_ banner: SessionBanner) {
        if let i = entries.firstIndex(where: { $0.banner.id == banner.id }) {
            let old = entries[i].banner
            let sameMessage = old.text == banner.text && old.severity == banner.severity
                && old.actions == banner.actions
            entries[i].banner = banner
            if !sameMessage {
                entries[i].shownAt = nil
                entries[i].queuedSince = nil
            } else if banner.autoDismissAfter != nil {
                entries[i].restartClock = true
            }
            return
        }
        entries.append(Entry(banner: banner, seq: nextSeq))
        nextSeq += 1
    }

    /// Removes the banner with `id` because the condition it reported is over. Returns
    /// whether there was one.
    @discardableResult
    public mutating func remove(id: String) -> Bool {
        let before = entries.count
        entries.removeAll { $0.banner.id == id }
        return entries.count != before
    }

    /// The user dismissed the banner with `id`. Refused (false) for a banner that cannot
    /// be dismissed, such as an ended session's.
    @discardableResult
    public mutating func dismiss(id: String) -> Bool {
        guard banner(id: id)?.isDismissible == true else { return false }
        return remove(id: id)
    }

    public mutating func removeAll() { entries.removeAll() }

    public func contains(id: String) -> Bool { entries.contains { $0.banner.id == id } }

    /// The banner with `id`, whether visible or queued.
    public func banner(id: String) -> SessionBanner? {
        entries.first { $0.banner.id == id }?.banner
    }

    /// Every banner posted, in show order (visible first, then the queue).
    private var ranked: [Entry] {
        entries.sorted {
            $0.banner.priority != $1.banner.priority ? $0.banner.priority > $1.banner.priority : $0.seq < $1.seq
        }
    }

    /// The banners on screen, top to bottom.
    public var visible: [SessionBanner] { ranked.prefix(maxVisible).map(\.banner) }

    /// How many are waiting for room.
    public var queuedCount: Int { max(0, entries.count - maxVisible) }

    public var isEmpty: Bool { entries.isEmpty }

    /// Brings the stack up to date at `now`: starts the clock on banners that just
    /// became visible, drops auto-dismissed ones whose time is up (which can let queued
    /// ones in, in this same call), drops timed banners that waited too long in the queue,
    /// and pauses the clock of any banner pushed back into the queue.
    /// Returns the banners that became visible (or changed what they say) in this call,
    /// for the announcement.
    @discardableResult
    public mutating func advance(now: TimeInterval) -> [SessionBanner] {
        var announcedSeqs: Set<Int> = []
        // Phase 1: drop visible banners whose time is up; a freed place promotes the next
        // one, so repeat until nothing more expires. Each pass removes at least one entry.
        while true {
            let visibleSeqs = Set(ranked.prefix(maxVisible).map(\.seq))
            var removedAny = false
            for i in entries.indices.reversed() where visibleSeqs.contains(entries[i].seq) {
                entries[i].queuedSince = nil
                if entries[i].restartClock {
                    entries[i].restartClock = false
                    if entries[i].shownAt != nil { entries[i].shownAt = now }
                }
                guard let shownAt = entries[i].shownAt else {
                    entries[i].shownAt = now
                    announcedSeqs.insert(entries[i].seq)
                    continue
                }
                if let limit = entries[i].banner.autoDismissAfter, now - shownAt >= limit {
                    entries.remove(at: i)
                    removedAny = true
                }
            }
            if !removedAny { break }
        }
        // Phase 2: whatever is still queued waits; a timed one that has waited longer than
        // its own duration is stale and is dropped.
        let visibleSeqs = Set(ranked.prefix(maxVisible).map(\.seq))
        for i in entries.indices.reversed() where !visibleSeqs.contains(entries[i].seq) {
            entries[i].shownAt = nil
            let since = entries[i].queuedSince ?? now
            entries[i].queuedSince = since
            if let limit = entries[i].banner.autoDismissAfter, now - since >= limit {
                entries.remove(at: i)
            }
        }
        return ranked.filter { announcedSeqs.contains($0.seq) }.map(\.banner)
    }

    /// The soonest time an auto-dismiss or a queue expiry comes due, for scheduling the
    /// next `advance`.
    public var nextDeadline: TimeInterval? {
        entries.compactMap { entry -> TimeInterval? in
            guard let limit = entry.banner.autoDismissAfter else { return nil }
            if let shownAt = entry.shownAt { return shownAt + limit }
            if let since = entry.queuedSince { return since + limit }
            return nil
        }.min()
    }
}
