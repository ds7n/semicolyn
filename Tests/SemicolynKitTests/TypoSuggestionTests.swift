// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import SemicolynKit

/// Typo correction for tool names and learned words, and fuzzy prefix completion.
/// Core tier; the read-time privacy filter and the secret-value gate on every
/// learned-derived suggestion are Critical, so each has a negative case with a
/// positive control.
final class TypoSuggestionTests: XCTestCase {
    private func tree(_ tools: [(String, UInt8)]) -> CommandTree {
        CommandTree(tools: tools.map { CommandNode(name: $0.0, score: $0.1, children: [], flags: []) },
                    pipeTargets: [])
    }

    private func english(_ words: [(String, UInt8)]) throws -> WordDictionary {
        try WordDictionary(entries: words.map { .init(text: $0.0, score: $0.1) }, successors: [:])
    }

    private func engine(tools: [(String, UInt8)]? = nil, words: [(String, UInt8)]? = nil,
                        learned: [(String, UInt32)] = [], filter: TokenFilter = .init()) throws -> PredictorEngine {
        var state = LearnedState.empty
        for (word, count) in learned { state.unigram.record(word, count: count) }
        return PredictorEngine(learned: state, english: try words.map(english), commands: tools.map(tree),
                               filter: filter)
    }

    private func chips(_ e: PredictorEngine, _ line: String) -> [Suggestion] {
        e.suggestions(line: line, lineOptedOut: false)
    }

    private func texts(_ e: PredictorEngine, _ line: String) -> [String] { chips(e, line).map(\.text) }

    private let saturation = log2(65.0)
    private func learnedTerm(_ count: Double) -> Double { log2(1 + count) / saturation }

    // MARK: tool name typos

    func testCommonToolTyposAreCorrected() throws {
        let e = try engine(tools: [("git", 255), ("docker", 200), ("kubectl", 100)])
        let git = chips(e, "gti")
        XCTAssertEqual(git.map(\.text), ["git"])
        XCTAssertEqual(git[0].kind, .correction)
        XCTAssertEqual(git[0].score, 0.7, accuracy: 1e-9)                        // 0.7 * 255/255
        let docker = chips(e, "dokcer")
        XCTAssertEqual(docker.map(\.text), ["docker"])
        XCTAssertEqual(docker[0].score, 0.7 * 200 / 255, accuracy: 1e-9)
        XCTAssertEqual(texts(e, "kubctl"), ["kubectl"])                          // one letter missing
    }

    func testToolTypoNeedsCommandPosition() throws {
        let e = try engine(tools: [("git", 255)])
        XCTAssertEqual(texts(e, "gti"), ["git"], "control: first word")
        XCTAssertEqual(texts(e, "sudo gti"), ["git"], "wrappers are skipped")
        XCTAssertEqual(texts(e, "ls | gti"), ["git"], "after a pipe starts a command")
        XCTAssertEqual(texts(e, "echo hi; gti"), ["git"], "after a separator starts a command")
        XCTAssertEqual(texts(e, "git gti"), [], "an argument is not a command")
        XCTAssertEqual(texts(e, "echo \"gti"), [], "inside quotes is prose")
    }

    func testKnownToolIsNotCorrected() throws {
        let e = try engine(tools: [("git", 255), ("gist", 100)])
        let s = chips(e, "git")
        XCTAssertEqual(s.filter { $0.kind == .correction }, [], "git is a known tool")
    }

    func testToolTypoLengthBoundary() throws {
        let e = try engine(tools: [("git", 255)])
        XCTAssertEqual(chips(e, "gt").filter { $0.kind == .correction }, [], "2 characters: below the floor")
        XCTAssertEqual(texts(e, "gti"), ["git"], "3 characters: searched")
    }

    func testToolTypoOfCapitalizedWord() throws {
        XCTAssertEqual(texts(try engine(tools: [("git", 255)]), "Gti"), ["git"])
    }

    func testDigitsAndPunctuationInToolNames() throws {
        let e = try engine(tools: [("python3", 255), ("docker-compose", 200)])
        XCTAssertEqual(texts(e, "pyhton3"), ["python3"])
        XCTAssertEqual(texts(e, "docker-compse"), ["docker-compose"])
    }

    func testToolTypoKeyboardWeighting() throws {
        // `gtk` (i -> k touch) and `gui` (t -> u, 2.0 keys apart) are both one replacement away.
        let e = try engine(tools: [("git", 255), ("gtk", 200), ("gui", 100)])
        let s = chips(e, "gti")
        // The near tool fixes take both fix slots (slot A `git`, and with no other fix the
        // second near tool fix); `gui` is a far edit, searched only in the ladder's third
        // step, which never runs once a tool fix (plausible) was found.
        XCTAssertEqual(s.map(\.text), ["git", "gtk"])
        XCTAssertEqual(s[1].score, 0.7 * 200 / 255, accuracy: 1e-9)

        // Control: with the far tool alone, the third step runs and offers it as a whole-word
        // fix at 0.7 * 0.4 (2.0 keys apart) * 100/255.
        let far = chips(try engine(tools: [("gui", 100)]), "gti")
        XCTAssertEqual(far.map(\.text), ["gui"])
        XCTAssertEqual(far[0].kind, .correction)
        XCTAssertEqual(far[0].score, 0.7 * 0.4 * 100 / 255, accuracy: 1e-9)
    }

    func testToolCorrectionPassesTheReadTimeFilter() throws {
        let filter = TokenFilter(patterns: TokenFilter.defaultPatterns + [.blocklist(["git"])])
        XCTAssertEqual(texts(try engine(tools: [("git", 255)], filter: filter), "gti"), [])
    }

    // MARK: learned word typos

    func testLearnedWordTypoIsCorrected() throws {
        let e = try engine(learned: [("semicolyn", 8)])
        let s = chips(e, "semicoyln")
        XCTAssertEqual(s.map(\.text), ["semicolyn"])
        XCTAssertEqual(s[0].kind, .correction)
        XCTAssertEqual(s[0].score, 0.7 * learnedTerm(8), accuracy: 1e-9)
    }

    func testLearnedTypoOfCapitalizedTokenFindsTheStoredForm() throws {
        let e = try engine(learned: [("semicolyn", 8)])
        XCTAssertEqual(texts(e, "Semicoyln"), ["semicolyn"])
    }

    func testLearnedWordTypoWorksInAnArgumentPosition() throws {
        let e = try engine(tools: [("git", 255)], learned: [("semicolyn", 8)])
        XCTAssertEqual(texts(e, "git semicoyln"), ["semicolyn"])
    }

    func testLearnedCorrectionIsWeightedByCount() throws {
        let e = try engine(learned: [("rate", 2), ("cate", 2)])
        // `tate`: r touches t, c is 2.06 keys away (factor 0.357, a far edit).
        let s = chips(e, "tate")
        XCTAssertEqual(s.first { $0.text == "rate" }?.score ?? -1, 0.7 * learnedTerm(2), accuracy: 1e-9)
        XCTAssertNil(s.first { $0.text == "cate" }, "far: the ladder's third step never runs after `rate`")
        // With the far literal alone the third step runs and weights it by the key distance.
        let far = chips(try engine(learned: [("cate", 2)]), "tate")
        XCTAssertEqual(far.first { $0.text == "cate" }?.score ?? -1,
                       0.7 * learnedTerm(2) * pow(0.4, 2 * (4.25.squareRoot() - 1.5)), accuracy: 1e-9)
    }

    func testAlreadyLearnedWordIsNotCorrected() throws {
        let e = try engine(learned: [("semicolyn", 8), ("semicolon", 8)])
        XCTAssertEqual(chips(e, "semicolyn").filter { $0.kind == .correction }, [])
    }

    func testEnglishWordIsNotCorrectedToLearnedWord() throws {
        let e = try engine(words: [("cat", 100)], learned: [("car", 8)])
        XCTAssertEqual(chips(e, "cat").filter { $0.kind == .correction }, [])
    }

    func testEnglishAndLearnedCorrectionsMergeByText() throws {
        // `receive` is both an English word and learned: one chip at the higher score.
        let e = try engine(words: [("receive", 150)], learned: [("receive", 60)])
        let s = chips(e, "recieve")
        XCTAssertEqual(s.map(\.text), ["receive"])
        XCTAssertEqual(s[0].score, 0.7 * max(150.0 / 255, learnedTerm(60)), accuracy: 1e-9)
    }

    // MARK: read-time privacy (critical)

    func testExcludedLearnedWordIsNeverOfferedAsACorrection() throws {
        // `mypassword` is excluded by the default patterns (contains `password`). It sits
        // in the learned store here only to prove the READ-time filter holds on its own.
        let e = try engine(learned: [("mypassword", 8), ("myhostname", 8)])
        XCTAssertEqual(texts(e, "myhostnmae"), ["myhostname"], "control: a clean learned word")
        XCTAssertEqual(texts(e, "mypasword"), [], "excluded: not as a correction")
        XCTAssertEqual(texts(e, "mypassowrd"), [], "excluded: not as a correction (transposition)")
    }

    func testBlocklistedLearnedWordIsNeverOfferedAsACorrection() throws {
        let filter = TokenFilter(patterns: TokenFilter.defaultPatterns + [.blocklist(["semicolyn"])])
        let e = try engine(learned: [("semicolyn", 8)], filter: filter)
        XCTAssertEqual(texts(e, "semicoyln"), [])
    }

    func testNoToolOrLearnedCorrectionWhileTypingASecretValue() throws {
        let e = try engine(tools: [("git", 255)], learned: [("semicolyn", 8)])
        XCTAssertEqual(texts(e, "mysql --host semicoyln"), ["semicolyn"], "control: a non-secret flag")
        XCTAssertEqual(texts(e, "mysql --password semicoyln"), [],
                       "the typed token is a secret value: no learned word is offered near it")
        XCTAssertEqual(texts(e, "curl -u semicoyln"), ["semicolyn"], "control: -u alone is not secret")
    }

    func testNoFuzzyPrefixWhileTypingASecretValue() throws {
        let e = try engine(learned: [("hostname1", 8)])
        XCTAssertEqual(texts(e, "ssh --host hotsname"), ["hostname1"], "control")
        XCTAssertEqual(texts(e, "mysql --password hotsname"), [])
    }
}

/// Fuzzy prefix completion: cost bounds and ranking.
final class FuzzyPrefixTests: XCTestCase {
    private func engine(words: [(String, UInt8)], learned: [(String, UInt32)] = [],
                        filter: TokenFilter = .init()) throws -> PredictorEngine {
        var state = LearnedState.empty
        for (word, count) in learned { state.unigram.record(word, count: count) }
        let dict = try WordDictionary(entries: words.map { .init(text: $0.0, score: $0.1) }, successors: [:])
        return PredictorEngine(learned: state, english: dict, commands: nil, filter: filter)
    }

    private let programs: [(String, UInt8)] = [("program", 200), ("programming", 150), ("progress", 120)]

    // MARK: ranking

    func testTransposedPrefixFindsTheWord() throws {
        let e = try engine(words: programs)
        let s = e.suggestions(line: "porgr", lineOptedOut: false)
        XCTAssertEqual(s.map(\.text), ["program", "programming", "progress"])
        XCTAssertTrue(s.allSatisfy { $0.kind == .correction }, "accepting one replaces the typed token")
        XCTAssertEqual(s[0].score, 0.35 * 200 / 255, accuracy: 1e-9)
        XCTAssertEqual(s[1].score, 0.35 * 150 / 255, accuracy: 1e-9)
        XCTAssertEqual(s[2].score, 0.35 * 120 / 255, accuracy: 1e-9)
    }

    func testMissingAndExtraLettersAreFound() throws {
        let e = try engine(words: programs)
        XCTAssertEqual(e.suggestions(line: "prgra", lineOptedOut: false).first?.text, "program", "missing o")
        XCTAssertEqual(e.suggestions(line: "prjgra", lineOptedOut: false).first?.text, "program",
                       "o replaced by j (1.8 keys away, not touching: discounted but found)")
        XCTAssertEqual(e.suggestions(line: "prxgra", lineOptedOut: false), [],
                       "o replaced by x (5.9 keys away, the 0.05 floor): sorted last and cut by the variant cap")
        XCTAssertEqual(e.suggestions(line: "proogra", lineOptedOut: false).first?.text, "program", "extra o")
    }

    func testFuzzyIsBelowAWholeWordCorrectionAndAnOrdinaryCompletion() throws {
        let w = RankingWeights()
        XCTAssertLessThan(w.fuzzyPrefix, w.correction)
        XCTAssertLessThan(w.fuzzyPrefix, w.english)
    }

    func testKeyboardNeighborReplacementOutranksADistantOne() throws {
        // `tat` -> `rat` (touch) -> `rates`; `tat` -> `cat` (no touch) -> `cates`.
        let e = try engine(words: [("cates", 100), ("rates", 100)])
        let s = e.suggestions(line: "tat", lineOptedOut: false)
        XCTAssertEqual(s.map(\.text), ["rates", "cates"], "alphabetical order would put cates first")
        XCTAssertEqual(s[0].score, 0.35 * 100 / 255, accuracy: 1e-9)
        // t -> c: 2.06 keys apart, factor 0.4^(2 x 0.56).
        XCTAssertEqual(s[1].score, 0.35 * pow(0.4, 2 * (4.25.squareRoot() - 1.5)) * 100 / 255, accuracy: 1e-9)
    }

    func testLearnedWordsAreFuzzyCompleted() throws {
        let e = try engine(words: [("cat", 10)], learned: [("hostname1", 8)])
        let s = e.suggestions(line: "hotsname", lineOptedOut: false)
        XCTAssertEqual(s.map(\.text), ["hostname1"])
        XCTAssertEqual(s[0].score, 0.35 * log2(9.0) / log2(65.0), accuracy: 1e-9)
    }

    // MARK: when it runs

    func testRunsEvenWhenOrdinaryCompletionsAreEnough() throws {
        let e = try engine(words: programs + [("programmer", 100)])
        // D4: `progra` completes to three words and the fuzzy search still runs on the
        // keystroke, so `progress` (through `progr`, the extra vowel `a` removed) joins them;
        // the ordinary completions keep the lead.
        let s = e.suggestions(line: "I think progra", lineOptedOut: false)
        XCTAssertEqual(s.map(\.text), ["program", "programming", "programmer", "progress"])
        XCTAssertEqual(s.map(\.kind), [.completion, .completion, .completion, .correction])
        XCTAssertEqual(s[3].score, 0.35 * 120 / 255, accuracy: 1e-9)
    }

    func testCommandLineWithEnoughCompletionsGetsNoFuzzyChips() throws {
        let e = try engine(words: programs + [("programmer", 100)])
        // Not prose (`progra` alone is an undecided line): three ordinary completions keep
        // the strip, so `progress` is not offered.
        let s = e.suggestions(line: "progra", lineOptedOut: false)
        XCTAssertEqual(s.map(\.text), ["program", "programming", "programmer"])
        // Below the gate (two completions) the fuzzy chip still fills the strip.
        let sparse = try engine(words: programs)
        XCTAssertTrue(sparse.suggestions(line: "progra", lineOptedOut: false).map(\.text).contains("progress"))
    }

    func testAgentPromptLineKeepsFuzzyChips() throws {
        let e = try engine(words: programs + [("programmer", 100)])
        // The same token as the command-line gate test, forced to prose (an AI agent's
        // prompt): the fuzzy chip is offered again.
        let s = e.suggestions(line: "progra", lineOptedOut: false, forceProse: true)
        XCTAssertEqual(s.map(\.text), ["program", "programming", "programmer", "progress"])
    }

    func testRunsWhenFewerThanThreeCompletions() throws {
        let e = try engine(words: programs)
        // `progra` completes to two words (program, programming); the third slot is fuzzy.
        let s = e.suggestions(line: "progra", lineOptedOut: false)
        XCTAssertEqual(s.map(\.text), ["program", "programming", "progress"])
        XCTAssertEqual(s.map(\.kind), [.completion, .completion, .correction])
        XCTAssertEqual(s[2].score, 0.35 * 120 / 255, accuracy: 1e-9)
    }

    func testNotForAFinishedWord() throws {
        let e = try engine(words: [("cat", 100), ("car", 100), ("can", 100)])
        XCTAssertEqual(e.suggestions(line: "cat", lineOptedOut: false), [])
    }

    func testPrefixLengthBoundary() throws {
        let e = try engine(words: programs)
        XCTAssertEqual(e.suggestions(line: "rp", lineOptedOut: false), [], "2 characters: below the floor")
        XCTAssertEqual(e.suggestions(line: "rpo", lineOptedOut: false).map(\.text),
                       ["program", "programming", "progress"], "3 characters: searched (rpo -> pro)")
    }

    func testResultsAreCapped() throws {
        var words = programs
        for i in 0..<10 { words.append(("progx\(i)", 250)) }
        let e = try engine(words: words)
        let s = e.suggestions(line: "rpo", lineOptedOut: false)
        XCTAssertEqual(s.count, FuzzyPrefix.maxResults)
        XCTAssertEqual(FuzzyPrefix.maxResults, 3)
    }

    // MARK: cost bound

    func testVariantCapIsPinned() {
        XCTAssertEqual(FuzzyPrefix.maxVariants, 256)
        XCTAssertEqual(FuzzyPrefix.variants(of: "abcdefghijklmnopqrst").count, 256,
                       "a long word is cut to the cap")
        XCTAssertEqual(FuzzyPrefix.variants(of: String(repeating: "x", count: 200)).count, 256)
    }

    func testShortWordsAreNotCutAndAreOrderedLikeliestFirst() {
        let variants = FuzzyPrefix.variants(of: "abcdefg")      // 7 letters
        XCTAssertLessThan(variants.count, 400)
        XCTAssertGreaterThan(variants.count, 200)
        let kinds = variants.map(\.kind)
        // Transpositions first, all six of them.
        XCTAssertEqual(Array(kinds.prefix(6)), Array(repeating: EditKind.transposition, count: 6))
        // Factor never rises; among equal factors the kind order never goes back.
        for (a, b) in zip(variants, variants.dropFirst()) {
            XCTAssertGreaterThanOrEqual(a.factor, b.factor, "\(a.text) before \(b.text)")
            if a.factor == b.factor {
                XCTAssertLessThanOrEqual(a.kind.order, b.kind.order, "\(a.text) before \(b.text)")
            }
        }
        // No far edit before any near one.
        let firstFar = kinds.firstIndex { !$0.isNear } ?? kinds.count
        let lastNear = kinds.lastIndex { $0.isNear } ?? -1
        XCTAssertGreaterThan(firstFar, lastNear)
    }

    func testFarExtraKeyRepairsSortBelowNearInsertions() throws {
        // `abcd` (207 variants, under the cap): deleting `b` (neighbours a and c, nearest
        // c at 2.0) is far (0.4).
        let variants = FuzzyPrefix.variants(of: "abcd")
        XCTAssertEqual(variants.count, 207)
        let farDeletion = try XCTUnwrap(variants.firstIndex { $0.text == "acd" })
        XCTAssertEqual(variants[farDeletion].kind, .deletion(factor: 0.4))
        let lastInsertion = try XCTUnwrap(variants.lastIndex { $0.kind == .insertion })
        XCTAssertGreaterThan(farDeletion, lastInsertion)
    }

    func testLearnedKeySlipMovesItsVariantFirst() throws {
        let plain = FuzzyPrefix.variants(of: "dhat")
        XCTAssertEqual(plain.first, EditVariant(text: "hdat", kind: .transposition), "control")
        let slips = KeySlips(terms: [("w", "d", 1.0)])
        let lifted = FuzzyPrefix.variants(of: "dhat", keySlips: slips)
        let first = try XCTUnwrap(lifted.first)
        XCTAssertEqual(first.text, "what")
        XCTAssertEqual(first.factor, 1.25, accuracy: 1e-12)
        XCTAssertEqual(Set(lifted.map(\.text)), Set(plain.map(\.text)), "reordered, never widened")
    }

    func testVariantsRespectLengthAndShapeRules() {
        XCTAssertEqual(FuzzyPrefix.variants(of: "ab"), [], "below the typed-length floor")
        for typed in ["abc", "porgr", "abcdefgh"] {
            for variant in FuzzyPrefix.variants(of: typed) {
                XCTAssertGreaterThanOrEqual(variant.text.count, FuzzyPrefix.minVariantLength, variant.text)
                XCTAssertNotEqual(variant.text, typed)
                XCTAssertFalse(variant.text.hasPrefix(typed), "\(variant.text): plain completion covers this")
            }
        }
    }

    func testVariantsContainNoDuplicates() {
        let variants = FuzzyPrefix.variants(of: "aabbcc").map(\.text)
        XCTAssertEqual(variants.count, Set(variants).count)
    }

    // MARK: privacy (critical)

    func testExcludedLearnedWordIsNeverFuzzyCompleted() throws {
        // `mypassworddb` contains `password`; `mypasswrod` reaches it through `mypassword`.
        let e = try engine(words: [("cat", 10)], learned: [("mypassworddb", 8), ("hostname1", 8)])
        XCTAssertEqual(e.suggestions(line: "hotsname", lineOptedOut: false).map(\.text), ["hostname1"],
                       "control: a clean learned word")
        XCTAssertEqual(e.suggestions(line: "mypasswrod", lineOptedOut: false), [])
    }

    func testExcludedEnglishWordIsNeverFuzzyCompleted() throws {
        let filter = TokenFilter(patterns: TokenFilter.defaultPatterns + [.blocklist(["program"])])
        let e = try engine(words: programs, filter: filter)
        XCTAssertEqual(e.suggestions(line: "porgr", lineOptedOut: false).map(\.text),
                       ["programming", "progress"])
    }

    func testExcludedWordsDoNotUseUpTheResultCap() throws {
        let filter = TokenFilter(patterns: TokenFilter.defaultPatterns + [.blocklist(["progx0", "progx1", "progx2"])])
        var words = programs
        for i in 0..<3 { words.append(("progx\(i)", 255)) }
        let e = try engine(words: words, filter: filter)
        XCTAssertEqual(e.suggestions(line: "rpo", lineOptedOut: false).map(\.text),
                       ["program", "programming", "progress"])
    }
}
