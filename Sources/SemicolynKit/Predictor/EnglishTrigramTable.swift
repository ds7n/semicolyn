// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only

/// A folded (first, second) word pair, the key of an ``EnglishTrigramTable`` lookup.
public struct TrigramPair: Hashable, Sendable {
    public let first: String
    public let second: String

    public init(_ first: String, _ second: String) {
        self.first = first
        self.second = second
    }
}

/// Why an ``EnglishTrigramTable`` could not be built.
public enum EnglishTrigramTableError: Error, Equatable {
    case emptyWord
    case wordTooLong(String)
    /// A pair key or successor text is not in folded (`lowercased()`) form.
    case notFolded(String)
    case zeroScore(String)
    case emptySuccessors(first: String, second: String)
    case duplicateSuccessor(first: String, second: String, word: String)
    case tooManySuccessors(first: String, second: String)
}

/// The shipped English trigram table: for a (first, second) word pair, the likeliest
/// third words, serialized as the `GTRI` v1 binary format.
///
/// Everything is stored folded (`lowercased()`), exactly like the successor keys of
/// ``WordDictionary``; callers resolve a display case for a successor through
/// ``WordDictionary/bestStoredForm(ofFolded:)``.
///
/// Layout (little-endian): `47 54 52 49 | version u8 = 1 | wordCount u32`, then words sorted
/// by UTF-8 bytes ascending (unique, folded) as `len u8 | bytes`, then `pairCount u32` and
/// per pair `firstIndex u32 | secondIndex u32 | n u8 (1...255) | n x (succIndex u32 | score u8)`.
/// Pairs are strictly ascending by (firstIndex, secondIndex); each successor list is ordered
/// by score descending then text bytes ascending, with unique successors and scores 1...255.
public struct EnglishTrigramTable: Sendable {
    private static let magic: [UInt8] = [0x47, 0x54, 0x52, 0x49]
    private static let version: UInt8 = 1

    /// Folded words sorted by UTF-8 bytes (the on-disk word table).
    private let words: [String]
    private let wordIndex: [String: UInt32]
    /// Pair key (`firstIndex << 32 | secondIndex`) -> successors, ranked.
    private let table: [UInt64: [ScoredWord]]

    /// Number of (first, second) pairs.
    public var pairCount: Int { table.count }
    /// Number of distinct words in the word table.
    public var wordCount: Int { words.count }

    /// Builds a table from folded-pair successor lists. Lists are ranked (score desc, text
    /// bytes asc); every key word and successor must already be folded, and each list must
    /// be non-empty, at most 255 long, with unique successors and nonzero scores.
    public init(successors: [TrigramPair: [ScoredWord]]) throws {
        var wordSet = Set<String>()
        func admit(_ word: String) throws {
            if word.isEmpty { throw EnglishTrigramTableError.emptyWord }
            if word.utf8.count > 255 { throw EnglishTrigramTableError.wordTooLong(word) }
            if word != word.lowercased() { throw EnglishTrigramTableError.notFolded(word) }
            wordSet.insert(word)
        }
        var ranked: [TrigramPair: [ScoredWord]] = [:]
        for (pair, list) in successors {
            try admit(pair.first)
            try admit(pair.second)
            if list.isEmpty { throw EnglishTrigramTableError.emptySuccessors(first: pair.first, second: pair.second) }
            if list.count > 255 { throw EnglishTrigramTableError.tooManySuccessors(first: pair.first, second: pair.second) }
            var seen = Set<String>()
            for s in list {
                try admit(s.text)
                if s.score == 0 { throw EnglishTrigramTableError.zeroScore(s.text) }
                if !seen.insert(s.text).inserted {
                    throw EnglishTrigramTableError.duplicateSuccessor(first: pair.first, second: pair.second, word: s.text)
                }
            }
            ranked[pair] = list.sorted(by: EnglishTrigramTable.ranksBefore)
        }
        let sortedWords = wordSet.sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) }
        var index: [String: UInt32] = [:]
        for (i, w) in sortedWords.enumerated() { index[w] = UInt32(i) }
        var packed: [UInt64: [ScoredWord]] = [:]
        for (pair, list) in ranked {
            guard let f = index[pair.first], let s = index[pair.second] else { continue }
            packed[UInt64(f) << 32 | UInt64(s)] = list
        }
        self.init(words: sortedWords, wordIndex: index, table: packed)
    }

    private init(words: [String], wordIndex: [String: UInt32], table: [UInt64: [ScoredWord]]) {
        self.words = words
        self.wordIndex = wordIndex
        self.table = table
    }

    /// Score descending, then UTF-8 bytes ascending.
    private static func ranksBefore(_ a: ScoredWord, _ b: ScoredWord) -> Bool {
        if a.score != b.score { return a.score > b.score }
        return a.text.utf8.lexicographicallyPrecedes(b.text.utf8)
    }

    /// Likeliest third words after `first second` (both looked up case-folded), best `limit`
    /// first. Empty for `limit <= 0` or an unknown pair. Successor texts are folded.
    public func successors(of first: String, _ second: String, limit: Int) -> [ScoredWord] {
        guard limit > 0, let f = wordIndex[first.lowercased()], let s = wordIndex[second.lowercased()],
            let list = table[UInt64(f) << 32 | UInt64(s)]
        else { return [] }
        return Array(list.prefix(limit))
    }

    // MARK: - Serialization

    /// Encodes the table as `GTRI` v1.
    public func serialize() -> [UInt8] {
        var out = EnglishTrigramTable.magic
        out.append(EnglishTrigramTable.version)
        appendLE32(&out, UInt32(words.count))
        for w in words {
            let bytes = Array(w.utf8)
            out.append(UInt8(bytes.count))
            out += bytes
        }
        appendLE32(&out, UInt32(table.count))
        for key in table.keys.sorted() {
            guard let list = table[key] else { continue }
            appendLE32(&out, UInt32(key >> 32))
            appendLE32(&out, UInt32(key & 0xFFFF_FFFF))
            out.append(UInt8(list.count))
            for s in list {
                appendLE32(&out, wordIndex[s.text] ?? 0)
                out.append(s.score)
            }
        }
        return out
    }

    /// Decodes `GTRI` v1, failing closed (nil) on any structural violation: wrong magic or
    /// version, truncation, trailing bytes, unsorted or duplicate words, out-of-range indices,
    /// unordered pairs, empty or misordered successor lists, zero scores.
    public init?(deserializing bytes: [UInt8]) {
        guard bytes.count >= 9, Array(bytes[0..<4]) == EnglishTrigramTable.magic,
            bytes[4] == EnglishTrigramTable.version, let count = readLE32(bytes, 5)
        else { return nil }
        var pos = 9
        var words: [String] = []
        var rawWords: [[UInt8]] = []
        var index: [String: UInt32] = [:]
        var n: UInt32 = 0
        while n < count {
            guard pos < bytes.count else { return nil }
            let len = Int(bytes[pos])
            pos += 1
            guard len > 0, pos + len <= bytes.count else { return nil }
            let raw = Array(bytes[pos..<pos + len])
            pos += len
            let text = String(decoding: raw, as: UTF8.self)
            guard Array(text.utf8) == raw, text == text.lowercased() else { return nil }
            if let last = rawWords.last { guard last.lexicographicallyPrecedes(raw) else { return nil } }
            index[text] = n
            words.append(text)
            rawWords.append(raw)
            n += 1
        }
        guard let pairCount = readLE32(bytes, pos) else { return nil }
        pos += 4
        var table: [UInt64: [ScoredWord]] = [:]
        var lastKey: UInt64?
        var p: UInt32 = 0
        while p < pairCount {
            guard let rawFirst = readLE32(bytes, pos), let rawSecond = readLE32(bytes, pos + 4),
                pos + 9 <= bytes.count
            else { return nil }
            let m = Int(bytes[pos + 8])
            pos += 9
            guard Int(rawFirst) < words.count, Int(rawSecond) < words.count, m > 0 else { return nil }
            let key = UInt64(rawFirst) << 32 | UInt64(rawSecond)
            if let lastKey { guard key > lastKey else { return nil } }
            lastKey = key
            var list: [ScoredWord] = []
            var seen = Set<UInt32>()
            for _ in 0..<m {
                guard let rawSucc = readLE32(bytes, pos), pos + 5 <= bytes.count else { return nil }
                let score = bytes[pos + 4]
                pos += 5
                guard Int(rawSucc) < words.count, score != 0, seen.insert(rawSucc).inserted else { return nil }
                let entry = ScoredWord(text: words[Int(rawSucc)], score: score)
                if let prev = list.last { guard EnglishTrigramTable.ranksBefore(prev, entry) else { return nil } }
                list.append(entry)
            }
            table[key] = list
            p += 1
        }
        guard pos == bytes.count else { return nil }
        self.init(words: words, wordIndex: index, table: table)
    }
}
