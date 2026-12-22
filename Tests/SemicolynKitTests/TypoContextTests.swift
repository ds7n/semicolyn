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
        let adtChips = Set(try chips("I think adt ").map(\.text))
        XCTAssertFalse(artChips.isEmpty)
        XCTAssertTrue(adtChips.isDisjoint(with: artChips), "\(adtChips) vs \(artChips)")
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
