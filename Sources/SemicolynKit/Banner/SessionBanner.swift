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

    public static let sessionEndedPriority = 100
    public static let connectionStatusPriority = 80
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
/// is never gone before anyone saw it.
public struct BannerStack: Equatable, Sendable {
    public static let defaultMaxVisible = 2

    private struct Entry: Equatable, Sendable {
        var banner: SessionBanner
        var seq: Int
        /// When it became visible; nil while queued.
        var shownAt: TimeInterval?
    }

    public let maxVisible: Int
    private var entries: [Entry] = []
    private var nextSeq = 0

    public init(maxVisible: Int = BannerStack.defaultMaxVisible) {
        precondition(maxVisible >= 1, "a stack must show at least one banner")
        self.maxVisible = maxVisible
    }

    /// Posts `banner`, replacing any banner with the same id. A replacement that says
    /// the same thing (only the "last seen" time moved) keeps its place and its clock;
    /// one that says something new starts over and is announced again.
    public mutating func post(_ banner: SessionBanner) {
        if let i = entries.firstIndex(where: { $0.banner.id == banner.id }) {
            let old = entries[i].banner
            let sameMessage = old.text == banner.text && old.severity == banner.severity
                && old.actions == banner.actions
            entries[i].banner = banner
            if !sameMessage { entries[i].shownAt = nil }
            return
        }
        entries.append(Entry(banner: banner, seq: nextSeq, shownAt: nil))
        nextSeq += 1
    }

    /// Removes the banner with `id` (dismissed, or the condition it reported is over).
    /// Returns whether there was one.
    @discardableResult
    public mutating func remove(id: String) -> Bool {
        let before = entries.count
        entries.removeAll { $0.banner.id == id }
        return entries.count != before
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
    /// ones in), and pauses the clock of any banner pushed back into the queue.
    /// Returns the banners that became visible (or changed what they say) in this call,
    /// for the announcement.
    @discardableResult
    public mutating func advance(now: TimeInterval) -> [SessionBanner] {
        var announcedSeqs: Set<Int> = []
        // Each pass either settles or removes at least one entry, so this terminates.
        while true {
            let visibleSeqs = Set(ranked.prefix(maxVisible).map(\.seq))
            var removedAny = false
            for i in entries.indices.reversed() {
                if !visibleSeqs.contains(entries[i].seq) { entries[i].shownAt = nil; continue }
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
        return ranked.filter { announcedSeqs.contains($0.seq) }.map(\.banner)
    }

    /// The soonest time an auto-dismiss comes due, for scheduling the next `advance`.
    public var nextDeadline: TimeInterval? {
        ranked.prefix(maxVisible).compactMap { entry -> TimeInterval? in
            guard let shownAt = entry.shownAt, let limit = entry.banner.autoDismissAfter else { return nil }
            return shownAt + limit
        }.min()
    }
}
