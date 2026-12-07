// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import SemicolynKit

/// The shipped trigram table adapted for the ranker: folded successors are shown in
/// the English dictionary's stored (display) form.
final class EnglishTrigramSuccessorsTests: XCTestCase {
    private func word(_ text: String, _ score: UInt8) -> ScoredWord { ScoredWord(text: text, score: score) }

    private func table() throws -> EnglishTrigramTable {
        try EnglishTrigramTable(successors: [
            TrigramPair("see", "you"): [word("monday", 255), word("soon", 200), word("zzqx", 9)],
        ])
    }

    private func dictionary() throws -> WordDictionary {
        try WordDictionary(entries: [word("Monday", 180), word("monday", 20), word("see", 250),
                                     word("soon", 150), word("you", 255)],
                           successors: [:])
    }

    func testSuccessorsUseTheDictionaryDisplayForm() throws {
        let source = EnglishTrigramSuccessors(table: try table(), english: try dictionary())
        XCTAssertEqual(source.successors(of: "see", "you", limit: 8),
                       [word("Monday", 255), word("soon", 200), word("zzqx", 9)])
    }

    func testUnknownToTheDictionaryKeepsFoldedText() throws {
        let source = EnglishTrigramSuccessors(table: try table(), english: try dictionary())
        XCTAssertEqual(source.successors(of: "see", "you", limit: 8).last, word("zzqx", 9))
    }

    func testWithoutDictionaryTextIsUnchanged() throws {
        let source = EnglishTrigramSuccessors(table: try table(), english: nil)
        XCTAssertEqual(source.successors(of: "see", "you", limit: 1), [word("monday", 255)])
    }

    func testLimitAndUnknownPairPassThrough() throws {
        let source = EnglishTrigramSuccessors(table: try table(), english: try dictionary())
        XCTAssertEqual(source.successors(of: "see", "you", limit: 0), [])
        XCTAssertEqual(source.successors(of: "see", "me", limit: 8), [])
    }

    func testEngineOffersTheTrigramSuccessorInDisplayForm() throws {
        let dict = try dictionary()
        let withTable = PredictorEngine(learned: .empty, english: dict, commands: nil,
                                        englishTrigrams: EnglishTrigramSuccessors(table: try table(), english: dict))
        let texts = withTable.suggestions(line: "see you ", lineOptedOut: false).map(\.text)
        XCTAssertEqual(texts.first, "Monday")
        // Control: without the table nothing follows "see you" in this dictionary.
        let without = PredictorEngine(learned: .empty, english: dict, commands: nil)
        XCTAssertFalse(without.suggestions(line: "see you ", lineOptedOut: false).map(\.text).contains("Monday"))
    }
}
