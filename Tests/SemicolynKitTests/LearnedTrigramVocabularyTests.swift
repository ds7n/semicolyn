// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import SemicolynKit

/// LearnedTrigramVocabulary, Core tier (serialization and pruning: Critical). The
/// pair-keyed counterpart of ``LearnedBigramVocabularyTests``.
final class LearnedTrigramVocabularyTests: XCTestCase {
    private func count(_ store: LearnedTrigramVocabulary, _ first: String, _ second: String,
                       next: String) -> UInt32? {
        store.candidates(after: first, second, prefix: next).first { $0.token == next }?.count
    }

    // MARK: record / query

    func testRecordAndAccumulate() {
        var s = LearnedTrigramVocabulary()
        s.record(first: "git", second: "checkout", next: "main", count: 2)
        s.record(first: "git", second: "checkout", next: "main", count: 3)
        XCTAssertEqual(count(s, "git", "checkout", next: "main"), 5)
        XCTAssertEqual(s.literalCount, 1)
    }

    func testSuccessorsAreSpecificToTheWholePair() {
        var s = LearnedTrigramVocabulary()
        s.record(first: "git", second: "checkout", next: "main", count: 4)
        s.record(first: "git", second: "checkout", next: "dev", count: 1)
        s.record(first: "git", second: "switch", next: "feature", count: 9)   // other second word
        s.record(first: "svn", second: "checkout", next: "trunk", count: 9)   // other first word
        XCTAssertEqual(s.candidates(after: "git", "checkout"),
                       [TokenCount(token: "dev", count: 1), TokenCount(token: "main", count: 4)])
        XCTAssertEqual(s.candidates(after: "svn", "checkout"), [TokenCount(token: "trunk", count: 9)])
    }

    func testNoBleedAcrossSharedPrefixPairs() {
        // `git` + `check` must not see the successors of `git` + `checkout`.
        var s = LearnedTrigramVocabulary()
        s.record(first: "git", second: "checkout", next: "main", count: 4)
        s.record(first: "git", second: "check", next: "ref", count: 2)
        XCTAssertEqual(s.candidates(after: "git", "check"), [TokenCount(token: "ref", count: 2)])
        XCTAssertEqual(s.candidates(after: "gi", "tcheck"), [])
    }

    func testPrefixNarrowsSuccessors() {
        var s = LearnedTrigramVocabulary()
        s.record(first: "a", second: "b", next: "alpha")
        s.record(first: "a", second: "b", next: "beta")
        XCTAssertEqual(s.candidates(after: "a", "b", prefix: "al"), [TokenCount(token: "alpha", count: 1)])
    }

    func testGuardsRejectUnrecordableTriples() {
        var s = LearnedTrigramVocabulary()
        s.record(first: "", second: "b", next: "c", count: 5)
        s.record(first: "a", second: "", next: "c", count: 5)
        s.record(first: "a", second: "b", next: "", count: 5)
        s.record(first: "a", second: "b", next: "c", count: 0)
        s.record(first: "a\u{1F}x", second: "b", next: "c", count: 5)
        s.record(first: "a", second: "b\u{1F}x", next: "c", count: 5)
        s.record(first: "a", second: "b", next: "c\u{1F}x", count: 5)
        XCTAssertEqual(s.literalCount, 0)
        XCTAssertEqual(s.candidates(after: "a", "b"), [])
    }

    func testSeparatorInQueryWordsCannotAliasAnotherKey() {
        // A forged pair `a US b` + `c` must not reach the key of the triple (a, b, c).
        var s = LearnedTrigramVocabulary()
        s.record(first: "a", second: "b", next: "c", count: 3)
        XCTAssertEqual(s.candidates(after: "a\u{1F}b", "c"), [])
        XCTAssertEqual(s.candidates(after: "", "b"), [])
    }

    func testCountOnlyTripleNeverSurfaces() {
        var s = LearnedTrigramVocabulary()
        s.record(first: "a", second: "b", next: "c", count: 7, storeLiteral: false)
        XCTAssertEqual(s.literalCount, 0)
        XCTAssertEqual(s.candidates(after: "a", "b"), [])
    }

    // MARK: fade / prune / cap

    func testScaleAndPruneDropsFadedLiteral() {
        var s = LearnedTrigramVocabulary()
        s.record(first: "a", second: "b", next: "once", count: 1)
        s.record(first: "a", second: "b", next: "often", count: 8)
        s.scale(by: 0.05)           // once -> 0.05, often -> 0.4
        XCTAssertEqual(s.pruneLiterals(below: 0.1), 1)
        XCTAssertEqual(s.candidates(after: "a", "b"), [TokenCount(token: "often", count: 1)])
    }

    func testCapRemovesLowestEstimatesToTarget() {
        var s = LearnedTrigramVocabulary()
        for (i, c) in [1, 2, 3, 4].enumerated() {
            s.record(first: "a", second: "b", next: "w\(i)", count: UInt32(c))
        }
        XCTAssertEqual(s.capLiterals(max: 4, target: 2), 0, "at the cap nothing is removed")
        s.record(first: "a", second: "b", next: "w4", count: 5)
        XCTAssertEqual(s.capLiterals(max: 4, target: 2), 3)
        XCTAssertEqual(s.candidates(after: "a", "b").map(\.token), ["w3", "w4"])
    }

    // MARK: serialization

    func testRoundTrip() throws {
        var s = LearnedTrigramVocabulary()
        s.record(first: "git", second: "checkout", next: "main", count: 3)
        s.scale(by: 0.5)
        let loaded = try XCTUnwrap(LearnedTrigramVocabulary(deserializing: s.serialize()))
        XCTAssertEqual(loaded, s)
        XCTAssertEqual(loaded.candidates(after: "git", "checkout"), [TokenCount(token: "main", count: 2)])
    }

    func testDistinctMagicRejectsOtherStores() {
        let bigram = LearnedBigramVocabulary().serialize()
        let unigram = LearnedVocabulary().serialize()
        XCTAssertNil(LearnedTrigramVocabulary(deserializing: bigram))
        XCTAssertNil(LearnedTrigramVocabulary(deserializing: unigram))
        XCTAssertNil(LearnedBigramVocabulary(deserializing: LearnedTrigramVocabulary().serialize()))
    }

    func testMalformedBlobsFailClosed() {
        let good = LearnedTrigramVocabulary().serialize()
        XCTAssertNil(LearnedTrigramVocabulary(deserializing: []))
        XCTAssertNil(LearnedTrigramVocabulary(deserializing: Array(good.prefix(4))))
        var badVersion = good
        badVersion[4] = 9
        XCTAssertNil(LearnedTrigramVocabulary(deserializing: badVersion))
        XCTAssertNil(LearnedTrigramVocabulary(deserializing: good + [0]), "trailing slack")
        XCTAssertNil(LearnedTrigramVocabulary(deserializing: Array(good.dropLast())), "truncated")
        XCTAssertNil(LearnedTrigramVocabulary(deserializing: good, depth: 4, width: 1 << 14),
                     "wrong sketch dimensions")
    }
}
