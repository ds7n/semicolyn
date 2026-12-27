// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import SeedKit
import SemicolynKit

/// Draws handed out in order, each checked against the bound it is drawn under.
private final class ForcedDraws {
    private var values: [Int]
    init(_ values: [Int]) { self.values = values }
    func draw(_ bound: Int) -> Int {
        precondition(!values.isEmpty, "ran out of forced draws")
        let v = values.removeFirst()
        precondition((0..<bound).contains(v), "forced draw \(v) outside 0..<\(bound)")
        return v
    }
    var remaining: Int { values.count }
}

/// The replay harness's typo model (Core: it sets every later step's baseline).
final class TypoInjectionTests: XCTestCase {
    private func slip(_ word: String, _ kind: TypoKind, _ draws: [Int]) -> String {
        let forced = ForcedDraws(draws)
        let out = injectTypo(word, kind: kind, draw: forced.draw)
        XCTAssertEqual(forced.remaining, 0, "every forced draw is consumed")
        return out
    }

    // MARK: SplitMix64

    func testSplitMix64MatchesTheReferenceSequence() {
        var zero = SplitMix64(seed: 0)
        XCTAssertEqual([zero.next(), zero.next(), zero.next()],
                       [0xE220_A839_7B1D_CDAF, 0x6E78_9E6A_A1B9_65F4, 0x06C4_5D18_8009_454F])
        var other = SplitMix64(seed: 1_234_567)
        XCTAssertEqual((0..<5).map { _ in other.next() },
                       [6_457_827_717_110_365_317, 3_203_168_211_198_807_973, 9_817_491_932_198_370_423,
                        4_593_380_528_125_082_431, 16_408_922_859_458_223_821])
    }

    func testDerivedDrawsComeFromTheNextOutput() {
        var a = SplitMix64(seed: 1)
        XCTAssertEqual(a.nextDouble(), 0.5665615751722809)       // (10451216379200822465 >> 11) / 2^53
        var b = SplitMix64(seed: 1)
        XCTAssertEqual(b.nextInt(below: 100), 65)                // 10451216379200822465 % 100
        var c = SplitMix64(seed: 1)
        XCTAssertEqual(c.nextInt(below: 1), 0, "bound 1 has one value")
    }

    // MARK: keyboard geometry

    func testTouchingSetsFollowTheKeyCentres() {
        XCTAssertEqual(HarnessKeyboard.touching("t"), ["f", "g", "r", "y"])
        XCTAssertEqual(HarnessKeyboard.touching("z"), ["a", "d", "s", "x"])
        XCTAssertEqual(HarnessKeyboard.touching("s"), ["a", "d", "e", "w", "x", "z"])
        XCTAssertEqual(HarnessKeyboard.touching("q"), ["a", "w"])
        XCTAssertEqual(HarnessKeyboard.touching("T"), ["f", "g", "r", "y"], "case-insensitive")
        XCTAssertEqual(HarnessKeyboard.touching("-"), [], "not a letter")
    }

    func testTouchRadiusBoundary() throws {
        // Middle-to-bottom diagonal at sqrt(2) touches; the nearest non-touching pair is t/d.
        XCTAssertEqual(try XCTUnwrap(HarnessKeyboard.distance("z", "a")), 2.0.squareRoot(), accuracy: 1e-12)
        XCTAssertEqual(try XCTUnwrap(HarnessKeyboard.distance("t", "d")), 3.25.squareRoot(), accuracy: 1e-12)
        XCTAssertTrue(HarnessKeyboard.touching("z").contains("a"))
        XCTAssertFalse(HarnessKeyboard.touching("t").contains("d"))
        XCTAssertNil(HarnessKeyboard.distance("a", "1"))
    }

    func testFarKeysAreEveryOtherLetter() {
        let far = HarnessKeyboard.far("t")
        XCTAssertEqual(far.count, 21)
        XCTAssertEqual(far.first, "a")
        XCTAssertEqual(far.last, "z")
        XCTAssertTrue(far.contains("e"), "e/t are 2 keys apart")
        XCTAssertFalse(far.contains("t"))
        XCTAssertTrue(Set(far).isDisjoint(with: HarnessKeyboard.touching("t")))
    }

    // MARK: error mix

    func testErrorMixBoundaries() {
        let expected: [(Int, TypoKind)] = [
            (0, .touchingSubstitution), (39, .touchingSubstitution), (40, .transposition), (54, .transposition),
            (55, .omission), (69, .omission), (70, .extraTouchingKey), (79, .extraTouchingKey),
            (80, .doubledLetter), (84, .doubledLetter), (85, .farSubstitution), (89, .farSubstitution),
            (90, .extraFarKey), (94, .extraFarKey), (95, .twoTouchingSubstitutions), (99, .twoTouchingSubstitutions),
        ]
        for (draw, kind) in expected { XCTAssertEqual(TypoKind.forDraw(draw), kind, "draw \(draw)") }
        XCTAssertEqual(TypoKind.allCases.map(\.percent).reduce(0, +), 100)
    }

    // MARK: each slip on a forced draw

    func testTouchingSubstitution() {
        XCTAssertEqual(slip("there", .touchingSubstitution, [0, 1]), "ghere")     // t -> [f g r y][1]
        XCTAssertEqual(slip("There", .touchingSubstitution, [0, 2]), "Rhere", "keeps the letter's case")
    }

    func testTransposition() {
        XCTAssertEqual(slip("there", .transposition, [2]), "three")             // pairs 0...3, swap e/r
        XCTAssertEqual(slip("there", .transposition, [0]), "htere")
        // No adjacent pair of different letters: falls back to a touching substitution.
        XCTAssertEqual(slip("aaa", .transposition, [1, 0]), "aqa")              // a -> [q s w z][0]
    }

    func testOmissionAndDoubledLetter() {
        XCTAssertEqual(slip("there", .omission, [1]), "tere")
        XCTAssertEqual(slip("there", .omission, [4]), "ther")
        XCTAssertEqual(slip("there", .doubledLetter, [3]), "therre")
        XCTAssertEqual(slip("there", .doubledLetter, [4]), "theree")
    }

    func testExtraTouchingKey() {
        // Gap 1 (between t and h): keys touching t or h = b f g j n r u v y.
        XCTAssertEqual(slip("there", .extraTouchingKey, [1, 2]), "tghere")
        XCTAssertEqual(slip("there", .extraTouchingKey, [1, 8]), "tyhere")
        // Gap 0 has one neighbour; the key takes the first letter's case.
        XCTAssertEqual(slip("The", .extraTouchingKey, [0, 0]), "FThe")
    }

    func testFarSubstitutionAndExtraFarKey() {
        XCTAssertEqual(slip("there", .farSubstitution, [0, 0]), "ahere")
        XCTAssertEqual(slip("there", .farSubstitution, [0, 20]), "zhere")
        // Gap 5 (after the last e): not e and not touching e (d r s w), so a is first.
        XCTAssertEqual(slip("there", .extraFarKey, [5, 0]), "therea")
        // Gap 1: neither t, h nor any key touching them: a c d e ..., so index 1 is c.
        XCTAssertEqual(slip("there", .extraFarKey, [1, 1]), "tchere")
    }

    func testTwoTouchingSubstitutions() {
        // Positions 1 and (draw 1, skipping 1) 2: h -> [b g j n u v y][1], e -> [d r s w][3].
        XCTAssertEqual(slip("where", .twoTouchingSubstitutions, [1, 1, 1, 3]), "wgwre")
        // The second position is drawn below the first: lower position replaced first.
        XCTAssertEqual(slip("where", .twoTouchingSubstitutions, [3, 0, 0, 0]), "ahede")  // w->a, r->d
    }

    // MARK: lines

    func testRateZeroLeavesTheLineAlone() {
        var rng = SplitMix64(seed: 7)
        let line = injectTypos(into: "fix the bug, ok", rate: 0, rng: &rng)
        XCTAssertEqual(line, TypoLine(typed: "fix the bug, ok", intendedWords: ["fix", "the", "bug", "ok"],
                                      hasTypo: [false, false, false, false]))
    }

    func testRateOneSlipsEveryEligibleWordAndKeepsPunctuation() {
        var rng = SplitMix64(seed: 1)
        let line = injectTypos(into: "fix the bug, ok 2fa", rate: 1, rng: &rng)
        XCTAssertEqual(line.intendedWords, ["fix", "the", "bug", "ok", "2fa"])
        XCTAssertEqual(line.hasTypo, [true, true, true, false, false], "2 letters and digits are never slipped")
        let typed = line.typed.split(separator: " ").map(String.init)
        XCTAssertEqual(typed.count, 5)
        XCTAssertTrue(typed[2].hasSuffix(","))
        XCTAssertEqual(Array(typed[3...]), ["ok", "2fa"])
        for (i, word) in ["fix", "the", "bug"].enumerated() {
            XCTAssertNotEqual(lookupWord(fromToken: typed[i]).word, word)
        }
        // Pinned: the seed reproduces the same slips.
        XCTAssertEqual(line.typed, Self.seedOneTyped)
    }

    func testSameSeedSameSlipsOtherSeedOtherSlips() {
        var a = SplitMix64(seed: 42)
        var b = SplitMix64(seed: 42)
        var c = SplitMix64(seed: 43)
        let text = "please review the following change before merging tomorrow"
        let first = injectTypos(into: text, rate: 0.5, rng: &a)
        XCTAssertEqual(first, injectTypos(into: text, rate: 0.5, rng: &b))
        XCTAssertNotEqual(first, injectTypos(into: text, rate: 0.5, rng: &c))
    }

    /// Seed 1 draws: fix -> touching substitution (f -> c), the -> transposition (h/e),
    /// bug -> touching substitution (u -> i); checked against an independent implementation.
    private static let seedOneTyped = "cix teh big, ok 2fa"
}
