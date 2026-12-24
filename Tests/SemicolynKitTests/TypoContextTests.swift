// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import SemicolynKit

/// The shipped dictionaries and trigram table, loaded once per test process.
private enum Shipped {
    static let engine: PredictorEngine? = {
        guard let englishBytes = try? ShippedPredictorFixture.bytes("english_v2.bin"),
              let commandBytes = try? ShippedPredictorFixture.bytes("commands_v2.bin"),
              let tableBytes = try? ShippedPredictorFixture.bytes("english_trigrams_v1.bin"),
              let english = WordDictionary(deserializing: englishBytes),
              let commands = CommandTree(deserializing: commandBytes),
              let table = EnglishTrigramTable(deserializing: tableBytes) else { return nil }
        return PredictorEngine(learned: .empty, english: english, commands: commands,
                               englishTrigrams: EnglishTrigramSuccessors(table: table, english: english))
    }()
}

/// Next word after an uncorrected typo (D5): a `.typo(c)` previous word reads as `c`.
final class TypoContextTests: XCTestCase {
    private func chips(_ line: String, optedOut: Bool = false) throws -> [Suggestion] {
        try XCTUnwrap(Shipped.engine).suggestions(line: line, lineOptedOut: optedOut, limit: 6)
    }

    func testTypoPreviousWordGivesTheCorrectionsNextWords() throws {
        let expected = try chips("I think the ")
        XCTAssertFalse(expected.isEmpty, "`the` has successors")
        XCTAssertEqual(try chips("I think tge "), expected)
        XCTAssertEqual(try chips("I think teh "), expected)
    }

    func testCommandLineTypoPreviousWordIsCorrectedOutsideSecretReach() throws {
        let corrected = try chips("echo tge ")
        XCTAssertEqual(corrected, try chips("echo the "))
        XCTAssertFalse(corrected.isEmpty)
        // The same typo as a secret flag's value is never corrected: raw `tge` has no successors.
        XCTAssertEqual(try chips("mysql --password tge "), [])
    }

    func testWeakPreviousWordKeepsItsRawContext() throws {
        // `adt` is a rare entry no fix dominates (`.weak`), so it is not read as `art`.
        let artChips = Set(try chips("I think art ").map(\.text))
        let adtChips = try chips("I think adt ").map(\.text)
        XCTAssertFalse(artChips.isEmpty)
        // Raw `adt` has no successors: only the prose fallback shows, not `art`'s next words.
        XCTAssertEqual(adtChips, proseFallbackWords)
        XCTAssertNotEqual(Set(adtChips), artChips)
    }

    func testOptedOutLineGetsNoNextWords() throws {
        XCTAssertEqual(try chips("I think tge ", optedOut: true), [])
    }

    func testTypoAsSecondPreviousWordFeedsTheTrigram() throws {
        // `I think tge` + `same` vs `I think the` + `same`: the trigram key uses the fix.
        let expected = try chips("think the same ")
        XCTAssertNotEqual(expected, try chips("think zzq same "), "the (the, same) trigram changes the chips")
        XCTAssertEqual(try chips("think tge same "), expected)
    }
}

/// Next word after a contraction typed without its apostrophe, and the prose fallback.
final class BareContractionAndFallbackTests: XCTestCase {
    private func chips(_ line: String, prose: Bool = true) throws -> [String] {
        try XCTUnwrap(Shipped.engine).suggestions(line: line, lineOptedOut: false, limit: 6, forceProse: prose)
            .map(\.text)
    }

    func testBareContractionReadsAsTheContraction() throws {
        let expected = try chips("it doesn't ")
        XCTAssertFalse(expected.isEmpty)
        XCTAssertEqual(try chips("it doesnt "), expected)
    }

    func testPreferredBareFormBeatsTheRareWord() throws {
        XCTAssertEqual(try chips("i cant "), try chips("i can't "))
    }

    func testRealWordsKeepTheirOwnSuccessors() throws {
        // `well` and `were` are words: never read as `we'll` / `we're`.
        XCTAssertNotEqual(try chips("very well "), try chips("very we'll "))
        XCTAssertEqual(contractionForm(of: "were", sources: try sources(), cost: &cost), nil)
        XCTAssertEqual(contractionForm(of: "doesnt", sources: try sources(), cost: &cost), "doesn't")
        XCTAssertEqual(contractionForm(of: "zxq", sources: try sources(), cost: &cost), nil)
    }

    func testProseWordWithNoDataGetsFallbackChips() throws {
        XCTAssertEqual(try chips("I saw zxq "), proseFallbackWords)
    }

    func testFallbackNeverOnCommandLinesOrLineStart() throws {
        XCTAssertEqual(try chips("ls zxq ", prose: false), [])
        XCTAssertEqual(try chips("", prose: true), [])
    }

    private var cost = SearchCost()
    private func sources() throws -> RankingSources { try XCTUnwrap(Shipped.engine).rankingSources() }
}
