// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only

/// Which part of the typed token a typo chip repairs.
public enum TypoRepair: Equatable, Sendable {
    /// The chip replaces the whole token with its fix (`rhe` -> `the`).
    case wholeWord
    /// The chip completes a prefix one edit away (`thw` -> `there`).
    case prefix
}

/// One letter slip: the key the user meant and the key they hit.
public struct KeyPair: Equatable, Hashable, Sendable {
    public let intended: Character
    public let hit: Character
    public init(intended: Character, hit: Character) {
        self.intended = intended
        self.hit = hit
    }
}

/// A correction chip the user tapped (D9): the typo, its fix and the letter slips that
/// explain it. Built at accept time by ``slipEvent(accepting:tracker:)`` and handed to the
/// engine at line commit (``PredictorEngine/recordSlips(_:)``).
public struct SlipEvent: Equatable, Sendable {
    /// The typed token's folded lookup word.
    public let typo: String
    /// The chip's folded text.
    public let correction: String
    /// Letter slips, for a same-length fix differing in 1 or 2 positions (not a swap).
    public let keyPairs: [KeyPair]
    public init(typo: String, correction: String, keyPairs: [KeyPair]) {
        self.typo = typo
        self.correction = correction
        self.keyPairs = keyPairs
    }
}

/// The slip event for tapping `chip` while `tracker` holds the line before the edit, or nil:
/// not a whole-word correction chip, nothing typed, or the typed token sits in a secret
/// position (``InputTokenTracker/currentTokenIsSecretValue``).
public func slipEvent(accepting chip: Suggestion, tracker: InputTokenTracker) -> SlipEvent? {
    guard chip.kind == .correction, chip.repair == .wholeWord, !tracker.currentTokenIsSecretValue else { return nil }
    let token = lineContext(line: tracker.line, isKnownTool: { _ in false }).currentToken
    let typo = lookupWord(fromToken: token).word.lowercased()
    let correction = chip.text.lowercased()
    guard !typo.isEmpty, !correction.isEmpty, typo != correction else { return nil }
    return SlipEvent(typo: typo, correction: correction, keyPairs: keySlipPairs(typo: typo, correction: correction))
}

/// The (intended, hit) letters where `typo` and `correction` differ, when both have the
/// same length and differ in 1 or 2 positions that are not a swap of two adjacent letters
/// (`teh` vs `the`); otherwise none.
func keySlipPairs(typo: String, correction: String) -> [KeyPair] {
    let a = Array(typo), b = Array(correction)
    guard a.count == b.count else { return [] }
    let diffs = a.indices.filter { a[$0] != b[$0] }
    guard (1...2).contains(diffs.count) else { return [] }
    if diffs.count == 2, diffs[1] == diffs[0] + 1, a[diffs[0]] == b[diffs[1]], a[diffs[1]] == b[diffs[0]] {
        return []
    }
    return diffs.map { KeyPair(intended: b[$0], hit: a[$0]) }
}

/// The events whose correction is still a committed token of the line (by folded lookup
/// word): a tap the user undid before Enter teaches nothing.
public func survivingSlipEvents(_ events: [SlipEvent], committedTokens: [String]) -> [SlipEvent] {
    let words = Set(committedTokens.map { lookupWord(fromToken: $0).word.lowercased() })
    return events.filter { words.contains($0.correction) }
}

/// The user's learned slips (D9): word slips (`rhe` -> `the`, counted per correction) and
/// letter-pair slips (hit `r` aiming for `t`). Bounded; never faded (a follow-up).
public struct LearnedSlips: Equatable, Sendable {
    /// Most typo keys kept; the lowest total count is evicted first.
    static let maxWordSlipKeys = 2_000
    /// Most corrections kept per typo.
    static let maxCorrectionsPerTypo = 4
    /// Most word slips waiting for their second line.
    static let maxPendingWordSlips = 512
    /// Count at which a key slip's term saturates.
    static let keySlipSaturation: UInt32 = 16
    /// Count at which a word slip's boost saturates.
    static let wordSlipSaturation: UInt32 = 8

    /// Folded typo -> folded correction -> count.
    public private(set) var wordSlips: [String: [String: UInt32]] = [:]
    /// `intended * 26 + hit` (letters `a...z`) -> count.
    public private(set) var keySlips: [Int: UInt32] = [:]
    /// Word slips seen on one line so far (ephemeral, never persisted): a slip is stored
    /// only when it recurs on a second line.
    private var pendingWordSlips: [String] = []

    public init() {}

    /// True when nothing is stored.
    public var isEmpty: Bool { wordSlips.isEmpty && keySlips.isEmpty }

    private static let letters = Array("abcdefghijklmnopqrstuvwxyz")

    private static func keyIndex(_ pair: KeyPair) -> Int? {
        guard let i = letters.firstIndex(of: pair.intended), let h = letters.firstIndex(of: pair.hit) else {
            return nil
        }
        return i * letters.count + h
    }

    /// The count stored for one key slip.
    public func count(intended: Character, hit: Character) -> UInt32 {
        Self.keyIndex(KeyPair(intended: intended, hit: hit)).flatMap { keySlips[$0] } ?? 0
    }

    /// Folds one committed line's events in: each key pair adds 1; a word slip (once per
    /// line) is stored with count 2 on its second line and adds 1 after that.
    mutating func promote(_ events: [SlipEvent]) {
        for pair in events.flatMap(\.keyPairs) {
            guard let index = Self.keyIndex(pair) else { continue }
            keySlips[index, default: 0] &+= 1
        }
        var seen = Set<String>()
        for event in events where seen.insert(event.typo + "\u{0}" + event.correction).inserted {
            addWordSlip(typo: event.typo, correction: event.correction)
        }
    }

    private mutating func addWordSlip(typo: String, correction: String) {
        if let count = wordSlips[typo]?[correction] {
            wordSlips[typo]![correction] = count &+ 1
            return
        }
        let key = typo + "\u{0}" + correction
        guard let pending = pendingWordSlips.firstIndex(of: key) else {
            if pendingWordSlips.count >= Self.maxPendingWordSlips { pendingWordSlips.removeFirst() }
            pendingWordSlips.append(key)
            return
        }
        pendingWordSlips.remove(at: pending)
        wordSlips[typo, default: [:]][correction] = 2
        if let corrections = wordSlips[typo], corrections.count > Self.maxCorrectionsPerTypo,
           let lowest = Self.lowest(corrections) {
            wordSlips[typo]![lowest] = nil
        }
        if wordSlips.count > Self.maxWordSlipKeys,
           let lowest = Self.lowest(wordSlips.mapValues { $0.values.reduce(0, +) }) {
            wordSlips[lowest] = nil
        }
    }

    /// The key with the lowest count (ties: the UTF-8 greatest, so the earliest text stays).
    private static func lowest(_ counts: [String: UInt32]) -> String? {
        counts.min { a, b in
            a.value != b.value ? a.value < b.value : b.key.utf8.lexicographicallyPrecedes(a.key.utf8)
        }?.key
    }

    /// Forgets the word slips still waiting for a second line.
    mutating func dropPending() { pendingWordSlips = [] }

    /// The stored key slips as ranking terms (`learnedTerm`, saturating at 16).
    func keySlipTerms() -> KeySlips {
        guard !keySlips.isEmpty else { return .none }
        return KeySlips(terms: keySlips.map { index, count in
            (Self.letters[index / 26], Self.letters[index % 26],
             learnedTerm(count: count, saturation: Self.keySlipSaturation))
        })
    }

    /// The stored corrections for `typo` (folded) and their boost terms (`learnedTerm`,
    /// saturating at 8).
    func wordSlipBoosts(for typo: String) -> [(correction: String, boost: Double)] {
        (wordSlips[typo.lowercased()] ?? [:]).map { ($0.key, learnedTerm(count: $0.value, saturation: Self.wordSlipSaturation)) }
    }

    // MARK: Serialization

    /// `wordSlips` and `keySlips` as two length-prefixed sub-blobs (pending slips are
    /// never written).
    func serialize() -> [UInt8] {
        var words: [UInt8] = []
        appendLE32(&words, UInt32(wordSlips.count))
        for typo in wordSlips.keys.sorted() {
            let corrections = wordSlips[typo]!
            appendSubBlob(&words, Array(typo.utf8))
            appendLE32(&words, UInt32(corrections.count))
            for correction in corrections.keys.sorted() {
                appendSubBlob(&words, Array(correction.utf8))
                appendLE32(&words, corrections[correction]!)
            }
        }
        var keys: [UInt8] = []
        appendLE32(&keys, UInt32(keySlips.count))
        for index in keySlips.keys.sorted() {
            appendLE32(&keys, UInt32(index))
            appendLE32(&keys, keySlips[index]!)
        }
        var out: [UInt8] = []
        appendSubBlob(&out, words)
        appendSubBlob(&out, keys)
        return out
    }

    /// Parses ``serialize()``'s bytes; nil on any malformed, out-of-bound or trailing data.
    init?(deserializing bytes: [UInt8]) {
        var p = 0
        guard let words = readLengthPrefixed(bytes, &p), let keys = readLengthPrefixed(bytes, &p),
              p == bytes.count else { return nil }
        var q = 0
        guard let typoCount = readLE32(words, q), typoCount <= Self.maxWordSlipKeys else { return nil }
        q += 4
        for _ in 0..<typoCount {
            guard let typoBytes = readLengthPrefixed(words, &q), let n = readLE32(words, q),
                  n <= Self.maxCorrectionsPerTypo else { return nil }
            q += 4
            let typo = String(decoding: typoBytes, as: UTF8.self)
            for _ in 0..<n {
                guard let correctionBytes = readLengthPrefixed(words, &q), let count = readLE32(words, q) else {
                    return nil
                }
                q += 4
                wordSlips[typo, default: [:]][String(decoding: correctionBytes, as: UTF8.self)] = count
            }
        }
        guard q == words.count else { return nil }
        var k = 0
        guard let keyCount = readLE32(keys, k), keyCount <= 26 * 26 else { return nil }
        k += 4
        for _ in 0..<keyCount {
            guard let index = readLE32(keys, k), index < 26 * 26, let count = readLE32(keys, k + 4) else { return nil }
            k += 8
            keySlips[Int(index)] = count
        }
        guard k == keys.count else { return nil }
    }
}
