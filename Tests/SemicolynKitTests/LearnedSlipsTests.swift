// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import XCTest
import Foundation
#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
@testable import SemicolynKit

private func fix(_ text: String) -> Suggestion {
    Suggestion(text: text, kind: .correction, score: 0.7, repair: .wholeWord)
}

private func tracker(typing line: String) -> InputTokenTracker {
    var t = InputTokenTracker()
    _ = t.observe(Array(line.utf8))
    return t
}

private func pair(_ intended: Character, _ hit: Character) -> KeyPair { KeyPair(intended: intended, hit: hit) }

/// Slip events built at chip-tap time (D9).
final class SlipEventTests: XCTestCase {
    func testWholeWordFixGivesWordAndKeySlips() {
        XCTAssertEqual(slipEvent(accepting: fix("the"), tracker: tracker(typing: "echo rhe")),
                       SlipEvent(typo: "rhe", correction: "the", keyPairs: [pair("t", "r")]))
        XCTAssertEqual(slipEvent(accepting: fix("where"), tracker: tracker(typing: "wgwre"))?.keyPairs,
                       [pair("h", "g"), pair("e", "w")])
        XCTAssertEqual(slipEvent(accepting: fix("The"), tracker: tracker(typing: "I think Rhe"))?.correction, "the",
                       "folded")
    }

    func testSwapAndLengthChangeGiveNoKeySlips() {
        XCTAssertEqual(slipEvent(accepting: fix("the"), tracker: tracker(typing: "teh")),
                       SlipEvent(typo: "teh", correction: "the", keyPairs: []), "transposition")
        XCTAssertEqual(slipEvent(accepting: fix("which"), tracker: tracker(typing: "wich"))?.keyPairs, [], "insertion")
        XCTAssertEqual(keySlipPairs(typo: "abcd", correction: "xyzd"), [], "3 substitutions")
    }

    func testNoEventInASecretPosition() {
        XCTAssertNil(slipEvent(accepting: fix("sunflower"), tracker: tracker(typing: "mysql --password sunflowr")))
        XCTAssertNil(slipEvent(accepting: fix("sunflower"),
                               tracker: tracker(typing: "curl -H \"Authorization: Bearer sunflowr")))
        var pasting = InputTokenTracker()
        pasting.beginPaste()
        _ = pasting.observe(Array("rhe".utf8))
        XCTAssertNil(slipEvent(accepting: fix("the"), tracker: pasting), "inside a paste")
        // Control: the same word after an ordinary flag gives an event.
        XCTAssertNotNil(slipEvent(accepting: fix("sunflower"), tracker: tracker(typing: "mysql --verbose sunflowr")))
    }

    func testOnlyWholeWordCorrectionChipsCount() {
        let t = tracker(typing: "echo rhe")
        XCTAssertNil(slipEvent(accepting: Suggestion(text: "there", kind: .correction, score: 0.3, repair: .prefix),
                               tracker: t))
        XCTAssertNil(slipEvent(accepting: Suggestion(text: "the", kind: .completion, score: 0.3), tracker: t))
        XCTAssertNil(slipEvent(accepting: Suggestion(text: "the", kind: .correction, score: 0.3), tracker: t),
                     "no repair")
    }

    func testSurvivingSlipEvents() {
        let event = SlipEvent(typo: "rhe", correction: "the", keyPairs: [])
        XCTAssertEqual(survivingSlipEvents([event], committedTokens: ["echo", "the."]), [event], "retracted space")
        XCTAssertEqual(survivingSlipEvents([event], committedTokens: ["echo", "The"]), [event])
        XCTAssertEqual(survivingSlipEvents([event], committedTokens: ["echo", "rhe"]), [], "tap undone")
        XCTAssertEqual(survivingSlipEvents([event], committedTokens: ["echo", "there"]), [])
    }

    func testRankerMarksFixAndPrefixChips() throws {
        let english = try WordDictionary(entries: [ScoredWord(text: "the", score: 255),
                                                   ScoredWord(text: "there", score: 200)], successors: [:])
        let e = PredictorEngine(learned: .empty, english: english, commands: nil)
        let chips = e.suggestions(line: "I think thw", lineOptedOut: false)
        XCTAssertEqual(chips.first { $0.text == "the" }?.repair, .wholeWord)
        XCTAssertEqual(chips.first { $0.text == "there" }?.repair, .prefix)
    }
}

/// Engine learning of slips: gate, journal, recurrence (D9).
final class SlipLearningTests: XCTestCase {
    private func engine(learns: Bool = true) throws -> PredictorEngine {
        let english = try WordDictionary(entries: [
            ScoredWord(text: "the", score: 255), ScoredWord(text: "tge", score: 20),
            ScoredWord(text: "zzq", score: 20)], successors: [:])
        return PredictorEngine(learned: .empty, english: english, commands: nil, learns: learns)
    }

    private let rhe = SlipEvent(typo: "rhe", correction: "the", keyPairs: [KeyPair(intended: "t", hit: "r")])

    func testKeySlipsLearnAtTheNextLineAndWordSlipsOnTheSecondLine() throws {
        var e = try engine()
        e.beginLine(); e.recordSlips([rhe])
        XCTAssertTrue(e.state.slips.isEmpty, "journal only until the next line")
        e.beginLine()
        XCTAssertEqual(e.state.slips.count(intended: "t", hit: "r"), 1)
        XCTAssertEqual(e.state.slips.wordSlips, [:], "one line is not enough")
        e.recordSlips([rhe, rhe])
        e.beginLine()
        XCTAssertEqual(e.state.slips.count(intended: "t", hit: "r"), 3)
        XCTAssertEqual(e.state.slips.wordSlips, ["rhe": ["the": 2]])
        e.recordSlips([rhe]); e.beginLine()
        XCTAssertEqual(e.state.slips.wordSlips, ["rhe": ["the": 3]])
    }

    func testForgetLastLineDropsItsSlips() throws {
        var e = try engine()
        e.recordSlips([rhe])
        e.forgetLastLine()
        e.beginLine()
        XCTAssertTrue(e.state.slips.isEmpty)
    }

    func testNotLearnedWhilePrivateOrPaused() throws {
        var off = try engine(learns: false)
        off.recordSlips([rhe]); off.beginLine()
        XCTAssertTrue(off.state.slips.isEmpty)
        var paused = try engine()
        paused.learningPaused = true
        paused.recordSlips([rhe]); paused.beginLine()
        XCTAssertTrue(paused.state.slips.isEmpty)
    }

    private func learnedKeySlips(_ event: SlipEvent, filter: TokenFilter = .init()) throws -> UInt32 {
        var e = try engine()
        e.filter = filter
        e.recordSlips([event]); e.beginLine()
        return e.state.slips.count(intended: "t", hit: "r")
    }

    func testRejectedEvents() throws {
        let pairs = [KeyPair(intended: "t", hit: "r")]
        XCTAssertEqual(try learnedKeySlips(SlipEvent(typo: "rhe", correction: "tge", keyPairs: pairs)), 0,
                       "correction is a typo")
        XCTAssertEqual(try learnedKeySlips(SlipEvent(typo: "rhe", correction: "zzq", keyPairs: pairs)), 0,
                       "correction is a weak entry")
        XCTAssertEqual(try learnedKeySlips(SlipEvent(typo: "rh3", correction: "the", keyPairs: pairs)), 0,
                       "not letters only")
        XCTAssertEqual(try learnedKeySlips(rhe, filter: TokenFilter(patterns: [.hasPrefix("rh")])), 0, "filter-excluded typo")
    }

    func testTypoLengthBounds() throws {
        let pairs = [KeyPair(intended: "t", hit: "r")]
        for (length, learned) in [(2, 0), (3, 1), (32, 1), (33, 0)] as [(Int, UInt32)] {
            let typo = String(repeating: "r", count: length)
            XCTAssertEqual(try learnedKeySlips(SlipEvent(typo: typo, correction: "the", keyPairs: pairs)), learned,
                           "\(length)")
        }
    }

    func testPurgeClearsSlipsAndJournal() throws {
        var e = try engine()
        e.recordSlips([rhe]); e.beginLine()
        e.recordSlips([rhe])
        e.purgeLearned()
        e.beginLine()
        XCTAssertTrue(e.state.slips.isEmpty)
    }

    func testWordSlipBound() {
        var slips = LearnedSlips()
        for i in 0..<(LearnedSlips.maxWordSlipKeys + 1) {
            let event = SlipEvent(typo: "t\(i)", correction: "x", keyPairs: [])
            slips.promote([event]); slips.promote([event])
        }
        XCTAssertEqual(slips.wordSlips.count, LearnedSlips.maxWordSlipKeys)
        // All counts tie at 2: the UTF-8 greatest typo is evicted ("t999" > "t2000").
        XCTAssertNil(slips.wordSlips["t999"])
        XCTAssertNotNil(slips.wordSlips["t2000"])
    }
}

/// Learned slips in ranking (D9).
final class SlipRankingTests: XCTestCase {
    private func state(promoting events: [SlipEvent], times: Int) -> LearnedState {
        var s = LearnedState.empty
        for _ in 0..<times { s.slips.promote(events) }
        return s
    }

    func testStoredWordSlipBoostsItsCorrection() throws {
        let english = try WordDictionary(entries: [ScoredWord(text: "the", score: 255)], successors: [:])
        let learned = state(promoting: [SlipEvent(typo: "rhe", correction: "the", keyPairs: [])], times: 2)
        let e = PredictorEngine(learned: learned, english: english, commands: nil)
        let the = try XCTUnwrap(e.suggestions(line: "I think rhe", lineOptedOut: false).first { $0.text == "the" })
        XCTAssertEqual(the.score, 0.7 * (1 + log2(3) / log2(9)), accuracy: 1e-9)
        XCTAssertEqual(the.repair, .wholeWord)

        let plain = PredictorEngine(learned: .empty, english: english, commands: nil)
        XCTAssertEqual(plain.suggestions(line: "I think rhe", lineOptedOut: false).first { $0.text == "the" }?.score,
                       0.7, "control: no slip, plain fix")
    }

    func testNoSlipBoostForASecretValue() throws {
        let english = try WordDictionary(entries: [ScoredWord(text: "the", score: 255)], successors: [:])
        let learned = state(promoting: [SlipEvent(typo: "rhe", correction: "the", keyPairs: [])], times: 2)
        let e = PredictorEngine(learned: learned, english: english, commands: nil)
        for line in ["mysql --password rhe", "curl -H \"Authorization: Bearer rhe"] {
            XCTAssertEqual(e.suggestions(line: line, lineOptedOut: false).first { $0.text == "the" }?.score, 0.7, line)
        }
    }

    func testKeySlipReordersEqualFixes() throws {
        let english = try WordDictionary(entries: [ScoredWord(text: "cat", score: 100),
                                                   ScoredWord(text: "sat", score: 100)], successors: [:])
        let fixes = { (e: PredictorEngine) in
            e.suggestions(line: "xat", lineOptedOut: false).filter { $0.kind == .correction }
        }
        let plain = fixes(PredictorEngine(learned: .empty, english: english, commands: nil))
        XCTAssertEqual(plain.map(\.text), ["cat", "sat"], "tie: text order")

        // The typo differs from `xat`, so only the key slip (not a word slip) applies.
        let learned = state(promoting: [SlipEvent(typo: "xyz", correction: "sat", keyPairs: [pair("s", "x")])],
                            times: 16)
        let lifted = fixes(PredictorEngine(learned: learned, english: english, commands: nil))
        XCTAssertEqual(lifted.map(\.text).prefix(2), ["sat", "cat"])
        XCTAssertEqual(lifted.first?.score ?? 0, 0.7 * 125 / 255, accuracy: 1e-9)
    }
}

/// Slips persist in a sibling `slips.sealed` bound to the words file (D9).
final class LearnedSlipsStoreTests: XCTestCase {
    private var dir: URL!
    private let key = SymmetricKey(size: .bits256)
    private var slipsURL: URL { dir.appendingPathComponent("slips.sealed") }
    private var sealedURL: URL { dir.appendingPathComponent("learned.sealed") }

    override func setUpWithError() throws {
        dir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("slipsstore-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }

    private func store() -> LearnedStore { LearnedStore(directory: dir, key: key) }
    private func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

    private func withSlips(_ word: String = "kept") -> LearnedState {
        var s = LearnedState.empty
        s.unigram.record(word, count: 3)
        let event = SlipEvent(typo: "rhe", correction: "the", keyPairs: [KeyPair(intended: "t", hit: "r")])
        s.slips.promote([event]); s.slips.promote([event])
        return s
    }

    private func loaded() throws -> LearnedState {
        guard case .found(let s) = store().load() else { throw XCTSkip("not found") }
        return s
    }

    func testRoundTrip() throws {
        let saved = withSlips()
        try store().save(saved)
        XCTAssertTrue(exists(slipsURL))
        let s = try loaded()
        XCTAssertEqual(s.slips.wordSlips, ["rhe": ["the": 2]])
        XCTAssertEqual(s.slips.count(intended: "t", hit: "r"), 2)
        XCTAssertEqual(s.unigram, saved.unigram)
    }

    func testWordsFileKeepsVersion2AndLoadsWithoutSibling() throws {
        try store().save(withSlips())
        let data = try Data(contentsOf: sealedURL)
        let plain = [UInt8](try AES.GCM.open(try AES.GCM.SealedBox(combined: data), using: key))
        XCTAssertEqual(Array(plain[0..<5]), [0x47, 0x4c, 0x46, 0x44, 2], "GLFD v2, unchanged")
        try FileManager.default.removeItem(at: slipsURL)
        let s = try loaded()
        XCTAssertTrue(s.slips.isEmpty)
        XCTAssertTrue(s.unigram.containsLiteral("kept"))
    }

    func testSiblingBoundToOtherWordsIsDiscarded() throws {
        try store().save(withSlips())
        let sibling = try Data(contentsOf: slipsURL)
        var other = LearnedState.empty
        other.unigram.record("newer", count: 3)
        try store().save(other)   // an older build rewriting the words file
        XCTAssertFalse(exists(slipsURL), "no slips, no sibling")
        try sibling.write(to: slipsURL)
        let s = try loaded()
        XCTAssertTrue(s.slips.isEmpty)
        XCTAssertTrue(s.unigram.containsLiteral("newer"))
        XCTAssertFalse(exists(slipsURL), "stale sibling deleted")
    }

    func testTruncatedSiblingIsDiscarded() throws {
        try store().save(withSlips())
        let sibling = try Data(contentsOf: slipsURL)
        try sibling.prefix(sibling.count - 1).write(to: slipsURL)
        let s = try loaded()
        XCTAssertTrue(s.slips.isEmpty)
        XCTAssertTrue(s.unigram.containsLiteral("kept"))
    }

    func testSiblingWithoutWordsFileIsAbsentAndDeleted() throws {
        try store().save(withSlips())
        try FileManager.default.removeItem(at: sealedURL)
        XCTAssertEqual(store().load(), .absent)
        XCTAssertFalse(exists(slipsURL))
    }

    func testDeleteRemovesBoth() throws {
        try store().save(withSlips())
        try store().delete()
        XCTAssertFalse(exists(sealedURL))
        XCTAssertFalse(exists(slipsURL))
    }
}
