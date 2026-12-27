// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import XCTest
@testable import SemicolynKit

private let letters = Array("abcdefghijklmnopqrstuvwxyz")

/// The falloff computed independently of the implementation, for exact comparisons.
private func expectedFalloff(_ distance: Double) -> Double {
    distance <= 1.5 ? 1.0 : max(0.05, pow(0.4, 2 * (distance - 1.5)))
}

/// The iPhone key geometry and the graded substitution factor (plan 3.2). Core tier:
/// exact touching sets, exact factors, boundary values on the falloff, symmetry.
final class KeyboardGeometryTests: XCTestCase {
    private func touching(_ key: Character) -> Set<Character> {
        Set(letters.filter { KeyboardGeometry.touches(key, $0) })
    }

    // MARK: distances

    func testKeyDistancesFollowTheIPhoneLayout() throws {
        XCTAssertEqual(try XCTUnwrap(KeyboardGeometry.keyDistance("r", "t")), 1.0, accuracy: 1e-12)
        XCTAssertEqual(try XCTUnwrap(KeyboardGeometry.keyDistance("t", "g")), 1.25.squareRoot(), accuracy: 1e-12)
        XCTAssertEqual(try XCTUnwrap(KeyboardGeometry.keyDistance("z", "a")), 2.0.squareRoot(), accuracy: 1e-12)
        XCTAssertEqual(try XCTUnwrap(KeyboardGeometry.keyDistance("z", "s")), 1.0, accuracy: 1e-12, "z under s")
        XCTAssertEqual(try XCTUnwrap(KeyboardGeometry.keyDistance("m", "k")), 1.0, accuracy: 1e-12, "m under k")
        XCTAssertEqual(try XCTUnwrap(KeyboardGeometry.keyDistance("t", "d")), 3.25.squareRoot(), accuracy: 1e-12)
        XCTAssertEqual(try XCTUnwrap(KeyboardGeometry.keyDistance("e", "t")), 2.0, accuracy: 1e-12)
        XCTAssertEqual(try XCTUnwrap(KeyboardGeometry.keyDistance("q", "z")), 2.5, accuracy: 1e-12)
        XCTAssertEqual(try XCTUnwrap(KeyboardGeometry.keyDistance("p", "t")), 5.0, accuracy: 1e-12)
        XCTAssertEqual(try XCTUnwrap(KeyboardGeometry.keyDistance("T", "d")), 3.25.squareRoot(), accuracy: 1e-12,
                       "case-insensitive")
        XCTAssertEqual(try XCTUnwrap(KeyboardGeometry.keyDistance("a", "a")), 0.0)
    }

    func testNonLettersHaveNoDistance() {
        XCTAssertNil(KeyboardGeometry.keyDistance("a", "1"))
        XCTAssertNil(KeyboardGeometry.keyDistance("-", "a"))
        XCTAssertNil(KeyboardGeometry.keyDistance("'", "l"))
        XCTAssertNil(KeyboardGeometry.keyDistance("é", "e"), "not one of the 26 letter keys")
    }

    func testNearestNonTouchingPairIsTAndD() throws {
        var nearest = Double.infinity
        for a in letters {
            for b in letters {
                let d = try XCTUnwrap(KeyboardGeometry.keyDistance(a, b))
                if d > KeyboardGeometry.touchRadius { nearest = min(nearest, d) }
            }
        }
        XCTAssertEqual(nearest, 3.25.squareRoot(), accuracy: 1e-12)
    }

    // MARK: touching

    func testTouchingSets() {
        XCTAssertEqual(KeyboardGeometry.touchRadius, 1.5)
        XCTAssertEqual(touching("z"), Set("asdx"))
        XCTAssertEqual(touching("s"), Set("adwezx"))
        XCTAssertEqual(touching("t"), Set("ryfg"))
        XCTAssertEqual(touching("q"), Set("wa"))
        XCTAssertEqual(touching("p"), Set("ol"))
        XCTAssertEqual(touching("d"), Set("cefrsxz"))
        XCTAssertEqual(touching("g"), Set("bcfhtvy"))
    }

    func testTouchingSetSizes() {
        let sizes = letters.map { touching($0).count }
        XCTAssertEqual(sizes.min(), 2)
        XCTAssertEqual(sizes.max(), 7)
        XCTAssertEqual(sizes.reduce(0, +), 124, "mean 4.77 keys")
    }

    func testTouchesIsFalseForTheSameKeyAndNonLetters() {
        for c in letters { XCTAssertFalse(KeyboardGeometry.touches(c, c), "\(c)") }
        XCTAssertFalse(KeyboardGeometry.touches("T", "t"))
        XCTAssertTrue(KeyboardGeometry.touches("S", "w"))
        XCTAssertFalse(KeyboardGeometry.touches("1", "q"))
        XCTAssertFalse(KeyboardGeometry.touches("-", "-"))
        XCTAssertFalse(KeyboardGeometry.touches("t", "d"), "1.803: the nearest pair that does not touch")
    }

    // MARK: substitution factor

    func testSubstitutionFactorsOfTheUserExamples() {
        for (a, b) in [("r", "t"), ("g", "t"), ("f", "t"), ("z", "a"), ("z", "d"), ("x", "s"), ("v", "f"),
                       ("T", "r")] as [(Character, Character)] {
            XCTAssertEqual(KeyboardGeometry.substitutionFactor(intended: a, hit: b), 1.0, "\(a) \(b)")
        }
        XCTAssertEqual(KeyboardGeometry.substitutionFactor(intended: "e", hit: "t"), 0.4, accuracy: 1e-12)
        XCTAssertEqual(KeyboardGeometry.substitutionFactor(intended: "q", hit: "z"), 0.16, accuracy: 1e-12)
        XCTAssertEqual(KeyboardGeometry.substitutionFactor(intended: "p", hit: "t"), 0.05)
        XCTAssertEqual(KeyboardGeometry.substitutionFactor(intended: "t", hit: "d"), pow(0.4, 2 * (3.25.squareRoot() - 1.5)),
                       accuracy: 1e-12)
    }

    func testNonLetterSubstitutionsKeepTheOldDistantFactor() {
        XCTAssertEqual(KeyboardGeometry.substitutionFactor(intended: "-", hit: "a"), 0.8)
        XCTAssertEqual(KeyboardGeometry.substitutionFactor(intended: "1", hit: "q"), 0.8)
        XCTAssertEqual(KeyboardGeometry.substitutionFactor(intended: "'", hit: "l"), 0.8)
        XCTAssertEqual(KeyboardGeometry.substitutionFactor(intended: "a", hit: "_"), 0.8)
    }

    func testFalloffBoundaries() {
        XCTAssertEqual(KeyboardGeometry.falloff(distance: 0), 1.0)
        XCTAssertEqual(KeyboardGeometry.falloff(distance: 1.5), 1.0, "touch radius: still touching")
        XCTAssertLessThan(KeyboardGeometry.falloff(distance: 1.5001), 1.0, "just past the radius")
        XCTAssertEqual(KeyboardGeometry.falloff(distance: 1.5001), 0.99981675, accuracy: 1e-6, "continuous at 1.5")
        XCTAssertEqual(KeyboardGeometry.falloff(distance: 2.0), 0.4, accuracy: 1e-12)
        XCTAssertEqual(KeyboardGeometry.falloff(distance: 2.5), 0.16, accuracy: 1e-12)
        XCTAssertEqual(KeyboardGeometry.falloff(distance: 3.0), 0.064, accuracy: 1e-12)
        XCTAssertEqual(KeyboardGeometry.falloff(distance: 3.13), pow(0.4, 3.26), accuracy: 1e-12, "above the floor")
        XCTAssertGreaterThan(KeyboardGeometry.falloff(distance: 3.13), 0.05)
        XCTAssertEqual(KeyboardGeometry.falloff(distance: 3.14), 0.05, "the floor")
        XCTAssertEqual(KeyboardGeometry.falloff(distance: 3.5), 0.05)
        XCTAssertEqual(KeyboardGeometry.falloff(distance: 10), 0.05)
    }

    func testSymmetricOverAll676Pairs() {
        var pairs = 0
        for a in letters {
            for b in letters {
                pairs += 1
                XCTAssertEqual(KeyboardGeometry.substitutionFactor(intended: a, hit: b),
                               KeyboardGeometry.substitutionFactor(intended: b, hit: a), "\(a) \(b)")
            }
        }
        XCTAssertEqual(pairs, 676)
    }

    func testEveryLetterPairIsTouchingOrClearlyFar() throws {
        for a in letters {
            for b in letters {
                let factor = KeyboardGeometry.substitutionFactor(intended: a, hit: b)
                let d = try XCTUnwrap(KeyboardGeometry.keyDistance(a, b))
                XCTAssertEqual(factor, expectedFalloff(d), accuracy: 1e-12, "\(a) \(b)")
                XCTAssertEqual(factor == 1.0, a == b || KeyboardGeometry.touches(a, b), "\(a) \(b)")
                XCTAssertTrue(factor == 1.0 || factor <= 0.577, "\(a) \(b): \(factor)")
                XCTAssertGreaterThanOrEqual(factor, 0.05, "\(a) \(b)")
            }
        }
    }

    // MARK: extra key

    func testExtraKeyFactor() {
        XCTAssertEqual(KeyboardGeometry.extraKeyFactor("g", before: "t", after: "h"), 1.0, "touches both")
        XCTAssertEqual(KeyboardGeometry.extraKeyFactor("h", before: "t", after: "h"), 1.0, "doubled")
        XCTAssertEqual(KeyboardGeometry.extraKeyFactor("g", before: "t", after: "p"), 1.0, "touches one")
        XCTAssertEqual(KeyboardGeometry.extraKeyFactor("e", before: "u", after: "l"), 1.0, "vowel, far from both")
        XCTAssertEqual(KeyboardGeometry.extraKeyFactor("q", before: "t", after: "h"), 0.05)
        XCTAssertEqual(KeyboardGeometry.extraKeyFactor("Q", before: "T", after: "H"), 0.05, "case-insensitive")
        XCTAssertEqual(KeyboardGeometry.extraKeyFactor("x", before: nil, after: "t"), 0.16, accuracy: 1e-12)
        XCTAssertEqual(KeyboardGeometry.extraKeyFactor("c", before: "t", after: "p"),
                       expectedFalloff(4.25.squareRoot()), accuracy: 1e-12, "the better neighbour")
        XCTAssertEqual(KeyboardGeometry.extraKeyFactor("y", before: "p", after: "q"), 0.05, "y is not a vowel")
    }

    func testExtraKeyFactorIsFullStrengthAroundNonLetters() {
        XCTAssertEqual(KeyboardGeometry.extraKeyFactor("-", before: "t", after: "h"), 1.0, "removed non-letter")
        XCTAssertEqual(KeyboardGeometry.extraKeyFactor("q", before: "-", after: "h"), 1.0, "non-letter neighbour")
        XCTAssertEqual(KeyboardGeometry.extraKeyFactor("q", before: "t", after: "1"), 1.0, "non-letter neighbour")
        XCTAssertEqual(KeyboardGeometry.extraKeyFactor("q", before: nil, after: nil), 1.0, "no neighbours")
    }

    func testEveryLetterExtraKeyIsNearOrClearlyFar() {
        for extra in letters {
            for before in letters {
                for after in letters {
                    let factor = KeyboardGeometry.extraKeyFactor(extra, before: before, after: after)
                    XCTAssertTrue(factor == 1.0 || factor <= 0.577, "\(before)\(extra)\(after): \(factor)")
                }
            }
        }
    }
}

/// Edit kinds, their factors, the near/far split and learned key slips.
final class EditKindTests: XCTestCase {
    func testFactors() {
        XCTAssertEqual(EditKind.deletion(factor: 0.16).factor, 0.16)
        XCTAssertEqual(EditKind.substitution(factor: 0.4).factor, 0.4)
        XCTAssertEqual(EditKind.insertion.factor, 1.0)
        XCTAssertEqual(EditKind.transposition.factor, 1.0)
    }

    func testNearFarSplitAtPointEight() {
        XCTAssertEqual(EditKind.nearThreshold, 0.8)
        XCTAssertTrue(EditKind.substitution(factor: 0.8).isNear, "boundary: a non-letter substitution")
        XCTAssertFalse(EditKind.substitution(factor: 0.7999).isNear)
        XCTAssertTrue(EditKind.deletion(factor: 1.0).isNear)
        XCTAssertFalse(EditKind.deletion(factor: 0.574).isNear)
        XCTAssertTrue(EditKind.transposition.isNear)
        XCTAssertTrue(EditKind.insertion.isNear)
    }

    func testVariantsAreTaggedByKindAndFactor() {
        let kinds = Dictionary(uniqueKeysWithValues:
            editDistanceOneVariants(of: Array("tat"), alphabet: Array("abcdefghijklmnopqrstuvwxyz'"))
                .map { ($0.text, $0.kind) })
        XCTAssertEqual(kinds["rat"], .substitution(factor: 1.0))      // t -> r touch
        XCTAssertEqual(kinds["cat"], .substitution(factor: expectedFalloff(4.25.squareRoot())))
        XCTAssertEqual(kinds["ta'"], .substitution(factor: 0.8))      // non-letter
        XCTAssertEqual(kinds["att"], .transposition)
        XCTAssertEqual(kinds["at"], .deletion(factor: 0.05))          // extra t beside a: far
        XCTAssertEqual(kinds["tt"], .deletion(factor: 1.0))           // extra vowel
        XCTAssertEqual(kinds["tart"], .insertion)
        XCTAssertNil(kinds["tat"], "the typed word is not its own variant")
    }

    func testExtraKeyRepairs() throws {
        func kind(_ typed: String, _ fixed: String) throws -> EditKind {
            try XCTUnwrap(editDistanceOneVariants(of: Array(typed), alphabet: letters)
                .first { $0.text == fixed }?.kind, "\(typed) -> \(fixed)")
        }
        XCTAssertEqual(try kind("tghe", "the"), .deletion(factor: 1.0))
        XCTAssertEqual(try kind("thhe", "the"), .deletion(factor: 1.0))
        XCTAssertEqual(try kind("truely", "truly"), .deletion(factor: 1.0))
        XCTAssertEqual(try kind("arguement", "argument"), .deletion(factor: 1.0))
        XCTAssertEqual(try kind("tqhe", "the"), .deletion(factor: 0.05))
        XCTAssertEqual(try kind("xthe", "the").factor, 0.16, accuracy: 1e-12)
        XCTAssertEqual(try kind("wich", "which"), .insertion)
    }

    func testDuplicateVariantsAppearOnce() {
        let variants = editDistanceOneVariants(of: Array("aab"), alphabet: [])
        XCTAssertEqual(variants.filter { $0.text == "ab" }, [EditVariant(text: "ab", kind: .deletion(factor: 1.0))],
                       "deleting either `a`")
    }

    func testWeightedScoreRoundsAndClamps() {
        XCTAssertEqual(weightedScore(200, factor: 1.25), 250)
        XCTAssertEqual(weightedScore(255, factor: 1.25), 255, "clamped at the top")
        XCTAssertEqual(weightedScore(205, factor: 1.25), 255, "256.25 clamped")
        XCTAssertEqual(weightedScore(204, factor: 1.25), 255)
        XCTAssertEqual(weightedScore(203, factor: 1.25), 254)
        XCTAssertEqual(weightedScore(1, factor: 0.05), 1, "never below 1")
        XCTAssertEqual(weightedScore(0, factor: 1.0), 1)
        XCTAssertEqual(weightedScore(100, factor: 0.355), 36)
        XCTAssertEqual(weightedScore(100, factor: 0.354), 35)
    }

    // MARK: learned key slips

    func testKeySlipsTerms() {
        XCTAssertEqual(KeySlips.none.term(intended: "w", hit: "d"), 0)
        let slips = KeySlips(terms: [("w", "d", 1.0), ("t", "r", 0.5), ("e", "x", 3.0), ("a", "b", -1), ("1", "q", 1)])
        XCTAssertEqual(slips.term(intended: "w", hit: "d"), 1.0)
        XCTAssertEqual(slips.term(intended: "W", hit: "D"), 1.0, "case-insensitive")
        XCTAssertEqual(slips.term(intended: "d", hit: "w"), 0, "directional: intended x hit")
        XCTAssertEqual(slips.term(intended: "t", hit: "r"), 0.5)
        XCTAssertEqual(slips.term(intended: "e", hit: "x"), 1.0, "clamped to 1")
        XCTAssertEqual(slips.term(intended: "a", hit: "b"), 0, "clamped to 0")
        XCTAssertEqual(slips.term(intended: "1", hit: "q"), 0, "non-letters are never learned")
    }

    func testKeySlipsLiftAFactor() {
        let slips = KeySlips(terms: [("w", "d", 1.0), ("e", "t", 0.5)])
        XCTAssertEqual(slips.factor(base: 0.25, intended: "q", hit: "z"), 0.25, "nothing learned: unchanged")
        XCTAssertEqual(slips.factor(base: 0.574, intended: "w", hit: "d"), 1.25, accuracy: 1e-12)
        XCTAssertEqual(slips.factor(base: 0.4, intended: "e", hit: "t"), 0.7 * 1.125, accuracy: 1e-12)
        XCTAssertEqual(slips.factor(base: 1.0, intended: "w", hit: "d"), 1.25, accuracy: 1e-12, "touching slips gain too")
    }

    func testLearnedSlipChangesTheScoringFactorButNotTheStaticKind() throws {
        let slips = KeySlips(terms: [("w", "d", 1.0)])
        let wd = KeyboardGeometry.substitutionFactor(intended: "w", hit: "d")
        let plain = try XCTUnwrap(editDistanceOneVariants(of: Array("dhat"), alphabet: letters)
            .first { $0.text == "what" })
        let lifted = try XCTUnwrap(editDistanceOneVariants(of: Array("dhat"), alphabet: letters, keySlips: slips)
            .first { $0.text == "what" })
        XCTAssertEqual(plain, EditVariant(text: "what", kind: .substitution(factor: wd), factor: wd))
        XCTAssertEqual(lifted.kind, .substitution(factor: wd), "near/far reads the static factor")
        XCTAssertFalse(lifted.kind.isNear, "a far edit stays far")
        XCTAssertEqual(lifted.factor, 1.25, accuracy: 1e-12)
    }
}

final class SpellingKeyboardWeightingTests: XCTestCase {
    private func dict(_ entries: [(String, UInt8)]) throws -> WordDictionary {
        try WordDictionary(entries: entries.map { .init(text: $0.0, score: $0.1) }, successors: [:])
    }

    func testTouchingKeyOutranksADistantKeyAtEqualDictionaryScore() throws {
        // `cat` sorts before `rat`, so only the keyboard weighting can put `rat` first.
        // t -> c is 2.06 keys away: factor 0.357.
        let d = try dict([("cat", 100), ("rat", 100)])
        XCTAssertEqual(spellingCorrections(for: "tat", in: d, limit: 5),
                       [ScoredWord(text: "rat", score: 100), ScoredWord(text: "cat", score: 36)])
    }

    func testSecondPairOrdersTheSameWay() throws {
        // Typed `taz`: z -> x touches, z -> b is 4 keys away (the 0.05 floor).
        let d = try dict([("tab", 100), ("tax", 100)])
        XCTAssertEqual(spellingCorrections(for: "taz", in: d, limit: 5),
                       [ScoredWord(text: "tax", score: 100), ScoredWord(text: "tab", score: 5)])
    }

    func testDistantKeyCanStillWinOnDictionaryScore() throws {
        let d = try dict([("cat", 200), ("rat", 30)])
        XCTAssertEqual(spellingCorrections(for: "tat", in: d, limit: 5),
                       [ScoredWord(text: "cat", score: 71), ScoredWord(text: "rat", score: 30)])
    }

    func testFactorsByEditKind() throws {
        let d = try dict([("the", 255)])
        XCTAssertEqual(spellingCorrections(for: "teh", in: d, limit: 1), [ScoredWord(text: "the", score: 255)])   // transpose
        XCTAssertEqual(spellingCorrections(for: "thee", in: d, limit: 1), [ScoredWord(text: "the", score: 255)])  // extra vowel
        XCTAssertEqual(spellingCorrections(for: "th", in: d, limit: 1), [], "below the length floor")
        XCTAssertEqual(spellingCorrections(for: "tqe", in: d, limit: 1), [ScoredWord(text: "the", score: 13)])    // q->h far
        XCTAssertEqual(spellingCorrections(for: "tje", in: d, limit: 1), [ScoredWord(text: "the", score: 255)])   // j->h touch
        XCTAssertEqual(spellingCorrections(for: "ehe", in: d, limit: 1), [ScoredWord(text: "the", score: 102)])   // t->e 0.4
        XCTAssertEqual(spellingCorrections(for: "tghe", in: d, limit: 1), [ScoredWord(text: "the", score: 255)])  // extra touching
        XCTAssertEqual(spellingCorrections(for: "tqhe", in: d, limit: 1), [ScoredWord(text: "the", score: 13)])   // extra far
        XCTAssertEqual(spellingCorrections(for: "xthe", in: d, limit: 1), [ScoredWord(text: "the", score: 41)])   // 0.16
    }

    func testLearnedKeySlipLiftsAndClampsACorrection() throws {
        let d = try dict([("what", 100), ("that", 100)])
        var cost = SearchCost()
        XCTAssertEqual(spellingCorrections(for: "dhat", in: d, limit: 5, cost: &cost),
                       [ScoredWord(text: "that", score: 57), ScoredWord(text: "what", score: 57)], "control: a tie")
        let slips = KeySlips(terms: [("w", "d", 1.0)])
        XCTAssertEqual(spellingCorrections(for: "dhat", in: d, limit: 5, keySlips: slips, cost: &cost),
                       [ScoredWord(text: "what", score: 125), ScoredWord(text: "that", score: 57)])
        let common = try dict([("what", 255)])
        XCTAssertEqual(spellingCorrections(for: "dhat", in: common, limit: 5, keySlips: slips, cost: &cost),
                       [ScoredWord(text: "what", score: 255)], "clamped to 255")
    }

    func testDiscountRoundsAndNeverReachesZero() throws {
        let d = try dict([("cat", 1), ("rat", 3)])
        let found = spellingCorrections(for: "tat", in: d, limit: 5)
        XCTAssertEqual(found, [ScoredWord(text: "rat", score: 3), ScoredWord(text: "cat", score: 1)])
    }
}
