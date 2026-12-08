// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import SemicolynKit

/// The static QWERTY adjacency table and its use in spelling correction. Core tier:
/// exact neighbor sets, both partitions (touching / not touching), exact orderings.
final class KeyboardAdjacencyTests: XCTestCase {
    private let letters = Array("abcdefghijklmnopqrstuvwxyz")

    private func neighbors(of key: Character) -> Set<Character> {
        Set(letters.filter { areKeyboardNeighbors(key, $0) })
    }

    func testExactNeighborSetsInTheMiddleOfTheBoard() {
        XCTAssertEqual(neighbors(of: "s"), Set("adwezx"))   // row mates, two above, two below
        XCTAssertEqual(neighbors(of: "g"), Set("fhtyvb"))
        XCTAssertEqual(neighbors(of: "e"), Set("wrsd"))     // no row above
    }

    func testExactNeighborSetsAtTheEdges() {
        XCTAssertEqual(neighbors(of: "q"), Set("wa"))
        XCTAssertEqual(neighbors(of: "p"), Set("ol"))
        XCTAssertEqual(neighbors(of: "a"), Set("qwsz"))
        XCTAssertEqual(neighbors(of: "l"), Set("kop"))
        XCTAssertEqual(neighbors(of: "z"), Set("asx"))
        XCTAssertEqual(neighbors(of: "m"), Set("njk"))
    }

    func testNonNeighbors() {
        for (a, b) in [("s", "c"), ("s", "q"), ("q", "e"), ("a", "l"), ("q", "p"), ("z", "m"), ("z", "q"),
                       ("t", "c"), ("t", "h"), ("g", "u")] as [(Character, Character)] {
            XCTAssertFalse(areKeyboardNeighbors(a, b), "\(a) \(b)")
        }
    }

    func testSameKeyIsNotItsOwnNeighbor() {
        for c in letters { XCTAssertFalse(areKeyboardNeighbors(c, c), "\(c)") }
    }

    func testSymmetric() {
        for a in letters {
            for b in letters {
                XCTAssertEqual(areKeyboardNeighbors(a, b), areKeyboardNeighbors(b, a), "\(a) \(b)")
            }
        }
    }

    func testCaseInsensitiveAndNonLettersHaveNoNeighbors() {
        XCTAssertTrue(areKeyboardNeighbors("S", "w"))
        XCTAssertTrue(areKeyboardNeighbors("s", "W"))
        XCTAssertFalse(areKeyboardNeighbors("S", "C"))
        XCTAssertFalse(areKeyboardNeighbors("1", "q"))
        XCTAssertFalse(areKeyboardNeighbors("'", "l"))
        XCTAssertFalse(areKeyboardNeighbors("-", "-"))
    }
}

final class SpellingKeyboardWeightingTests: XCTestCase {
    private func dict(_ entries: [(String, UInt8)]) throws -> WordDictionary {
        try WordDictionary(entries: entries.map { .init(text: $0.0, score: $0.1) }, successors: [:])
    }

    func testEditKindFactors() {
        XCTAssertEqual(EditKind.deletion.factor, 1.0)
        XCTAssertEqual(EditKind.insertion.factor, 1.0)
        XCTAssertEqual(EditKind.transposition.factor, 1.0)
        XCTAssertEqual(EditKind.substitution(adjacent: true).factor, 1.0)
        XCTAssertEqual(EditKind.substitution(adjacent: false).factor, 0.8)
    }

    func testVariantsAreTaggedByKind() {
        let kinds = Dictionary(uniqueKeysWithValues:
            editDistanceOneVariants(of: Array("tat"), alphabet: Array("abcdefghijklmnopqrstuvwxyz'"))
                .map { ($0.text, $0.kind) })
        XCTAssertEqual(kinds["rat"], .substitution(adjacent: true))     // t -> r touch
        XCTAssertEqual(kinds["cat"], .substitution(adjacent: false))    // t -> c do not
        XCTAssertEqual(kinds["att"], .transposition)
        XCTAssertEqual(kinds["at"], .deletion)
        XCTAssertEqual(kinds["tart"], .insertion)
        XCTAssertNil(kinds["tat"], "the typed word is not its own variant")
    }

    func testDuplicateVariantsAppearOnceWithTheMostPlausibleKind() {
        let variants = editDistanceOneVariants(of: Array("aab"), alphabet: [])
        XCTAssertEqual(variants.filter { $0.text == "ab" }.count, 1, "deleting either `a`")
    }

    func testTouchingKeyOutranksADistantKeyAtEqualDictionaryScore() throws {
        // `cat` sorts before `rat`, so only the keyboard weighting can put `rat` first.
        let d = try dict([("cat", 100), ("rat", 100)])
        XCTAssertEqual(spellingCorrections(for: "tat", in: d, limit: 5),
                       [ScoredWord(text: "rat", score: 100), ScoredWord(text: "cat", score: 80)])
    }

    func testSecondPairOrdersTheSameWay() throws {
        // Typed `taz`: z->x touches, z->b does not; `tab` sorts first alphabetically.
        let d = try dict([("tab", 100), ("tax", 100)])
        XCTAssertEqual(spellingCorrections(for: "taz", in: d, limit: 5),
                       [ScoredWord(text: "tax", score: 100), ScoredWord(text: "tab", score: 80)])
    }

    func testDistantKeyCanStillWinOnDictionaryScore() throws {
        let d = try dict([("cat", 200), ("rat", 100)])
        XCTAssertEqual(spellingCorrections(for: "tat", in: d, limit: 5),
                       [ScoredWord(text: "cat", score: 160), ScoredWord(text: "rat", score: 100)])
    }

    func testOnlyReplacementsAreDiscounted() throws {
        let d = try dict([("the", 255)])
        XCTAssertEqual(spellingCorrections(for: "teh", in: d, limit: 1), [ScoredWord(text: "the", score: 255)])   // transpose
        XCTAssertEqual(spellingCorrections(for: "thee", in: d, limit: 1), [ScoredWord(text: "the", score: 255)])  // delete
        XCTAssertEqual(spellingCorrections(for: "th", in: d, limit: 1), [], "below the length floor")
        XCTAssertEqual(spellingCorrections(for: "tqe", in: d, limit: 1), [ScoredWord(text: "the", score: 204)])   // q->h distant
        XCTAssertEqual(spellingCorrections(for: "tje", in: d, limit: 1), [ScoredWord(text: "the", score: 255)])   // j->h touch
    }

    func testDiscountRoundsAndNeverReachesZero() throws {
        let d = try dict([("cat", 1), ("rat", 3)])
        let found = spellingCorrections(for: "tat", in: d, limit: 5)
        XCTAssertEqual(found, [ScoredWord(text: "rat", score: 3), ScoredWord(text: "cat", score: 1)])
    }
}
