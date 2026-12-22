// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import SemicolynKit

/// The shipped dictionaries, loaded once per test process.
private enum Shipped {
    static let english: WordDictionary? = {
        guard let bytes = try? ShippedPredictorFixture.bytes("english_v2.bin") else { return nil }
        return WordDictionary(deserializing: bytes)
    }()
    static let commands: CommandTree? = {
        guard let bytes = try? ShippedPredictorFixture.bytes("commands_v2.bin") else { return nil }
        return CommandTree(deserializing: bytes)
    }()

    static func sources(learned literals: [String] = []) throws -> RankingSources {
        var state = LearnedState.empty
        for word in literals { state.unigram.record(word, count: 2) }
        return RankingSources(english: try XCTUnwrap(english), englishTrigrams: nil, commands: try XCTUnwrap(commands),
                              learned: state, screen: OutputHarvest(), filter: TokenFilter(),
                              weights: RankingWeights())
    }

    static func engine() throws -> PredictorEngine {
        PredictorEngine(learned: .empty, english: try XCTUnwrap(english), commands: try XCTUnwrap(commands))
    }
}

/// Don't learn typos (D3, D3a).
final class TypoLearningTests: XCTestCase {
    func testLooksLikeTypo() throws {
        let s = try Shipped.sources()
        for typo in ["teh", "rhe", "sunflowr"] { XCTAssertTrue(looksLikeTypo(typo, sources: s), typo) }
        XCTAssertFalse(looksLikeTypo("the", sources: s), ".word")
        for weak in ["kube", "adt", "gti"] { XCTAssertFalse(looksLikeTypo(weak, sources: s), "\(weak): .weak (D3a)") }
        XCTAssertFalse(looksLikeTypo("kubectl", sources: s), "known tool")
        XCTAssertFalse(looksLikeTypo("tye", sources: s), "known tool, although `I think tye` reads `the`")
        for shaped in ["teh2", "te-h", "a.b"] { XCTAssertFalse(looksLikeTypo(shaped, sources: s), shaped) }
    }

    func testLearnedLiteralIsNeverATypo() throws {
        let s = try Shipped.sources(learned: ["teh", "rhe"])
        XCTAssertFalse(looksLikeTypo("teh", sources: s))
        XCTAssertFalse(looksLikeTypo("rhe", sources: s))
    }

    private func unigramCount(_ e: PredictorEngine, _ word: String) -> UInt32 {
        e.state.unigram.learnedSource().candidates(forPrefix: word).first { $0.token == word }?.count ?? 0
    }

    private func line(_ e: inout PredictorEngine, _ tokens: [String], accepted: Set<String> = []) {
        e.beginLine()
        var previous: String?
        var previous2: String?
        for token in tokens {
            e.record(token, after: previous, secondPrevious: previous2, accepted: accepted.contains(token))
            previous2 = previous
            previous = token
        }
    }

    func testTypoIsNotLearnedButATappedOneIs() throws {
        var e = try Shipped.engine()
        for _ in 0..<4 { line(&e, ["teh"]) }
        XCTAssertFalse(e.state.unigram.containsLiteral("teh"), "typed typo never graduates")
        line(&e, ["rhe"], accepted: ["rhe"])
        XCTAssertTrue(e.state.unigram.containsLiteral("rhe"), "a tapped chip is never a typo")
    }

    func testTokenAfterATypoGetsNoContextAndNoStartOfLineCredit() throws {
        var e = try Shipped.engine()
        for _ in 0..<3 { line(&e, ["teh", "bug"]) }
        XCTAssertFalse(e.state.unigram.containsLiteral("bug"), "one context only (the break), no start-of-line credit")
        XCTAssertEqual(e.state.bigram.candidates(after: "teh"), [])

        var bare = try Shipped.engine()
        for _ in 0..<2 { line(&bare, ["bug"]) }
        XCTAssertTrue(bare.state.unigram.containsLiteral("bug"), "control: start of line twice graduates")
    }

    func testTheBreakCountsAsOneDistinctContext() throws {
        var e = try Shipped.engine()
        line(&e, ["fix", "bug"])
        line(&e, ["teh", "bug"])
        XCTAssertTrue(e.state.unigram.containsLiteral("bug"), "contexts `fix` and the break")
        XCTAssertEqual(e.state.bigram.candidates(after: "fix").map(\.token), ["bug"])
        XCTAssertEqual(e.state.bigram.candidates(after: "teh"), [])
        XCTAssertEqual(e.state.bigram.candidates(after: "\u{1}"), [], "the break sentinel is never stored")
    }

    func testGraduatedTokenAfterATypoCountsWithoutABigram() throws {
        var e = try Shipped.engine()
        for _ in 0..<2 { line(&e, ["bug"]) }
        let before = unigramCount(e, "bug")
        XCTAssertGreaterThan(before, 0)
        line(&e, ["teh", "bug"])
        XCTAssertEqual(unigramCount(e, "bug"), before + 1)
        XCTAssertEqual(e.state.bigram.candidates(after: "teh"), [])
    }

    func testTypoBreaksTheTrigramChain() throws {
        var e = try Shipped.engine()
        for _ in 0..<3 { line(&e, ["teh", "big", "bug"], accepted: ["big", "bug"]) }
        XCTAssertEqual(e.state.trigram.candidates(after: "teh", "big"), [])
        XCTAssertEqual(e.state.trigram.candidates(after: "\u{1}", "big"), [])
        XCTAssertEqual(e.state.bigram.candidates(after: "big").map(\.token), ["bug"], "the bigram after it stays")
    }
}
