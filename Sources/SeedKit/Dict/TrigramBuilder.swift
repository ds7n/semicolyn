// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import SemicolynKit

/// Limits for the English trigram table build.
public struct TrigramBuildConfig: Sendable {
    /// (first, second) pairs kept, ranked by total admitted count.
    public var maxPairs = 60_000
    /// Third words kept per pair.
    public var successorsPerPair = 8

    public init() {}
}

/// Accumulates filtered Google Books 3-gram counts (already year-summed by `ngram-filter`).
///
/// A line is admitted only when it has exactly three tokens, each of whose folded form is in
/// the vocabulary and not on the blocklist. Words are interned to dense ids so a triple is a
/// single packed key; case variants of one folded triple merge by summing.
public struct TrigramAccumulator: Sendable {
    private static let bitsPerWord: UInt64 = 21
    private let ids: [String: UInt32]
    private let vocabulary: [String]
    private let blocklist: Set<String>
    private var counts: [UInt64: UInt64] = [:]

    /// Lines accepted into ``counts``.
    public private(set) var admitted = 0
    /// Lines rejected (wrong token count, out-of-vocabulary token, or blocklisted token).
    public private(set) var rejected = 0
    /// Number of distinct folded triples held.
    public var tripleCount: Int { counts.count }

    /// - Parameters:
    ///   - vocabulary: folded words; at most 2^21 are supported.
    ///   - blocklist: folded words that must never appear in any position.
    public init(vocabulary: [String], blocklist: Set<String>) {
        precondition(vocabulary.count < 1 << Self.bitsPerWord, "vocabulary too large for packed trigram keys")
        var ids: [String: UInt32] = [:]
        var words: [String] = []
        for word in vocabulary where ids[word] == nil && !blocklist.contains(word) {
            ids[word] = UInt32(words.count)
            words.append(word)
        }
        self.ids = ids
        self.vocabulary = words
        self.blocklist = blocklist
    }

    /// Adds one n-gram. Counts saturate at `UInt64.max`.
    public mutating func add(tokens: [String], count: UInt64) {
        guard tokens.count == 3, count > 0,
            let a = ids[tokens[0].lowercased()], let b = ids[tokens[1].lowercased()],
            let c = ids[tokens[2].lowercased()]
        else {
            rejected += 1
            return
        }
        admitted += 1
        let shift = Self.bitsPerWord
        let key = UInt64(a) << (2 * shift) | UInt64(b) << shift | UInt64(c)
        let (sum, overflow) = counts[key, default: 0].addingReportingOverflow(count)
        counts[key] = overflow ? UInt64.max : sum
    }

    /// Builds the successor table: the `maxPairs` pairs with the largest total count (ties
    /// broken by (first, second) bytes ascending), each with its `successorsPerPair` best
    /// third words (count desc, text bytes asc). A successor's score is
    /// `1 + round(254 * count / topCount)` within its pair, the same scale as the English
    /// builder's bigram scores.
    public func successors(config: TrigramBuildConfig) -> [TrigramPair: [ScoredWord]] {
        let shift = Self.bitsPerWord
        let mask = (UInt64(1) << shift) - 1
        var byPair: [UInt64: [(third: UInt32, count: UInt64)]] = [:]
        for (key, count) in counts {
            byPair[key >> shift, default: []].append((UInt32(key & mask), count))
        }
        func text(_ id: UInt32) -> String { vocabulary[Int(id)] }
        func pairWords(_ pairKey: UInt64) -> (String, String) {
            (text(UInt32(pairKey >> shift)), text(UInt32(pairKey & mask)))
        }
        func bytesBefore(_ a: String, _ b: String) -> Bool { a.utf8.lexicographicallyPrecedes(b.utf8) }

        var totals: [(key: UInt64, total: UInt64)] = []
        totals.reserveCapacity(byPair.count)
        for (key, list) in byPair {
            totals.append((key, list.reduce(0 as UInt64) { $0 &+ $1.count }))
        }
        totals.sort { a, b in
            if a.total != b.total { return a.total > b.total }
            let (af, asnd) = pairWords(a.key)
            let (bf, bsnd) = pairWords(b.key)
            return af != bf ? bytesBefore(af, bf) : bytesBefore(asnd, bsnd)
        }

        var result: [TrigramPair: [ScoredWord]] = [:]
        for entry in totals.prefix(max(0, config.maxPairs)) {
            let list = (byPair[entry.key] ?? []).sorted { a, b in
                a.count != b.count ? a.count > b.count : bytesBefore(text(a.third), text(b.third))
            }.prefix(max(0, config.successorsPerPair))
            guard let top = list.first?.count, top > 0 else { continue }
            let (first, second) = pairWords(entry.key)
            result[TrigramPair(first, second)] = list.map { item in
                let scaled = 254 * Double(item.count) / Double(top)
                return ScoredWord(text: text(item.third), score: UInt8(min(255, 1 + scaled.rounded())))
            }
        }
        return result
    }
}
