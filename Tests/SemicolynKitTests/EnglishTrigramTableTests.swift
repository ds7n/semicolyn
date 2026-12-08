// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import SemicolynKit

final class EnglishTrigramTableTests: XCTestCase {
    // MARK: - Fixtures

    private func word(_ text: String, _ score: UInt8) -> ScoredWord { ScoredWord(text: text, score: score) }

    private func sampleTable() throws -> EnglishTrigramTable {
        try EnglishTrigramTable(successors: [
            TrigramPair("of", "the"): [word("other", 200), word("end", 255), word("first", 200)],
            TrigramPair("thank", "you"): [word("so", 10), word("for", 255)],
        ])
    }

    private func le32(_ v: Int) -> [UInt8] {
        [UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8((v >> 24) & 0xFF)]
    }

    /// Hand-assembled GTRI blob, so each structural violation is one explicit field.
    private func blob(
        magic: [UInt8] = [0x47, 0x54, 0x52, 0x49], version: UInt8 = 1, wordCount: Int? = nil,
        words: [[UInt8]], pairCount: Int? = nil, pairs: [(first: Int, second: Int, count: Int?, succ: [(Int, UInt8)])]
    ) -> [UInt8] {
        var out = magic + [version] + le32(wordCount ?? words.count)
        for w in words { out += [UInt8(w.count)] + w }
        out += le32(pairCount ?? pairs.count)
        for p in pairs {
            out += le32(p.first) + le32(p.second) + [UInt8(p.count ?? p.succ.count)]
            for (idx, score) in p.succ { out += le32(idx) + [score] }
        }
        return out
    }

    private let abc: [[UInt8]] = [[0x61], [0x62], [0x63], [0x64]]  // a b c d

    private func validBlob() -> [UInt8] {
        blob(words: abc, pairs: [(0, 1, nil, [(2, 255), (3, 7)])])
    }

    // MARK: - Lookup

    func testExactLookupAndOrdering() throws {
        let table = try sampleTable()
        XCTAssertEqual(table.successors(of: "of", "the", limit: 10), [
            word("end", 255), word("first", 200), word("other", 200),
        ])
        XCTAssertEqual(table.successors(of: "thank", "you", limit: 10), [word("for", 255), word("so", 10)])
        XCTAssertEqual(table.pairCount, 2)
        XCTAssertEqual(table.wordCount, 9)  // end first for of other so thank the you
    }

    func testLookupFoldsCaseOfBothKeys() throws {
        let table = try sampleTable()
        let expected = [word("for", 255), word("so", 10)]
        XCTAssertEqual(table.successors(of: "Thank", "YOU", limit: 5), expected)
        XCTAssertEqual(table.successors(of: "THANK", "you", limit: 5), expected)
    }

    func testUnknownPairsReturnEmpty() throws {
        let table = try sampleTable()
        XCTAssertEqual(table.successors(of: "zzz", "the", limit: 5), [])
        XCTAssertEqual(table.successors(of: "of", "zzz", limit: 5), [])
        // Both words exist in the table but the pair does not, and order matters.
        XCTAssertEqual(table.successors(of: "the", "of", limit: 5), [])
        XCTAssertEqual(table.successors(of: "you", "thank", limit: 5), [])
        XCTAssertEqual(table.successors(of: "", "", limit: 5), [])
    }

    func testLimitBoundaries() throws {
        let table = try sampleTable()
        let all = [word("end", 255), word("first", 200), word("other", 200)]
        XCTAssertEqual(table.successors(of: "of", "the", limit: -1), [])
        XCTAssertEqual(table.successors(of: "of", "the", limit: 0), [])
        XCTAssertEqual(table.successors(of: "of", "the", limit: 1), [all[0]])
        XCTAssertEqual(table.successors(of: "of", "the", limit: 2), Array(all[0..<2]))
        XCTAssertEqual(table.successors(of: "of", "the", limit: 3), all)
        XCTAssertEqual(table.successors(of: "of", "the", limit: 4), all)
        XCTAssertEqual(table.successors(of: "of", "the", limit: Int.max), all)
    }

    func testEightSuccessorsKeepsAllAtLimitEightAndNine() throws {
        let list = (0..<8).map { word("w\($0)", UInt8(250 - $0)) }
        let table = try EnglishTrigramTable(successors: [TrigramPair("a", "b"): list.reversed()])
        XCTAssertEqual(table.successors(of: "a", "b", limit: 8), list)
        XCTAssertEqual(table.successors(of: "a", "b", limit: 9), list)
        XCTAssertEqual(table.successors(of: "a", "b", limit: 7), Array(list.prefix(7)))
    }

    // MARK: - Construction errors

    func testConstructionRejectsInvalidInput() {
        func error(_ s: [TrigramPair: [ScoredWord]]) -> EnglishTrigramTableError? {
            do { _ = try EnglishTrigramTable(successors: s); return nil } catch { return error as? EnglishTrigramTableError }
        }
        XCTAssertEqual(error([TrigramPair("Of", "the"): [word("a", 1)]]), .notFolded("Of"))
        XCTAssertEqual(error([TrigramPair("of", "the"): [word("End", 1)]]), .notFolded("End"))
        XCTAssertEqual(error([TrigramPair("", "the"): [word("a", 1)]]), .emptyWord)
        XCTAssertEqual(error([TrigramPair("of", "the"): [word("a", 0)]]), .zeroScore("a"))
        XCTAssertEqual(error([TrigramPair("of", "the"): []]), .emptySuccessors(first: "of", second: "the"))
        XCTAssertEqual(error([TrigramPair("of", "the"): [word("a", 1), word("a", 2)]]),
                       .duplicateSuccessor(first: "of", second: "the", word: "a"))
        let long = String(repeating: "x", count: 256)
        XCTAssertEqual(error([TrigramPair("of", long): [word("a", 1)]]), .wordTooLong(long))
        let many = (0..<256).map { word("w\($0)", 1) }
        XCTAssertEqual(error([TrigramPair("of", "the"): many]), .tooManySuccessors(first: "of", second: "the"))
        XCTAssertNil(error([TrigramPair("of", "the"): Array(many.prefix(255)), TrigramPair("a", "b"): [word("c", 255)]]))
    }

    // MARK: - Serialization

    func testGoldenBytes() throws {
        let table = try EnglishTrigramTable(successors: [TrigramPair("a", "b"): [word("c", 255)]])
        var expected: [UInt8] = [0x47, 0x54, 0x52, 0x49, 0x01]  // GTRI v1
        expected += [3, 0, 0, 0]  // three words
        expected += [1, 0x61, 1, 0x62, 1, 0x63]  // a b c
        expected += [1, 0, 0, 0]  // one pair
        expected += [0, 0, 0, 0, 1, 0, 0, 0, 1]  // first a, second b, one successor
        expected += [2, 0, 0, 0, 0xFF]  // c:255
        XCTAssertEqual(table.serialize(), expected)
    }

    func testRoundTripPreservesEveryLookup() throws {
        let table = try sampleTable()
        let bytes = table.serialize()
        let decoded = try XCTUnwrap(EnglishTrigramTable(deserializing: bytes))
        XCTAssertEqual(decoded.pairCount, 2)
        XCTAssertEqual(decoded.wordCount, table.wordCount)
        for (a, b) in [("of", "the"), ("thank", "you"), ("the", "of"), ("x", "y")] {
            XCTAssertEqual(decoded.successors(of: a, b, limit: 10), table.successors(of: a, b, limit: 10))
        }
        XCTAssertEqual(decoded.successors(of: "of", "the", limit: 10).first, word("end", 255))
        XCTAssertEqual(decoded.serialize(), bytes)
    }

    func testEmptyTableRoundTrips() throws {
        let table = try EnglishTrigramTable(successors: [:])
        let bytes = table.serialize()
        XCTAssertEqual(bytes, [0x47, 0x54, 0x52, 0x49, 0x01, 0, 0, 0, 0, 0, 0, 0, 0])
        XCTAssertEqual(EnglishTrigramTable(deserializing: bytes)?.pairCount, 0)
    }

    // MARK: - Fail-closed decoding

    func testValidHandBuiltBlobDecodes() throws {
        let table = try XCTUnwrap(EnglishTrigramTable(deserializing: validBlob()))
        XCTAssertEqual(table.successors(of: "a", "b", limit: 5), [word("c", 255), word("d", 7)])
    }

    func testWrongMagicRejected() {
        var bytes = validBlob()
        bytes[0] = 0x58
        XCTAssertNil(EnglishTrigramTable(deserializing: bytes))
        XCTAssertNil(EnglishTrigramTable(deserializing: blob(magic: [0x47, 0x44, 0x49, 0x43], words: abc,
                                                              pairs: [(0, 1, nil, [(2, 255)])])))
    }

    func testWrongVersionRejected() {
        XCTAssertNil(EnglishTrigramTable(deserializing: blob(version: 0, words: abc, pairs: [(0, 1, nil, [(2, 255)])])))
        XCTAssertNil(EnglishTrigramTable(deserializing: blob(version: 2, words: abc, pairs: [(0, 1, nil, [(2, 255)])])))
    }

    func testEveryTruncationRejected() {
        let bytes = validBlob()
        for length in 0..<bytes.count {
            XCTAssertNil(EnglishTrigramTable(deserializing: Array(bytes[0..<length])), "prefix \(length)")
        }
    }

    func testTrailingBytesRejected() {
        XCTAssertNil(EnglishTrigramTable(deserializing: validBlob() + [0]))
    }

    func testBadCountsRejected() {
        // Word count larger than the words present.
        XCTAssertNil(EnglishTrigramTable(deserializing: blob(wordCount: 5, words: abc, pairs: [])))
        XCTAssertNil(EnglishTrigramTable(deserializing: blob(wordCount: Int(UInt32.max), words: abc, pairs: [])))
        // Pair count larger than the pairs present, and smaller (leaves trailing bytes).
        XCTAssertNil(EnglishTrigramTable(deserializing: blob(words: abc, pairCount: 2, pairs: [(0, 1, nil, [(2, 255)])])))
        XCTAssertNil(EnglishTrigramTable(deserializing: blob(words: abc, pairCount: 0, pairs: [(0, 1, nil, [(2, 255)])])))
        // Successor count larger than the entries present.
        XCTAssertNil(EnglishTrigramTable(deserializing: blob(words: abc, pairs: [(0, 1, 3, [(2, 255)])])))
        // Zero successors.
        XCTAssertNil(EnglishTrigramTable(deserializing: blob(words: abc, pairs: [(0, 1, 0, [])])))
    }

    func testScoreOutOfRangeRejected() {
        XCTAssertNil(EnglishTrigramTable(deserializing: blob(words: abc, pairs: [(0, 1, nil, [(2, 0)])])))
        XCTAssertNotNil(EnglishTrigramTable(deserializing: blob(words: abc, pairs: [(0, 1, nil, [(2, 1)])])))
    }

    func testIndexOutOfRangeRejected() {
        XCTAssertNil(EnglishTrigramTable(deserializing: blob(words: abc, pairs: [(4, 1, nil, [(2, 255)])])))
        XCTAssertNil(EnglishTrigramTable(deserializing: blob(words: abc, pairs: [(0, 4, nil, [(2, 255)])])))
        XCTAssertNil(EnglishTrigramTable(deserializing: blob(words: abc, pairs: [(0, 1, nil, [(4, 255)])])))
    }

    func testWordTableViolationsRejected() {
        let pair = [(first: 0, second: 1, count: nil as Int?, succ: [(2, UInt8(255))])]
        // Unsorted, duplicate, empty and non-folded words.
        XCTAssertNil(EnglishTrigramTable(deserializing: blob(words: [[0x62], [0x61], [0x63]], pairs: pair)))
        XCTAssertNil(EnglishTrigramTable(deserializing: blob(words: [[0x61], [0x61], [0x63]], pairs: pair)))
        XCTAssertNil(EnglishTrigramTable(deserializing: blob(words: [[], [0x61], [0x63]], pairs: pair)))
        XCTAssertNil(EnglishTrigramTable(deserializing: blob(words: [[0x41], [0x62], [0x63]], pairs: pair)))
        // Invalid UTF-8.
        XCTAssertNil(EnglishTrigramTable(deserializing: blob(words: [[0x61], [0xFF], [0xFF, 0xFF]], pairs: [])))
    }

    func testPairAndSuccessorOrderViolationsRejected() {
        // Pairs out of order and duplicated.
        XCTAssertNil(EnglishTrigramTable(deserializing: blob(words: abc, pairs: [
            (1, 0, nil, [(2, 9)]), (0, 1, nil, [(2, 9)]),
        ])))
        XCTAssertNil(EnglishTrigramTable(deserializing: blob(words: abc, pairs: [
            (0, 1, nil, [(2, 9)]), (0, 1, nil, [(3, 9)]),
        ])))
        // Successors out of score order, out of text order on ties, and duplicated.
        XCTAssertNil(EnglishTrigramTable(deserializing: blob(words: abc, pairs: [(0, 1, nil, [(2, 5), (3, 9)])])))
        XCTAssertNil(EnglishTrigramTable(deserializing: blob(words: abc, pairs: [(0, 1, nil, [(3, 9), (2, 9)])])))
        XCTAssertNil(EnglishTrigramTable(deserializing: blob(words: abc, pairs: [(0, 1, nil, [(2, 9), (2, 9)])])))
        // The same lists in the correct order decode.
        XCTAssertNotNil(EnglishTrigramTable(deserializing: blob(words: abc, pairs: [
            (0, 1, nil, [(2, 9), (3, 9)]), (1, 0, nil, [(2, 9)]),
        ])))
    }
}
