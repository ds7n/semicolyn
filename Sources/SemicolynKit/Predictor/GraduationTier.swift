// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only

/// The privacy confidence a token graduates with, decides whether its literal is
/// persisted (high) or only its lossy frequency count (low). L6 hands this to L7.
public enum LearnConfidence: Sendable, Equatable { case high, low }

/// One occurrence to persist into the learned store when a token graduates (or,
/// post-graduation, passes straight through). Mirrors the `record(token, count,
/// after: previous)` shape the engine already uses.
public struct GraduatedOccurrence: Equatable, Hashable, Sendable {
    public let token: String
    public let previous: String?
    /// The token before `previous` (trigram context); `nil` when there is none, and
    /// always `nil` when `previous` is.
    public let previous2: String?
    public let count: UInt32
    public let confidence: LearnConfidence
    public init(token: String, previous: String?, previous2: String? = nil, count: UInt32,
                confidence: LearnConfidence) {
        self.token = token; self.previous = previous; self.previous2 = previous2
        self.count = count; self.confidence = confidence
    }
}

/// L6 frequency-graduation tier (pure, ephemeral, never persisted). A token does
/// not enter the persistent learned vocabulary on first sight: it must recur across
/// ≥ `threshold` DISTINCT preceding-token contexts, OR be typed ≥ `threshold` times
/// at start-of-line (`previous == nil`), first. A password typed at a prompt has a
/// non-nil preceding word, so it needs N *distinct* contexts → a once/few-typed
/// password (even a low-entropy human one L5 can't match) never graduates; a bare
/// command repeated at the prompt graduates via the nil count (utility).
///
/// On graduation the accumulated pre-graduation occurrences are BACKFILLED (returned
/// all at once) so frequency ranking reflects the true history. Bounded by
/// `maxTracked` (oldest-pending eviction) so a long/hostile session can't grow it
/// unboundedly; eviction only ever DELAYS learning (safe).
public struct GraduationTier: Equatable, Sendable {
    /// One recorded admit within the current line, the unit `forgetLastLine` reverses.
    private struct LineEntry: Equatable, Sendable {
        let token: String
        let context: Context
        let count: UInt32
    }

    /// The preceding tokens an occurrence was seen after. Graduation counts DISTINCT
    /// `previous` values only, so a varying `previous2` never counts as a new context
    /// (a secret typed after one fixed word cannot graduate by varying the word before).
    private struct Context: Hashable, Sendable {
        let previous: String?
        let previous2: String?
    }

    /// Tokens that have crossed the threshold, record directly, no deferral.
    private var graduated: Set<String> = []
    /// Un-graduated tokens → their contexts → accumulated count.
    private var pending: [String: [Context: UInt32]] = [:]
    /// Insertion order of pending token keys, for oldest-first eviction.
    private var pendingOrder: [String] = []
    /// Tokens admitted since the last `beginLine()`, newest line only, the unit
    /// `forgetLastLine()` reverses. Bounded implicitly by a line's token count.
    private var lastLineTokens: [LineEntry] = []
    private let threshold: Int
    private let maxTracked: Int

    public init(threshold: Int = 3, maxTracked: Int = 4096) {
        self.threshold = max(1, threshold)
        self.maxTracked = max(1, maxTracked)
    }

    /// Admit one observed occurrence. Returns the occurrences to persist NOW: empty
    /// while the token is still deferred; on the graduating call, every accumulated
    /// occurrence (backfill); post-graduation, just this occurrence.
    /// The passed `confidence` is stamped onto every returned occurrence (backfill
    /// and passthrough alike) so L7 knows how to persist it.
    /// `requiredContexts` overrides the tier threshold for this call (`nil` keeps the
    /// threshold; values below 1 are clamped to 1). The caller picks it from how
    /// trustworthy the word is (tapped, already learned, dictionary word, known tool).
    /// `previous2` is the trigram context carried through to the occurrences; it never
    /// affects when a token graduates.
    public mutating func admit(token: String, previous: String?, previous2: String? = nil, count: UInt32,
                               confidence: LearnConfidence,
                               requiredContexts: Int? = nil) -> [GraduatedOccurrence] {
        let context = Context(previous: previous, previous2: previous == nil ? nil : previous2)
        if graduated.contains(token) {
            return [GraduatedOccurrence(token: token, previous: context.previous, previous2: context.previous2,
                                        count: count, confidence: confidence)]
        }
        if pending[token] == nil {
            evictIfNeeded()
            pending[token] = [:]
            pendingOrder.append(token)
        }
        pending[token]![context, default: 0] += count
        lastLineTokens.append(LineEntry(token: token, context: context, count: count))

        let contexts = pending[token]!
        let distinctPrevious = Set(contexts.keys.map(\.previous)).count
        let startOfLine = contexts.filter { $0.key.previous == nil }.values.reduce(0, +)
        let required = max(1, requiredContexts ?? threshold)
        // Combined predicate: ≥N distinct preceding tokens, OR ≥N start-of-line
        // (nil) occurrences. A bare command repeated at the prompt graduates via the
        // nil count; a prompt-secret (non-nil preceding word) needs N distinct
        // contexts and so a once/few-typed password never graduates.
        let graduates = distinctPrevious >= required || startOfLine >= UInt32(required)
        guard graduates else { return [] }
        // Graduate: flush the backfill, promote, drop from pending.
        let flushed = contexts.map {
            GraduatedOccurrence(token: token, previous: $0.key.previous, previous2: $0.key.previous2,
                                count: $0.value, confidence: confidence)
        }
        graduated.insert(token)
        pending[token] = nil
        pendingOrder.removeAll { $0 == token }
        return flushed
    }

    /// Mark a line boundary. The App calls this at each Enter, before recording the
    /// line's tokens, so `lastLineTokens` captures exactly this line's admits.
    public mutating func beginLine() { lastLineTokens.removeAll(keepingCapacity: true) }

    /// Reverse the current line's still-pending increments (surgical forget-last-line).
    /// Graduated tokens are untouched by design, they are in the persistent store and
    /// not surgically reachable; L7 confidence tiering means a low-confidence one has
    /// no literal to leak. Panic-purge is the fallback for graduated state.
    public mutating func forgetLastLine() {
        for entry in lastLineTokens {
            guard var contexts = pending[entry.token] else { continue }  // graduated/evicted → skip
            let cur = contexts[entry.context] ?? 0
            let reduced = cur - min(cur, entry.count)
            if reduced == 0 { contexts[entry.context] = nil } else { contexts[entry.context] = reduced }
            if contexts.isEmpty {
                pending[entry.token] = nil
                pendingOrder.removeAll { $0 == entry.token }
            } else {
                pending[entry.token] = contexts
            }
        }
        lastLineTokens.removeAll(keepingCapacity: true)
    }

    /// Clear all ephemeral state (context/incognito/host switch). Graduated tokens
    /// are also forgotten, this is a session-scoped tier; the persistent store holds
    /// what already graduated.
    public mutating func reset() {
        graduated.removeAll()
        pending.removeAll()
        pendingOrder.removeAll()
        lastLineTokens.removeAll()
    }

    /// Evict the oldest pending token if at capacity, to bound memory. Only delays
    /// learning for the evicted token (safe).
    private mutating func evictIfNeeded() {
        guard pending.count >= maxTracked, let oldest = pendingOrder.first else { return }
        pending[oldest] = nil
        pendingOrder.removeFirst()
    }
}
