// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// Next-token prediction over `(first, second, next)` adjacencies: one sketch plus
/// one prefix index over the composite key `first + US + second + US + next`
/// (``TrigramKey``), so this wraps a ``LearnedVocabulary`` exactly as
/// ``LearnedBigramVocabulary`` does. `candidates(after:_:prefix:)` exposes the
/// successors of a word pair; `scale`, `pruneLiterals(below:)` and
/// `capLiterals(max:target:)` fade and bound it like the other stores.
///
/// Sketch dimensions default to the bigram's `4 x 2^16`: the store is bounded by the
/// same ``LearnedState/literalCap`` literals and faded at the same rate, so the live
/// key population (and therefore the per-cell collision load) matches the bigram
/// store's, even though the raw trigram space is larger.
public struct LearnedTrigramVocabulary: Equatable, Sendable {
    private var vocabulary: LearnedVocabulary

    /// A new, empty trigram store whose composite-key sketch has the given dimensions.
    public init(depth: Int = 4, width: Int = 1 << 16) {
        vocabulary = LearnedVocabulary(depth: depth, width: width)
    }

    /// Learn `count` occurrences of `next` following `first` then `second`. Ignored
    /// when the triple is unrecordable (see ``TrigramKey/compositeKey(first:second:next:)``)
    /// or `count` is zero.
    public mutating func record(first: String, second: String, next: String, count: UInt32 = 1,
                                storeLiteral: Bool = true) {
        guard count > 0,
              let key = TrigramKey.compositeKey(first: first, second: second, next: next) else { return }
        vocabulary.record(key, count: count, storeLiteral: storeLiteral)
    }

    /// Number of stored triple literals (count-only triples are not counted).
    public var literalCount: Int { vocabulary.literalCount }

    /// Successors of the pair `(first, second)` having `prefix`, byte-sorted with
    /// estimated counts. Empty `prefix` (the default) returns every known successor.
    /// A pair that cannot be a key (either word empty or carrying the separator)
    /// has no successors.
    public func candidates(after first: String, _ second: String, prefix: String = "") -> [TokenCount] {
        guard let lead = TrigramKey.lead(first: first, second: second) else { return [] }
        return NextTokenSource(base: vocabulary.learnedSource(), previous: lead)
            .candidates(forPrefix: prefix)
    }

    /// Multiply every sketch cell by `factor` (the fade step).
    public mutating func scale(by factor: Float) {
        vocabulary.scale(by: factor)
    }

    /// Remove every triple literal whose estimate is strictly below `threshold`.
    /// Returns the number removed.
    @discardableResult
    public mutating func pruneLiterals(below threshold: Float) -> Int {
        vocabulary.pruneLiterals(below: threshold)
    }

    /// When more than `max` triple literals are held, remove the lowest-estimate
    /// ones until exactly `target` remain (ties by composite-key byte order).
    /// Returns the number removed.
    @discardableResult
    public mutating func capLiterals(max: Int, target: Int) -> Int {
        vocabulary.capLiterals(max: max, target: target)
    }

    // MARK: - Serialization

    private static let magic: [UInt8] = [0x47, 0x4c, 0x54, 0x47]  // "GLTG"
    private static let formatVersion: UInt8 = 1
    private static let headerSize = 5  // magic(4) + version(1)

    /// Serialize: `magic | version | inner LearnedVocabulary blob`. The distinct
    /// magic guards against loading a unigram or bigram state as a trigram store.
    public func serialize() -> [UInt8] {
        var out: [UInt8] = []
        out.append(contentsOf: Self.magic)
        out.append(Self.formatVersion)
        out.append(contentsOf: vocabulary.serialize())
        return out
    }

    /// Reconstruct a trigram store of the given dimensions (default `4 x 2^16`).
    /// Fails closed (`nil`) on wrong magic/version or a rejected inner vocabulary.
    public init?(deserializing bytes: [UInt8], depth: Int = 4, width: Int = 1 << 16) {
        guard bytes.count >= Self.headerSize,
              Array(bytes[0..<4]) == Self.magic,
              bytes[4] == Self.formatVersion,
              let vocabulary = LearnedVocabulary(deserializing: Array(bytes[Self.headerSize...]),
                                                 depth: depth, width: width) else { return nil }
        self.vocabulary = vocabulary
    }
}

/// The trigram composite-key encoding: `first + US + second + US + next`, using the
/// same unit separator as ``BigramKey``, so the key is unambiguous and reversible.
enum TrigramKey {
    private static let separatorByte: UInt8 = 0x1F

    /// `first + US + second`, the shared lead of every key for that pair, or `nil`
    /// when either word is empty or carries the separator byte.
    static func lead(first: String, second: String) -> String? {
        guard !first.isEmpty, !second.isEmpty,
              !first.utf8.contains(separatorByte),
              !second.utf8.contains(separatorByte) else { return nil }
        return first + String(BigramKey.separator) + second
    }

    /// The composite key for a `(first, second, next)` triple, or `nil` when it is
    /// unrecordable: any word empty, or any word carrying the separator byte.
    static func compositeKey(first: String, second: String, next: String) -> String? {
        guard let lead = lead(first: first, second: second),
              !next.isEmpty, !next.utf8.contains(separatorByte) else { return nil }
        return lead + String(BigramKey.separator) + next
    }
}
