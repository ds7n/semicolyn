// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import Foundation
#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto   // Apple's swift-crypto, API-compatible on Linux
#endif

/// The user's learned vocabulary: the unigram, next-token bigram and trigram stores. A value type the app records into, flushes via ``LearnedStore``,
/// and restores at launch.
public struct LearnedState: Equatable, Sendable {
    /// Learned words between fade steps.
    public static let fadeStepWords = 1000
    /// Per-step multiplier on every sketch cell: a 25-step (25,000 word) half-life.
    public static let fadeFactor: Float = pow(2, -1.0 / 25)
    /// Literals whose estimate falls below this after a fade step are dropped.
    public static let pruneThreshold: Float = 0.1
    /// Maximum literals per store (unigram, bigram and trigram separately).
    public static let literalCap = 20_000
    /// Literal count a store is pruned down to when it exceeds ``literalCap``.
    public static let literalCapTarget = 18_000

    public var unigram: LearnedVocabulary
    public var bigram: LearnedBigramVocabulary
    /// `(first, second) -> next` adjacencies, empty for a store saved before trigrams.
    public var trigram: LearnedTrigramVocabulary
    /// Learned words since the last fade step (always below ``fadeStepWords``).
    public var wordsSinceFade: Int
    /// The user's learned typing slips (D9), persisted beside the words (`slips.sealed`).
    public var slips: LearnedSlips

    public init(unigram: LearnedVocabulary, bigram: LearnedBigramVocabulary,
                trigram: LearnedTrigramVocabulary = LearnedTrigramVocabulary(), wordsSinceFade: Int = 0,
                slips: LearnedSlips = LearnedSlips()) {
        self.unigram = unigram
        self.bigram = bigram
        self.trigram = trigram
        self.wordsSinceFade = wordsSinceFade
        self.slips = slips
    }

    /// A fresh, empty state at the spec's default dimensions, the first-launch
    /// (and fail-soft) value.
    public static var empty: LearnedState {
        LearnedState(unigram: LearnedVocabulary(), bigram: LearnedBigramVocabulary())
    }

    /// Advance the fade clock by `words` learned words. Each whole
    /// ``fadeStepWords`` applies one fade step: both stores are scaled by
    /// ``fadeFactor`` and literals below ``pruneThreshold`` are dropped. The
    /// remainder carries over. Non-positive `words` is a no-op.
    public mutating func noteLearned(words: Int) {
        guard words > 0 else { return }
        wordsSinceFade += words
        let steps = wordsSinceFade / Self.fadeStepWords
        wordsSinceFade %= Self.fadeStepWords
        for _ in 0..<steps {
            unigram.scale(by: Self.fadeFactor)
            bigram.scale(by: Self.fadeFactor)
            trigram.scale(by: Self.fadeFactor)
            unigram.pruneLiterals(below: Self.pruneThreshold)
            bigram.pruneLiterals(below: Self.pruneThreshold)
            trigram.pruneLiterals(below: Self.pruneThreshold)
        }
    }

    /// Prune each store that exceeds ``literalCap`` literals down to
    /// ``literalCapTarget``, dropping the lowest estimates first.
    public mutating func enforceCap() {
        unigram.capLiterals(max: Self.literalCap, target: Self.literalCapTarget)
        bigram.capLiterals(max: Self.literalCap, target: Self.literalCapTarget)
        trigram.capLiterals(max: Self.literalCap, target: Self.literalCapTarget)
    }

    /// True when any store holds more than ``literalCap`` literals (O(1)).
    var exceedsCap: Bool {
        unigram.literalCount > Self.literalCap || bigram.literalCount > Self.literalCap
            || trigram.literalCount > Self.literalCap
    }
}

/// The outcome of ``LearnedStore/load()``, tri-state like the sealed settings.
public enum LearnedLoad: Equatable, Sendable {
    /// The stored (or just-migrated) state.
    case found(LearnedState)
    /// Nothing usable stored: no file, or one that won't decrypt or parse (another
    /// record key, tampering, corruption). Start empty; saving over it is fine.
    case absent
    /// A file exists but can't be read (on iOS: a complete-protection file while the
    /// device is locked). Don't learn or save this session, so it isn't overwritten.
    case unreadable
}

/// Persists the learned state under a caller-provided `directory` (the app passes
/// the predictor dir; tests pass a temp dir) as `learned.sealed`: AES-GCM with the
/// record key over `"GLFD" | version 2 | wordsSinceFade LE32 | unigram sub-blob |
/// bigram sub-blob | trigram sub-blob` (sub-blobs LE32 length-prefixed). A version 1
/// file (no trigram sub-blob) still loads, with an empty trigram store. One
/// atomically-written file, so a thrown or interrupted save never pairs a fresh
/// unigram store with a stale bigram one. An old plaintext `learned.sketch` (GLRN v1) migrates once on load.
/// See `2026-11-08-predictor-learned-fade-design`.
///
/// Learned slips (``LearnedSlips``) live in a sibling `slips.sealed` (same key, `"GLSP" |
/// version 1 | SHA-256 of the learned.sealed bytes written with it | slips`), so
/// `learned.sealed` keeps its format and an older build still reads it. The slips load
/// only when the words file loaded and still hashes to that digest; otherwise (an older
/// build rewrote the words, the sibling is missing or malformed) they start empty and the
/// sibling is deleted.
public struct LearnedStore {
    private let directory: URL
    private let key: SymmetricKey
    /// Atomic file write, injectable so tests can fail the sealed write while the
    /// directory stays writable.
    private let write: (Data, URL) throws -> Void

    private var sealedURL: URL { directory.appendingPathComponent("learned.sealed") }
    private var legacyURL: URL { directory.appendingPathComponent("learned.sketch") }
    private var slipsURL: URL { directory.appendingPathComponent("slips.sealed") }
    private static let slipsMagic: [UInt8] = [0x47, 0x4c, 0x53, 0x50]  // "GLSP"
    private static let slipsVersion: UInt8 = 1

    private static let magic: [UInt8] = [0x47, 0x4c, 0x46, 0x44]  // "GLFD"
    private static let formatVersion: UInt8 = 2
    /// The first sealed format, without the trigram sub-blob; still readable.
    private static let versionWithoutTrigrams: UInt8 = 1
    private static let headerSize = 9  // magic(4) + version(1) + wordsSinceFade(4)

    /// A store under `directory`, sealed with `key` (the record key).
    public init(directory: URL, key: SymmetricKey) {
        self.init(directory: directory, key: key, write: Self.atomicWrite)
    }

    /// As ``init(directory:key:)`` with the atomic-write step replaced (test seam).
    init(directory: URL, key: SymmetricKey, write: @escaping (Data, URL) throws -> Void) {
        self.directory = directory
        self.key = key
        self.write = write
    }

    private static func atomicWrite(_ data: Data, to url: URL) throws {
        #if os(iOS)
        try data.write(to: url, options: [.atomic, .completeFileProtection])
        #else
        try data.write(to: url, options: [.atomic])
        #endif
    }

    /// Seal and persist `state` atomically, overwriting any prior save and creating
    /// `directory` if absent. Throws on a sealing or I/O failure.
    public func save(_ state: LearnedState) throws {
        let box = try AES.GCM.seal(Data(Self.serialize(state)), using: key)
        // `combined` is nil only for a non-default nonce size; `seal(_:using:)`
        // always uses the default 12-byte nonce, so this cannot fail.
        let sealed = box.combined!
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try write(sealed, sealedURL)
        // The sealed copy is durable: no plaintext may outlive it (a failed earlier
        // removal, or a malformed legacy file that never migrated).
        try? FileManager.default.removeItem(at: legacyURL)
        try saveSlips(state.slips, wordsFile: sealed)
    }

    /// Writes the slips sibling bound to `wordsFile` (the sealed words bytes just written),
    /// or removes it when there are no slips.
    private func saveSlips(_ slips: LearnedSlips, wordsFile: Data) throws {
        guard !slips.isEmpty else {
            try Self.removeIfPresent(slipsURL)
            return
        }
        var plain = Self.slipsMagic + [Self.slipsVersion]
        plain += Array(SHA256.hash(data: wordsFile))
        plain += slips.serialize()
        try write(try AES.GCM.seal(Data(plain), using: key).combined!, slipsURL)
    }

    /// The slips bound to `wordsFile`: `nil` when the sibling exists but cannot be read
    /// (the caller reports `.unreadable`); empty, with the sibling deleted, when it is
    /// missing, malformed, of another version or bound to other words.
    private func loadSlips(wordsFile: Data) -> LearnedSlips? {
        let files = FileManager.default
        guard files.fileExists(atPath: slipsURL.path) else { return LearnedSlips() }
        guard let data = try? Data(contentsOf: slipsURL) else { return nil }
        let header = Self.slipsMagic.count + 1
        let digest = Array(SHA256.hash(data: wordsFile))
        guard let box = try? AES.GCM.SealedBox(combined: data),
              let plain = try? AES.GCM.open(box, using: key).map({ $0 }),
              plain.count >= header + digest.count,
              Array(plain[0..<Self.slipsMagic.count]) == Self.slipsMagic,
              plain[Self.slipsMagic.count] == Self.slipsVersion,
              Array(plain[header..<(header + digest.count)]) == digest,
              let slips = LearnedSlips(deserializing: Array(plain[(header + digest.count)...])) else {
            try? files.removeItem(at: slipsURL)
            return LearnedSlips()
        }
        return slips
    }

    /// The persisted learned state. Never throws:
    /// - `learned.sealed` present: a read error is ``LearnedLoad/unreadable``; a file
    ///   that won't open or parse is ``LearnedLoad/absent``. Any leftover
    ///   `learned.sketch` is removed (best effort).
    /// - Otherwise an old `learned.sketch`: a read error is `.unreadable`, a parse
    ///   failure `.absent`; a parsed one is sealed and the old file deleted only if
    ///   that save succeeded (a failed save retries next session). `.found` either way.
    /// - Neither: `.absent`.
    public func load() -> LearnedLoad {
        let files = FileManager.default
        if files.fileExists(atPath: sealedURL.path) {
            guard let data = try? Data(contentsOf: sealedURL) else { return .unreadable }
            guard let box = try? AES.GCM.SealedBox(combined: data),
                  let plain = try? AES.GCM.open(box, using: key),
                  var state = Self.deserialize([UInt8](plain)) else {
                try? files.removeItem(at: slipsURL)
                return .absent
            }
            try? files.removeItem(at: legacyURL)   // leftover plaintext from a failed removal
            guard let slips = loadSlips(wordsFile: data) else { return .unreadable }
            state.slips = slips
            return .found(state)
        }
        try? files.removeItem(at: slipsURL)   // slips never outlive their words file
        guard files.fileExists(atPath: legacyURL.path) else { return .absent }
        guard let data = try? Data(contentsOf: legacyURL) else { return .unreadable }
        guard let migrated = legacyLearnedState([UInt8](data)) else { return .absent }
        // `save` removes the legacy file only after the sealed write succeeds.
        try? save(migrated)
        return .found(migrated)
    }

    /// Delete `learned.sealed` and any old `learned.sketch`. Idempotent: a missing
    /// file is not an error (panic-purge on a never-saved store must not throw).
    /// Other I/O errors propagate.
    public func delete() throws {
        try Self.removeIfPresent(sealedURL)
        try Self.removeIfPresent(legacyURL)
        try Self.removeIfPresent(slipsURL)
    }

    private static func removeIfPresent(_ url: URL) throws {
        do {
            try FileManager.default.removeItem(at: url)
        } catch let error as CocoaError where error.code == .fileNoSuchFile {
            return
        }
    }

    /// The sealed plaintext: `magic | version | wordsSinceFade | unigram | bigram | trigram`.
    /// The fade clock is normalized below ``LearnedState/fadeStepWords`` so a valid
    /// state never writes a value ``deserialize(_:)`` rejects.
    private static func serialize(_ state: LearnedState) -> [UInt8] {
        var out: [UInt8] = []
        out.append(contentsOf: magic)
        out.append(formatVersion)
        appendLE32(&out, UInt32(clamping: state.wordsSinceFade % LearnedState.fadeStepWords))
        appendSubBlob(&out, state.unigram.serialize())
        appendSubBlob(&out, state.bigram.serialize())
        appendSubBlob(&out, state.trigram.serialize())
        return out
    }

    /// Parse the sealed plaintext (version 1 or 2; a version 1 file yields an empty
    /// trigram store). Fails closed (`nil`) on wrong magic/version, a
    /// fade clock at or past ``LearnedState/fadeStepWords``, a rejected or
    /// wrong-dimension sub-blob, or trailing slack.
    private static func deserialize(_ bytes: [UInt8]) -> LearnedState? {
        guard bytes.count >= headerSize,
              Array(bytes[0..<4]) == magic,
              bytes[4] == formatVersion || bytes[4] == versionWithoutTrigrams,
              let rawWords = readLE32(bytes, 5),
              rawWords < LearnedState.fadeStepWords else { return nil }
        var p = headerSize
        guard let unigramBlob = readLengthPrefixed(bytes, &p),
              let bigramBlob = readLengthPrefixed(bytes, &p) else { return nil }
        var trigram = LearnedTrigramVocabulary()
        if bytes[4] == formatVersion {
            guard let trigramBlob = readLengthPrefixed(bytes, &p),
                  let parsed = LearnedTrigramVocabulary(deserializing: trigramBlob) else { return nil }
            trigram = parsed
        }
        guard p == bytes.count,                                   // no trailing slack
              let unigram = LearnedVocabulary(deserializing: unigramBlob),
              let bigram = LearnedBigramVocabulary(deserializing: bigramBlob) else { return nil }
        return LearnedState(unigram: unigram, bigram: bigram, trigram: trigram,
                            wordsSinceFade: Int(rawWords))
    }
}

/// Clear learned words: reset the running engine FIRST and wait for it, then delete the
/// stored vocabulary, so nothing in memory can be saved back over the deletion. A failed
/// delete still leaves the engine reset, and the error reaches the caller.
public func purgeLearnedWords(resetEngine: () async -> Void, deleteStore: () throws -> Void) async throws {
    await resetEngine()
    try deleteStore()
}
