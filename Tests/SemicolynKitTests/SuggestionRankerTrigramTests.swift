// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import SemicolynKit

/// A fixed trigram table keyed `"first second"` (lowercased, as the ranker queries it).
private struct StubTrigrams: TrigramSuccessorSource {
    var table: [String: [ScoredWord]]
    func successors(of first: String, _ second: String, limit: Int) -> [ScoredWord] {
        Array((table["\(first) \(second)"] ?? []).prefix(max(0, limit)))
    }
}

/// Trigram context in the single ranker: next-word mode and the completion bonus, from
/// the shipped table slot and from learned trigrams. Core tier; the secret-value gates
/// are Critical (privacy), so each has a negative case with a positive control.
final class SuggestionRankerTrigramTests: XCTestCase {
    private func english() throws -> WordDictionary {
        try WordDictionary(entries: [
            .init(text: "the", score: 255), .init(text: "cat", score: 100), .init(text: "car", score: 150),
            .init(text: "dog", score: 90), .init(text: "feed", score: 80),
        ], successors: ["the": [.init(text: "cat", score: 255)]])
    }

    private func engine(trigrams: [String: [ScoredWord]]? = nil, learned: LearnedState = .empty,
                        filter: TokenFilter = .init()) throws -> PredictorEngine {
        PredictorEngine(learned: learned, english: try english(), commands: nil, filter: filter,
                        englishTrigrams: trigrams.map { StubTrigrams(table: $0) })
    }

    private func learnedEngine(_ build: (inout LearnedState) -> Void,
                               filter: TokenFilter = .init()) -> PredictorEngine {
        var state = LearnedState.empty
        build(&state)
        return PredictorEngine(learned: state, english: nil, commands: nil, filter: filter)
    }

    private func chips(_ e: PredictorEngine, _ line: String, optedOut: Bool = false) -> [Suggestion] {
        e.suggestions(line: line, lineOptedOut: optedOut)
    }

    private func texts(_ e: PredictorEngine, _ line: String) -> [String] { chips(e, line).map(\.text) }

    private let saturation = log2(65.0)

    private func learnedTermValue(_ count: Double) -> Double { log2(1 + count) / saturation }

    // MARK: shipped table, next-word mode

    func testBaselineWithoutTrigramTable() throws {
        let s = chips(try engine(), "feed the ")
        XCTAssertEqual(s.map(\.text), ["cat"])
        XCTAssertEqual(s[0].score, 0.9, accuracy: 1e-9)
    }

    func testTrigramSuccessorOutranksBigramSuccessor() throws {
        let e = try engine(trigrams: ["feed the": [.init(text: "dog", score: 200)]])
        let s = chips(e, "feed the ")
        XCTAssertEqual(s.map(\.text), ["dog", "cat"])
        // nextWord 0.9 * (200/255) * english 1.0 * trigramNextWord 2.0
        XCTAssertEqual(s[0].score, 0.9 * 200 / 255 * 2.0, accuracy: 1e-9)
        XCTAssertEqual(s[1].score, 0.9, accuracy: 1e-9)
        XCTAssertEqual(s[0].kind, .nextWord)
    }

    func testWordInBothTablesSumsBigramAndTrigramTerms() throws {
        let e = try engine(trigrams: ["feed the": [.init(text: "cat", score: 100)]])
        let s = chips(e, "feed the ")
        XCTAssertEqual(s.map(\.text), ["cat"])
        XCTAssertEqual(s[0].score, 0.9 + 0.9 * 100 / 255 * 2.0, accuracy: 1e-9)
    }

    func testTrigramOnlyAppliesToTheMatchingPair() throws {
        let e = try engine(trigrams: ["feed the": [.init(text: "dog", score: 200)]])
        XCTAssertEqual(texts(e, "pet the "), ["cat"], "a different second-previous word")
        XCTAssertEqual(texts(e, "the "), ["cat"], "only one word of context: no trigram")
        XCTAssertEqual(texts(e, "feed a the "), ["cat"], "the pair is the LAST two words")
    }

    func testTableIsQueriedWithFoldedWords() throws {
        let e = try engine(trigrams: ["feed the": [.init(text: "dog", score: 200)]])
        XCTAssertEqual(texts(e, "Feed (The, ").first, "dog")
    }

    func testTrigramWeightIsTunable() throws {
        var e = try engine(trigrams: ["feed the": [.init(text: "dog", score: 255)]])
        e.weights.trigramNextWord = 4.0
        let dog = chips(e, "feed the ").first { $0.text == "dog" }
        XCTAssertEqual(dog?.score ?? 0, 0.9 * 4.0, accuracy: 1e-9)
    }

    func testSegmentStartAndSeparatorsEndTheChain() throws {
        let e = try engine(trigrams: ["feed the": [.init(text: "dog", score: 200)],
                                      "the cat": [.init(text: "dog", score: 200)]])
        XCTAssertEqual(texts(e, "feed; the "), ["cat"], "`feed` is in an earlier segment")
        XCTAssertEqual(texts(e, "feed | the "), ["cat"])
    }

    func testOptedOutLineGetsNoTrigramNextWord() throws {
        let e = try engine(trigrams: ["feed the": [.init(text: "dog", score: 200)]])
        XCTAssertEqual(chips(e, "feed the ", optedOut: true), [])
    }

    // MARK: shipped table, completion bonus

    func testTrigramBonusReordersCompletions() throws {
        let plain = try engine()
        XCTAssertEqual(texts(plain, "feed the ca"), ["cat", "car"], "bigram bonus puts cat first")
        let e = try engine(trigrams: ["feed the": [.init(text: "car", score: 255)]])
        let s = chips(e, "feed the ca")
        XCTAssertEqual(s.map(\.text), ["car", "cat"])
        XCTAssertEqual(s[0].score, 150.0 / 255 + 1.0, accuracy: 1e-9)             // english + trigramContext
        XCTAssertEqual(s[1].score, 100.0 / 255 + 0.5, accuracy: 1e-9)             // english + bigram context
    }

    func testTrigramBonusNeverIntroducesACandidate() throws {
        let e = try engine(trigrams: ["feed the": [.init(text: "zebra", score: 255)]])
        XCTAssertEqual(texts(e, "feed the ca"), ["cat", "car"])
        XCTAssertEqual(texts(e, "feed the ze"), [])
    }

    // MARK: learned trigrams

    func testLearnedTrigramSuggestsNextWord() {
        let e = learnedEngine { $0.trigram.record(first: "git", second: "checkout", next: "main", count: 8) }
        let s = chips(e, "git checkout ")
        XCTAssertEqual(s.map(\.text), ["main"])
        XCTAssertEqual(s[0].score, 0.9 * learnedTermValue(8) * 2.0, accuracy: 1e-9)
        XCTAssertEqual(texts(e, "git commit "), [], "other pair")
        XCTAssertEqual(texts(e, "checkout "), [], "one word of context")
    }

    func testLearnedTrigramOutranksEquallyStrongLearnedBigram() {
        let e = learnedEngine {
            $0.trigram.record(first: "git", second: "checkout", next: "main", count: 8)
            $0.bigram.record(previous: "checkout", next: "dev", count: 8)
        }
        let s = chips(e, "git checkout ")
        XCTAssertEqual(s.map(\.text), ["main", "dev"])
        XCTAssertEqual(s[0].score, 0.9 * learnedTermValue(8) * 2.0, accuracy: 1e-9)
        XCTAssertEqual(s[1].score, 0.9 * learnedTermValue(8), accuracy: 1e-9)
    }

    func testLearnedTrigramCompletionBonus() {
        let e = learnedEngine {
            $0.unigram.record("mango", count: 8)
            $0.unigram.record("maple", count: 8)
            $0.trigram.record(first: "git", second: "checkout", next: "maple", count: 8)
        }
        let s = chips(e, "git checkout ma")
        XCTAssertEqual(s.map(\.text), ["maple", "mango"], "the trigram successor beats the alphabetical tie")
        XCTAssertEqual(s[0].score, 2 * learnedTermValue(8), accuracy: 1e-9)
        XCTAssertEqual(s[1].score, learnedTermValue(8), accuracy: 1e-9)
    }

    func testLearnedTrigramDoesNotSpanASeparator() {
        let e = learnedEngine { $0.trigram.record(first: "git", second: "checkout", next: "main", count: 8) }
        XCTAssertEqual(texts(e, "git checkout "), ["main"], "control: the chain intact")
        XCTAssertEqual(texts(e, "git checkout; foo "), [])
        XCTAssertEqual(texts(e, "git checkout | foo "), [])
        XCTAssertEqual(texts(e, "git; checkout "), [])
    }

    func testFadedAndPrunedTrigramContributesNothing() {
        let e = learnedEngine {
            $0.trigram.record(first: "git", second: "checkout", next: "main", count: 1)
            $0.trigram.scale(by: 0.0001)
            $0.trigram.pruneLiterals(below: LearnedState.pruneThreshold)
        }
        XCTAssertEqual(texts(e, "git checkout "), [])
    }

    // MARK: secret-value gates (privacy, Critical)

    private func planted(first: String, second: String, next: String) -> PredictorEngine {
        learnedEngine { $0.trigram.record(first: first, second: second, next: next, count: 8) }
    }

    func testNoTrigramNextWordWhenTheNextTokenWouldBeASecretValue() {
        XCTAssertEqual(texts(planted(first: "curl", second: "--host", next: "leaked"), "curl --host "),
                       ["leaked"], "control: a non-secret flag")
        XCTAssertEqual(texts(planted(first: "curl", second: "--password", next: "leaked"), "curl --password "),
                       [], "the next token is the value of a secret flag")
        XCTAssertEqual(texts(planted(first: "curl", second: "Authorization:", next: "leaked"),
                             "curl Authorization: "), [], "the next token is a header credential")
    }

    func testNoTrigramContextWhenThePreviousWordIsASecretValue() {
        XCTAssertEqual(texts(planted(first: "--host", second: "hunter2", next: "leaked"),
                             "mysql --host hunter2 "), ["leaked"], "control: not a secret flag")
        XCTAssertEqual(texts(planted(first: "--password", second: "hunter2", next: "leaked"),
                             "mysql --password hunter2 "), [],
                       "the previous word is a secret value and must not seed a prediction")
    }

    func testSecretPreviousWordGatesTheShippedTableToo() throws {
        let leaky = ["--password hunter2": [ScoredWord(text: "dog", score: 255)]]
        let e = try engine(trigrams: leaky)
        XCTAssertEqual(texts(e, "mysql --password hunter2 "), [])
        let control = try engine(trigrams: ["--host hunter2": [ScoredWord(text: "dog", score: 255)]])
        XCTAssertEqual(texts(control, "mysql --host hunter2 "), ["dog"])
    }

    func testNoTrigramBonusWhileTypingASecretValue() {
        func score(of text: String, _ e: PredictorEngine, _ line: String) -> Double? {
            chips(e, line).first { $0.text == text }?.score
        }
        func build(first: String, second: String) -> PredictorEngine {
            learnedEngine {
                $0.unigram.record("hunterxy", count: 8)
                $0.trigram.record(first: first, second: second, next: "hunterxy", count: 8)
            }
        }
        // Control: after a non-secret flag the trigram bonus applies.
        XCTAssertEqual(score(of: "hunterxy", build(first: "mysql", second: "--host"), "mysql --host hun") ?? -1,
                       2 * learnedTermValue(8), accuracy: 1e-9)
        // After a secret flag the typed token is a secret value: no trigram bonus.
        XCTAssertEqual(score(of: "hunterxy", build(first: "mysql", second: "--password"), "mysql --password hun") ?? -1,
                       learnedTermValue(8), accuracy: 1e-9)
    }

    func testOptedOutLineGetsNoLearnedTrigramNextWord() {
        let e = planted(first: "git", second: "checkout", next: "main")
        XCTAssertEqual(chips(e, "git checkout ", optedOut: true), [])
        XCTAssertEqual(texts(e, "git checkout "), ["main"], "control")
    }

    func testExcludedTrigramSuccessorIsFilteredAtReadTime() {
        let e = planted(first: "git", second: "checkout", next: "secret-token")
        XCTAssertEqual(texts(e, "git checkout "), [])
        let shipped = PredictorEngine(
            learned: .empty, english: nil, commands: nil,
            englishTrigrams: StubTrigrams(table: ["git checkout": [.init(text: "secret-token", score: 255)]]))
        XCTAssertEqual(texts(shipped, "git checkout "), [])
    }
}

/// `LineContext.previousWord2`: the segment-scoped word before the previous word.
final class LineContextSecondPreviousTests: XCTestCase {
    private func ctx(_ line: String) -> LineContext { lineContext(line: line, isKnownTool: { $0 == "git" }) }

    func testThreeWords() {
        let c = ctx("a b c")
        XCTAssertEqual([c.previousWord2, c.previousWord, c.currentToken], ["a", "b", "c"])
    }

    func testAfterTrailingSpace() {
        let c = ctx("a b ")
        XCTAssertEqual(c.previousWord2, "a")
        XCTAssertEqual(c.previousWord, "b")
        XCTAssertEqual(c.currentToken, "")
    }

    func testFewerThanTwoCompletedWords() {
        XCTAssertNil(ctx("").previousWord2)
        XCTAssertNil(ctx("a").previousWord2, "the only word is still being typed")
        XCTAssertNil(ctx("a ").previousWord2)
        XCTAssertNil(ctx("a b").previousWord2, "b is being typed; a is the previous word")
    }

    func testSeparatorsEndTheSegment() {
        XCTAssertNil(ctx("x; y ").previousWord2)
        XCTAssertNil(ctx("x | y ").previousWord2)
        XCTAssertNil(ctx("x && y ").previousWord2)
        let c = ctx("ls | grep foo ba")
        XCTAssertEqual([c.previousWord2, c.previousWord], ["grep", "foo"])
    }

    func testLookupFormTrimsPunctuationLikeThePreviousWord() {
        let c = ctx("(Git, status ")
        XCTAssertEqual(c.previousWord2, "Git")
        XCTAssertEqual(c.previousWord, "status")
    }

    func testWrappersAreNotStripped() {
        let c = ctx("sudo git st")
        XCTAssertEqual(c.previousWord2, "sudo")
        XCTAssertEqual(c.previousWord, "git")
        XCTAssertEqual(c.segmentWords, ["git"])
    }
}
