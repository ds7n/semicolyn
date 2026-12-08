// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import XCTest
import SemicolynKit
@testable import SeedKit

final class TrigramBuilderTests: XCTestCase {
    private let vocab = ["a", "b", "c", "d", "e", "end", "first", "of", "other", "the", "bad"]

    private func accumulator(blocklist: Set<String> = []) -> TrigramAccumulator {
        TrigramAccumulator(vocabulary: vocab, blocklist: blocklist)
    }

    private func word(_ text: String, _ score: UInt8) -> ScoredWord { ScoredWord(text: text, score: score) }

    func testCaseVariantsSumIntoOneTriple() {
        var acc = accumulator()
        acc.add(tokens: ["Of", "The", "End"], count: 10)
        acc.add(tokens: ["of", "the", "end"], count: 5)
        acc.add(tokens: ["of", "the", "first"], count: 3)
        XCTAssertEqual(acc.tripleCount, 2)
        XCTAssertEqual(acc.admitted, 3)
        // end = 15 -> 255, first = 3 -> 1 + round(254 * 3 / 15) = 1 + round(50.8) = 52
        XCTAssertEqual(acc.successors(config: TrigramBuildConfig())[TrigramPair("of", "the")],
                       [word("end", 255), word("first", 52)])
    }

    func testVocabularyFilterRejectsOutOfVocabularyAndWrongArity() {
        var acc = accumulator()
        acc.add(tokens: ["of", "the", "zzz"], count: 9)
        acc.add(tokens: ["zzz", "the", "end"], count: 9)
        acc.add(tokens: ["of", "zzz", "end"], count: 9)
        acc.add(tokens: ["of", "the"], count: 9)
        acc.add(tokens: ["of", "the", "end", "a"], count: 9)
        acc.add(tokens: ["of", "the", "end"], count: 0)
        XCTAssertEqual(acc.rejected, 6)
        XCTAssertEqual(acc.admitted, 0)
        XCTAssertEqual(acc.successors(config: TrigramBuildConfig()), [:])
        acc.add(tokens: ["of", "the", "end"], count: 4)
        XCTAssertEqual(acc.successors(config: TrigramBuildConfig()), [TrigramPair("of", "the"): [word("end", 255)]])
    }

    func testBlocklistRemovesEveryPosition() {
        var acc = accumulator(blocklist: ["bad"])
        acc.add(tokens: ["bad", "the", "end"], count: 9)
        acc.add(tokens: ["of", "Bad", "end"], count: 9)
        acc.add(tokens: ["of", "the", "BAD"], count: 9)
        acc.add(tokens: ["of", "the", "end"], count: 2)
        XCTAssertEqual(acc.rejected, 3)
        XCTAssertEqual(acc.successors(config: TrigramBuildConfig()), [TrigramPair("of", "the"): [word("end", 255)]])
    }

    func testYearFilterThroughStreamFilterAndAccumulator() {
        // Raw Google Books lines: only years >= 1990 count; 5 + 7 + 3 survives, 1985's 100 does not.
        let raw = """
            of the end\t1985,100,5\t1990,7,1\t2000,3,1
            of the first\t1985,100,5\t1989,50,2
            of the other\t1990,4,1\t2001,6,1

            """
        var filter = NgramStreamFilter(minYear: 1990, minCount: 1, vocab: Set(vocab))
        var out: [UInt8] = []
        filter.feed(Array(raw.utf8), into: &out)
        filter.finish(into: &out)
        let text = String(decoding: out, as: UTF8.self)
        XCTAssertEqual(text, "of the end\t10\nof the other\t10\n")

        var acc = accumulator()
        for line in text.split(separator: "\n") {
            let parts = line.split(separator: "\t")
            acc.add(tokens: parts[0].split(separator: " ").map(String.init), count: UInt64(parts[1])!)
        }
        XCTAssertEqual(acc.successors(config: TrigramBuildConfig())[TrigramPair("of", "the")],
                       [word("end", 255), word("other", 255)])
    }

    func testTopPairsCutBreaksTiesByPairBytes() {
        var acc = accumulator()
        acc.add(tokens: ["b", "a", "c"], count: 100)  // total 100
        acc.add(tokens: ["a", "b", "c"], count: 100)  // total 100 (tie, sorts first)
        acc.add(tokens: ["c", "a", "b"], count: 60)
        acc.add(tokens: ["c", "a", "d"], count: 60)  // pair (c, a) total 120, the largest
        acc.add(tokens: ["d", "a", "b"], count: 1)  // total 1
        var config = TrigramBuildConfig()
        config.maxPairs = 3
        XCTAssertEqual(Set(acc.successors(config: config).keys),
                       [TrigramPair("c", "a"), TrigramPair("a", "b"), TrigramPair("b", "a")])
        config.maxPairs = 2
        XCTAssertEqual(Set(acc.successors(config: config).keys), [TrigramPair("c", "a"), TrigramPair("a", "b")])
        config.maxPairs = 1
        XCTAssertEqual(Set(acc.successors(config: config).keys), [TrigramPair("c", "a")])
        config.maxPairs = 0
        XCTAssertEqual(acc.successors(config: config), [:])
        config.maxPairs = 100
        XCTAssertEqual(acc.successors(config: config).count, 4)
    }

    func testTopSuccessorsCutAndScoreQuantization() {
        var acc = accumulator()
        acc.add(tokens: ["a", "b", "c"], count: 1000)
        acc.add(tokens: ["a", "b", "e"], count: 500)
        acc.add(tokens: ["a", "b", "d"], count: 500)  // ties with e; text order d < e
        acc.add(tokens: ["a", "b", "end"], count: 1)
        var config = TrigramBuildConfig()
        config.successorsPerPair = 3
        // 500 -> 1 + round(127) = 128
        XCTAssertEqual(acc.successors(config: config)[TrigramPair("a", "b")],
                       [word("c", 255), word("d", 128), word("e", 128)])
        config.successorsPerPair = 4
        // 1 -> 1 + round(0.254) = 1
        XCTAssertEqual(acc.successors(config: config)[TrigramPair("a", "b")],
                       [word("c", 255), word("d", 128), word("e", 128), word("end", 1)])
        config.successorsPerPair = 1
        XCTAssertEqual(acc.successors(config: config)[TrigramPair("a", "b")], [word("c", 255)])
    }

    func testBuiltSuccessorsFeedTableAndSurviveRoundTrip() throws {
        var acc = accumulator()
        acc.add(tokens: ["of", "the", "end"], count: 40)
        acc.add(tokens: ["of", "the", "first"], count: 20)
        acc.add(tokens: ["a", "b", "c"], count: 5)
        let table = try EnglishTrigramTable(successors: acc.successors(config: TrigramBuildConfig()))
        let decoded = try XCTUnwrap(EnglishTrigramTable(deserializing: table.serialize()))
        XCTAssertEqual(decoded.successors(of: "of", "the", limit: 8), [word("end", 255), word("first", 128)])
        XCTAssertEqual(decoded.successors(of: "a", "b", limit: 8), [word("c", 255)])
        XCTAssertEqual(decoded.pairCount, 2)
    }
}
