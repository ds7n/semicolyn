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

    static func dictionaries() throws -> (english: WordDictionary, commands: CommandTree) {
        (try XCTUnwrap(english), try XCTUnwrap(commands))
    }
}

/// The state with `literals` stored as learned unigram literals (count 2 each).
private func learned(_ literals: [String]) -> LearnedState {
    var state = LearnedState.empty
    for word in literals { state.unigram.record(word, count: 2) }
    return state
}

private func sources(english: WordDictionary?, commands: CommandTree?, learned: LearnedState = .empty) -> RankingSources {
    RankingSources(english: english, englishTrigrams: nil, commands: commands, learned: learned,
                   screen: OutputHarvest(), filter: TokenFilter(), weights: RankingWeights())
}

/// The verdict on the token at the end of `line`, in the position and line kind the ranker
/// gives it.
private func verdict(onLine line: String, _ sources: RankingSources) -> WordVerdict {
    let ctx = lineContext(line: line) { sources.commands?.isKnownTool($0) ?? false }
    var cost = SearchCost()
    return wordVerdict(lookupWord(fromToken: ctx.currentToken).word,
                       commandPosition: ctx.segmentWords.isEmpty && !ctx.inQuotes,
                       proseLine: ctx.kind == .prose, sources: sources, cost: &cost)
}

/// The word verdict (plan 3.3), on the shipped dictionary and at its constant boundaries.
final class WordVerdictTests: XCTestCase {
    func testShippedDictionaryVerdicts() throws {
        let d = try Shipped.dictionaries()
        let s = sources(english: d.english, commands: d.commands)
        // Prose line, so tools and learned literals do not settle the token by themselves.
        for token in ["tge", "teh", "thw", "hte", "rhe"] {
            XCTAssertEqual(verdict(onLine: "I think \(token)", s), .typo(correction: "the"), token)
        }
        XCTAssertEqual(verdict(onLine: "I think adn", s), .typo(correction: "and"))
        XCTAssertEqual(verdict(onLine: "I think truely", s), .typo(correction: "truly"), "extra vowel")
        XCTAssertEqual(verdict(onLine: "I think dhat", s), .typo(correction: "that"), "far edit, 225 x 0.574 = 129")
        XCTAssertEqual(verdict(onLine: "I think the", s), .word)
        XCTAssertEqual(verdict(onLine: "I think wand", s), .word, "78: over the floor")
        for token in ["kube", "phe", "ewr", "bhi", "adt", "gti"] {
            XCTAssertEqual(verdict(onLine: "I think \(token)", s), .weak, token)
        }
        XCTAssertEqual(verdict(onLine: "I think sunflowr", s), .unknown(nearest: "sunflower"), "77 < 120")
        XCTAssertEqual(verdict(onLine: "git", s), .word)
    }

    func testKnownToolIsAWordOnCommandLinesAndAConfidentTypoOffPositionInProse() throws {
        // `tye` is a known tool (score 32) and an English entry (49) one slip from `the`.
        let d = try Shipped.dictionaries()
        let s = sources(english: d.english, commands: d.commands)
        XCTAssertEqual(verdict(onLine: "I think tye", s), .typo(correction: "the"), "prose, not command position")
        XCTAssertEqual(verdict(onLine: "echo tye", s), .word, "D11: command line, any position")
        XCTAssertEqual(verdict(onLine: "tye", s), .word, "command position")
        XCTAssertEqual(verdict(onLine: "sudo tye", s), .word, "after a wrapper")
        XCTAssertEqual(verdict(onLine: "ls | tye", s), .word, "after a pipe")
        XCTAssertEqual(verdict(onLine: "git init", s), .word, "D11: `init` keeps its own meaning")
        XCTAssertEqual(verdict(onLine: "man sed", s), .word)
    }

    func testLearnedLiteralIsAWordOnCommandLinesButATypoInProse() throws {
        let d = try Shipped.dictionaries()
        let s = sources(english: d.english, commands: d.commands, learned: learned(["rhe", "teh", "gco", "gti"]))
        XCTAssertEqual(verdict(onLine: "I think rhe", s), .typo(correction: "the"))
        XCTAssertEqual(verdict(onLine: "I think teh", s), .typo(correction: "the"))
        XCTAssertEqual(verdict(onLine: "echo rhe", s), .word)
        XCTAssertEqual(verdict(onLine: "echo teh", s), .word)
        XCTAssertEqual(verdict(onLine: "gco", s), .word, "a learned alias in command position")
        XCTAssertEqual(verdict(onLine: "I think gco", s), .typo(correction: "go"))
        XCTAssertEqual(verdict(onLine: "gti", s), .word, "learned")
        XCTAssertEqual(verdict(onLine: "I think gti", s), .word, "its dictionary verdict is .weak, not .typo")
        // Control: the same tokens unlearned on a command line.
        let bare = sources(english: d.english, commands: d.commands)
        XCTAssertEqual(verdict(onLine: "echo rhe", bare), .typo(correction: "the"))
        XCTAssertEqual(verdict(onLine: "gco", bare), .typo(correction: "go"))
    }

    private func fixture(_ words: [(String, UInt8)]) throws -> RankingSources {
        let dict = try WordDictionary(entries: words.map { ScoredWord(text: $0.0, score: $0.1) }, successors: [:])
        return sources(english: dict, commands: nil)
    }

    func testFloorAndMarginBoundaries() throws {
        XCTAssertEqual(WordVerdict.realWordFloor, 55)
        XCTAssertEqual(WordVerdict.typoMargin, 120)
        XCTAssertEqual(verdict(onLine: "I think tge", try fixture([("the", 255), ("tge", 54)])), .typo(correction: "the"))
        XCTAssertEqual(verdict(onLine: "I think tge", try fixture([("the", 255), ("tge", 55)])), .word, "floor")
        XCTAssertEqual(verdict(onLine: "I think tge", try fixture([("the", 174), ("tge", 54)])), .typo(correction: "the"),
                       "margin exactly 120")
        XCTAssertEqual(verdict(onLine: "I think tge", try fixture([("the", 173), ("tge", 54)])), .weak, "margin 119")
        XCTAssertEqual(verdict(onLine: "I think rhe", try fixture([("the", 120)])), .typo(correction: "the"))
        XCTAssertEqual(verdict(onLine: "I think rhe", try fixture([("the", 119)])), .unknown(nearest: "the"))
    }

    func testShortAndNonLetterTokens() throws {
        let s = try fixture([("of", 250), ("on", 200)])
        XCTAssertEqual(verdict(onLine: "I think of", s), .word, "2 letters, an entry")
        XCTAssertEqual(verdict(onLine: "I think og", s), .unknown(nearest: nil), "2 letters, no entry, no search")
        XCTAssertEqual(verdict(onLine: "I think o-n", s), .unknown(nearest: nil), "not letters only")
    }

    func testInternalSpellingOverloadHasNoDictionaryWordGuard() throws {
        let dict = try WordDictionary(entries: [ScoredWord(text: "cat", score: 100), ScoredWord(text: "car", score: 150)],
                                      successors: [:])
        XCTAssertEqual(spellingCorrections(for: "cat", in: dict, limit: 5), [], "public: a word gets no fix")
        var cost = SearchCost()
        XCTAssertEqual(spellingCorrections(for: "cat", in: dict, limit: 5, cost: &cost),
                       [ScoredWord(text: "car", score: 150)], "internal: the verdict decides, not a guard")
    }
}

/// Typo search on every keystroke (D4), the command-position fix slots, and the widening
/// ladder (D10) with its two-slip (D8) and far steps, on the shipped dictionaries.
final class TypoLadderTests: XCTestCase {
    private func englishEngine(learned state: LearnedState = .empty) throws -> PredictorEngine {
        PredictorEngine(learned: state, english: try Shipped.dictionaries().english, commands: nil)
    }

    private func fullEngine(learned state: LearnedState = .empty) throws -> PredictorEngine {
        let d = try Shipped.dictionaries()
        return PredictorEngine(learned: state, english: d.english, commands: d.commands)
    }

    private func chips(_ e: PredictorEngine, _ line: String) -> [Suggestion] {
        e.suggestions(line: line, lineOptedOut: false, limit: 100)
    }

    private func chip(_ s: [Suggestion], _ text: String) -> Suggestion? { s.first { $0.text == text } }

    // MARK: always on (D4)

    func testSearchRunsWhateverTheCompletionCount() throws {
        let e = try englishEngine()
        let thr = chips(e, "I think thr")   // prose: a command line gates fuzzy at 3+ completions
        XCTAssertEqual(chip(thr, "three")?.kind, .completion)
        XCTAssertEqual(chip(thr, "they")?.kind, .correction, "fuzzy through `the`, beside 3+ completions")
        XCTAssertEqual(chip(thr, "they")?.score ?? -1, 0.35 * 203 / 255, accuracy: 1e-9)
        XCTAssertEqual(chips(e, "th").filter { $0.kind == .correction }, [], "2 letters (D6): no search")
        XCTAssertEqual(chip(chips(e, "tge"), "the")?.kind, .correction, "`TGE` is an entry, but junk")
    }

    func testWeakTokensAreSearched() throws {
        let e = try englishEngine()
        let ewr = chips(e, "I think ewr")
        XCTAssertEqual(chip(ewr, "ear")?.score ?? -1, 0.7 * 122 / 255, accuracy: 1e-9)
        XCTAssertEqual(chip(ewr, "were")?.score ?? -1, 0.35 * 198 / 255, accuracy: 1e-9)
        XCTAssertEqual(chip(chips(e, "I think bhi"), "building")?.score ?? -1, 0.35 * 155 / 255, accuracy: 1e-9)
        let adt = chips(e, "I think adt")
        XCTAssertEqual(chip(adt, "art")?.score ?? -1, 0.7 * 155 / 255, accuracy: 1e-9)
        XCTAssertEqual(chip(adt, "Act")?.score ?? -1, 0.7 * 154 / 255, accuracy: 1e-9, "prose: no fix slots")
    }

    // MARK: command-position fix slots

    func testToolFixTakesSlotAAndTheBestEnglishFixSlotBHalvedForAWeakToken() throws {
        let gti = chips(try fullEngine(), "gti")
        // `gti` has 3+ ordinary completions and is no confident typo, so on this command
        // line only near tool fixes compete: slot B goes to the second tool fix `gt`, and
        // the junk English fix `ti` is not offered.
        XCTAssertEqual(Array(gti.prefix(3).map(\.text)), ["git", "GTI", "gt"])
        XCTAssertEqual(Array(gti.prefix(3).map(\.kind)), [.correction, .completion, .correction])
        XCTAssertEqual(gti[0].score, 0.7 * 73 / 255, accuracy: 1e-9, "the tool's score")
        XCTAssertEqual(gti[1].score, 45.0 / 255, accuracy: 1e-9)
        XCTAssertEqual(gti[2].score, 0.7 * 32 / 255, accuracy: 1e-9, "the second tool fix")
        XCTAssertNil(chip(gti, "ti"))
        XCTAssertNil(chip(gti, "GI"))
        XCTAssertNil(chip(gti, "GT"))

        let learnedGti = chips(try fullEngine(learned: learned(["gti"])), "gti")
        XCTAssertEqual(Array(learnedGti.prefix(2).map(\.text)), ["git", "GTI"], "a learned literal: tool fix still")
        XCTAssertEqual(learnedGti[0].score, 0.7 * 73 / 255, accuracy: 1e-9)

        let adt = chips(try fullEngine(), "adt")
        XCTAssertEqual(adt.first?.text, "art")
        XCTAssertEqual(adt.first?.score ?? -1, 0.5 * 0.7 * 155 / 255, accuracy: 1e-9)
        XCTAssertEqual(chip(adt, "act")?.score ?? -1, 0.7 * 32 / 255, accuracy: 1e-9)
        XCTAssertNil(chip(adt, "Act"), "slot B holds one English fix")
    }

    func testConfidentTypoKeepsFullWeightAndAToolTextTakesItsHigherScore() throws {
        let igt = chips(try fullEngine(), "igt")
        XCTAssertEqual(igt.first?.text, "it")
        XCTAssertEqual(igt.first?.score ?? -1, 0.7 * 219 / 255, accuracy: 1e-9)
        XCTAssertEqual(chip(igt, "git")?.score ?? -1, 0.7 * 75 / 255, accuracy: 1e-9, "English 75 over tool 73")
        XCTAssertNil(chip(igt, "IG"))

        let cuel = chips(try fullEngine(), "cuel")
        XCTAssertEqual(chip(cuel, "fuel")?.score ?? -1, 0.7 * 133 / 255, accuracy: 1e-9)
        XCTAssertEqual(chip(cuel, "curl")?.score ?? -1, 0.7 * 104 / 255, accuracy: 1e-9)
        XCTAssertNil(chip(cuel, "cruel"))

        let teh = chips(try fullEngine(), "Teh")
        XCTAssertEqual(teh.first?.text, "The")
        XCTAssertEqual(teh.first?.score ?? -1, 0.7, accuracy: 1e-9)
        XCTAssertEqual(chip(teh, "feh")?.score ?? -1, 0.7 * 1 / 255, accuracy: 1e-9, "slot A: the tool fix")
    }

    // MARK: ladder (D10)

    func testTwoTouchingSlipsAreTheSecondStep() throws {
        let e = try englishEngine()
        XCTAssertEqual(chip(chips(e, "wgwre"), "where")?.score ?? -1, 0.7 * 109 / 255, accuracy: 1e-9,
                       "182 x 0.6 rounds to 109")
        let ehwre = chips(e, "ehwre")
        XCTAssertNotNil(chip(ehwre, "where"))
        XCTAssertNotNil(chip(ehwre, "share"))
        var cost = SearchCost()
        let oneSlip = englishOneSlipFixes(for: "ehwre", in: try Shipped.dictionaries().english, cost: &cost)
        XCTAssertEqual(oneSlip.first { $0.text.lowercased() == "ehre" }?.isNear, false,
                       "control: a far one-slip fix exists")
        XCTAssertNil(ehwre.first { $0.text.lowercased() == "ehre" }, "step 3 never runs after a plausible step 2")
        let thwre = chips(e, "thwre")
        XCTAssertNotNil(chip(thwre, "there"))
        XCTAssertNil(chip(thwre, "where"), "one slip found `there`: no step 2")
        let phwre = chips(e, "phwre")
        XCTAssertNotNil(chip(phwre, "PHARE"), "one touching slip, junk (27): steps 2 and 3 run")
        XCTAssertNil(chip(phwre, "where"), "one far plus one touching slip is in no step")
    }

    func testStopRuleAndOverallFixCap() throws {
        let e = try englishEngine()
        let rrrm = chips(e, "I think rrrm")
        XCTAssertEqual(chip(rrrm, "term")?.score ?? -1, 0.7 * 94 / 255, accuracy: 1e-9, "156 x 0.6")
        XCTAssertEqual(chip(rrrm, "Derm")?.score ?? -1, 0.7 * 20 / 255, accuracy: 1e-9)
        XCTAssertNil(chip(rrrm, "RRM"), "step-1 junk drops out of the overall 2-fix cap")
        let giom = chips(e, "I think giom")
        XCTAssertEqual(chip(giom, "film")?.score ?? -1, 0.7 * 89 / 255, accuracy: 1e-9, "148 x 0.6")
        XCTAssertEqual(chip(giom, "boom")?.score ?? -1, 0.7 * 66 / 255, accuracy: 1e-9)
    }

    func testTheVerdictsFarCorrectionJoinsStepOne() throws {
        let dhat = chips(try englishEngine(), "dhat")
        XCTAssertEqual(chip(dhat, "that")?.score ?? -1, 0.7 * 129 / 255, accuracy: 1e-9)
        XCTAssertEqual(chip(dhat, "chat")?.score ?? -1, 0.7 * 112 / 255, accuracy: 1e-9)
    }

    func testTwoSlipsNeedFourLetters() throws {
        let e = try englishEngine()
        XCTAssertNotNil(chip(chips(e, "rhqt"), "that"), "4 letters")
        XCTAssertTrue(twoSlipVariants(of: "wvk").contains { $0.text == "who" }, "control: two touching slips")
        XCTAssertNil(chip(chips(e, "wvk"), "who"), "3 letters: no step 2")
    }

    func testFarSlipIsTheThirdStep() throws {
        XCTAssertEqual(chip(chips(try englishEngine(), "tpeir"), "their")?.score ?? -1, 0.7 * 10 / 255,
                       accuracy: 1e-9, "198 x 0.05 rounds to 10")
    }

    func testNoWideningNearASecretValue() throws {
        let e = try englishEngine()
        XCTAssertNotNil(chip(chips(e, "echo wgwre"), "where"), "control")
        XCTAssertEqual(chips(e, "--password wgwre"), [])
        XCTAssertEqual(chips(e, "curl -H \"Authorization: Bearer wgwre"), [], "credential after an auth scheme")
    }

    func testSettledWordWithNothingToOfferLeavesTheStripEmpty() throws {
        let dict = try WordDictionary(entries: [ScoredWord(text: "cat", score: 100), ScoredWord(text: "vat", score: 100)],
                                      successors: [:])
        let e = PredictorEngine(learned: .empty, english: dict, commands: nil)
        XCTAssertEqual(e.suggestions(line: "I think cat", lineOptedOut: false), [], "no `vat` although c/v touch")
        XCTAssertEqual(e.suggestions(line: "I think cqt", lineOptedOut: false).map(\.text), ["cat"],
                       "control: a typo gets its one-slip fix")
    }

    // MARK: static split (A9)

    func testLearnedKeySlipNeverMovesAFarEditIntoAnEarlierStep() throws {
        let english = try Shipped.dictionaries().english
        let s = sources(english: english, commands: nil)
        let slips = KeySlips(terms: [("w", "d", 1.0)])
        let ctx = lineContext(line: "dhat") { _ in false }
        var cost = SearchCost()
        let fixes = englishOneSlipFixes(for: "dhat", in: english, keySlips: slips, cost: &cost)
        let what = try XCTUnwrap(fixes.first { $0.text == "what" })
        XCTAssertFalse(what.isNear, "static: far")
        XCTAssertGreaterThan(what.score, fixes.first { $0.text == "that" }?.score ?? 255, "control: lifted past `that`")
        let search = TypoSearch(typed: "dhat", ctx: ctx, sources: s, scope: nil, completionsFolded: [],
                                commandPosition: true, toolFixes: false, keySlips: slips)
        let pool = search.ladder(verdict: .typo(correction: "that"), englishFixes: fixes, plausibleCompletion: false,
                                 cost: &cost)
        let chips = typoChips(pool, search: search, verdict: .typo(correction: "that"), completionTexts: [])
        XCTAssertNotNil(chips.first { $0.text == "that" })
        XCTAssertNil(chips.first { $0.text == "what" }, "a far edit stays in step 3, which never runs here")
    }
}

/// Secret positions judged on raw words (plan 3.4, A5).
final class SecretReachTests: XCTestCase {
    private func reach(_ line: String, back: Int) -> Bool {
        isInSecretReach(lineContext(line: line) { _ in false }, back: back)
    }

    func testTokenBeingTyped() {
        XCTAssertTrue(reach("mysql --password ", back: 0))
        XCTAssertTrue(reach("curl -H \"Authorization: Bearer ", back: 0), "two deep, header kept raw")
        XCTAssertFalse(reach("vault token ", back: 0), "`token` is a scheme, `vault` no header")
        XCTAssertFalse(reach("echo ", back: 0))
    }

    func testPreviousWord() {
        XCTAssertTrue(reach("--password thw ", back: 1))
        XCTAssertFalse(reach("echo thw ", back: 1))
        XCTAssertFalse(reach("thw", back: 1), "nothing before the segment start")
    }

    func testSecondPreviousWord() {
        XCTAssertTrue(reach("--password thw x ", back: 2))
        XCTAssertTrue(reach("curl -H \"Authorization: Bearer thw x ", back: 2), "needs the 4th raw word")
        XCTAssertFalse(reach("echo thw x ", back: 2))
        XCTAssertFalse(reach("--password thw x ", back: 3), "only 0...2")
    }

    func testRecentRawWordsKeepTheTypedFormsOfTheLastFour() {
        let ctx = lineContext(line: "sudo curl -H \"Authorization: Bearer abc") { _ in false }
        XCTAssertEqual(ctx.recentRawWords, ["curl", "-H", "\"Authorization:", "Bearer"])
        XCTAssertEqual(ctx.previousWord, "Bearer")
        XCTAssertEqual(lineContext(line: "ls | grep x ") { _ in false }.recentRawWords, ["grep", "x"], "last segment")
        XCTAssertEqual(lineContext(line: "") { _ in false }.recentRawWords, [])
    }
}

/// Two-slip variants (D8): touching keys only, capped, reordered but never widened by
/// learned key slips.
final class TwoSlipVariantTests: XCTestCase {
    func testSizesAndCap() {
        let wgwre = twoSlipVariants(of: "wgwre")
        XCTAssertEqual(wgwre.count, 208)
        XCTAssertTrue(wgwre.contains { $0.text == "where" })
        XCTAssertTrue(wgwre.allSatisfy { $0.factor == 0.6 })
        let uncapped = twoSlipVariants(of: "asdfghjklasd", limit: .max)
        XCTAssertEqual(uncapped.count, 2_367)
        let capped = twoSlipVariants(of: "asdfghjklasd")
        XCTAssertEqual(capped.count, 1_024)
        XCTAssertEqual(capped, Array(uncapped.prefix(1_024)), "the last position pairs go first")
        XCTAssertEqual(twoSlipVariants(of: "-a-"), [], "a non-letter position has no touching keys")
    }

    func testLearnedSlipsReorderButNeverWiden() throws {
        let plain = twoSlipVariants(of: "rhqt")
        let far = twoSlipVariants(of: "rhqt", keySlips: KeySlips(terms: [("p", "t", 1.0)]))
        XCTAssertEqual(Set(far.map(\.text)), Set(plain.map(\.text)), "`p` does not touch `t`: not added")
        XCTAssertEqual(far, plain)
        // `f` touches `r`: a learned (f, r) slip moves it first among `r`'s keys and lifts it.
        let touching = twoSlipVariants(of: "rhqt", keySlips: KeySlips(terms: [("f", "r", 1.0)]))
        XCTAssertEqual(Set(touching.map(\.text)), Set(plain.map(\.text)))
        XCTAssertEqual(plain.first?.text.first, "d", "control: alphabetical")
        let first = try XCTUnwrap(touching.first)
        XCTAssertEqual(first.text.first, "f")
        XCTAssertEqual(first.factor, 0.6 * 1.25, accuracy: 1e-12)
    }
}

/// The command tree's prefix indexes and once-per-pass scope (critique-3 C1, P1), and the
/// learned prefix probe.
final class CommandScopeTests: XCTestCase {
    private func f(_ s: String, _ n: UInt8) -> ScoredWord { ScoredWord(text: s, score: n) }

    /// Today's public `candidates` lists, captured from the linear-scan tree before the
    /// index and scope replaced it.
    func testPublicCandidatesReturnTheCapturedLists() throws {
        let tree = try Shipped.dictionaries().commands
        func c(_ words: [String], _ typed: String, pipe: Bool = false) -> [ScoredWord] {
            tree.candidates(segmentWords: words, typed: typed, afterPipe: pipe, limit: 20)
        }
        XCTAssertEqual(c(["npm"], "ins"), [f("install", 187), f("install-clean", 161), f("install-ci-test", 1),
                                           f("install-test", 1)])
        XCTAssertEqual(c(["tmux"], "att"), [f("attach", 255), f("attach-session", 255)])
        XCTAssertEqual(c(["git", "stash"], "a"), [f("apply", 255)])
        XCTAssertEqual(c(["git"], "-"), [
            f("--all", 255), f("-m", 212), f("--verbose", 201), f("--prefix", 188), f("--since", 173),
            f("--start", 173), f("-d", 173), f("-a", 156), f("--addworkspace", 134), f("--config", 134),
            f("--force", 134), f("--help", 134), f("--mode", 134), f("--name-only", 134), f("--quiet", 134),
            f("-b", 134), f("-p", 134), f("-r", 134), f("-s", 134), f("--amend", 107)])
        XCTAssertEqual(c([], "gi"), [
            f("git", 73), f("gibo", 32), f("gif2webp", 32), f("gifdiff", 32), f("gifsicle", 32), f("giftopnm", 32),
            f("gimp", 32), f("gist", 32), f("git-imerge", 32), f("github-label-sync", 32), f("gitk", 32),
            f("gitlab", 32), f("gitlab-ctl", 32), f("gitlab-runner", 32), f("gitleaks", 32), f("gitlint", 32),
            f("gitmoji", 32), f("gitsome", 32), f("gitstats", 32), f("gitui", 32)])
        XCTAssertEqual(c(["grep", "x"], "-"), [f("-i", 255), f("--binary-files", 161), f("--color", 161), f("-r", 161),
                                               f("-v", 161), f("--help", 1)], "P1: a positional argument keeps flags")
        XCTAssertEqual(c([], "gr", pipe: true), [
            f("grep", 255), f("groff", 152), f("graphml2gv", 66), f("grim", 25), f("gradle", 16), f("grap", 16),
            f("grex", 16), f("grip", 16), f("groupadd", 16), f("groupdel", 16), f("groupmod", 16), f("groups", 16),
            f("growpart", 16), f("grpcurl", 16), f("grub-bios-setup", 16), f("grub-editenv", 16), f("grub-file", 16),
            f("grub-install", 16), f("grub-mkconfig", 16), f("grub-reboot", 16)])
        XCTAssertEqual(c(["git", "checkout"], ""), [f("-b", 255), f("--track", 161)])
    }

    func testScopeResolvesOnceAndChargesAProbePerWord() throws {
        let tree = try Shipped.dictionaries().commands
        var cost = SearchCost()
        let unknown = tree.scope(segmentWords: ["I"], afterPipe: false, cost: &cost)
        XCTAssertEqual(unknown.position, .none)
        XCTAssertEqual(cost, SearchCost(variantsProbed: 1, entriesScanned: 0))
        XCTAssertFalse(unknown.hasEntry(withFoldedPrefix: "thr", cost: &cost))
        XCTAssertEqual(cost, SearchCost(variantsProbed: 1, entriesScanned: 0), "scope none: probes are free")

        cost = SearchCost()
        let npm = tree.scope(segmentWords: ["npm"], afterPipe: false, cost: &cost)
        XCTAssertEqual(npm.candidates(typed: "", limit: .max, scanned: &cost.entriesScanned).count, 88)
        XCTAssertTrue(npm.hasEntry(withFoldedPrefix: "ins", cost: &cost))
        XCTAssertFalse(npm.hasEntry(withFoldedPrefix: "isn", cost: &cost))
        XCTAssertEqual(cost, SearchCost(variantsProbed: 3, entriesScanned: 88))

        cost = SearchCost()
        let stash = tree.scope(segmentWords: ["git", "stash"], afterPipe: false, cost: &cost)
        XCTAssertEqual(cost.variantsProbed, 2)
        XCTAssertEqual(stash.candidates(typed: "", limit: .max, scanned: &cost.entriesScanned).count, 11)

        let checkout = tree.scope(segmentWords: ["git", "checkout"], afterPipe: false, cost: &cost)
        XCTAssertEqual(checkout.candidates(typed: "", limit: .max, scanned: &cost.entriesScanned).map(\.text),
                       ["-b", "--track"], "a node without children lists its flags")
        XCTAssertFalse(checkout.hasEntry(withFoldedPrefix: "ch", cost: &cost))

        let positional = tree.scope(segmentWords: ["grep", "x"], afterPipe: false, cost: &cost)
        guard case .flagsOnly = positional.position else { return XCTFail("\(positional.position)") }
        XCTAssertEqual(positional.candidates(typed: "co", limit: .max, scanned: &cost.entriesScanned), [])
        XCTAssertTrue(positional.hasEntry(withFoldedPrefix: "--col", cost: &cost))

        // A flag probe is one binary search: 1 probe, no scans, hit or miss (the replay's
        // `git write-tree --missing-` once scanned 31,962 entries probing flag variants).
        cost = SearchCost()
        XCTAssertTrue(checkout.hasEntry(withFoldedPrefix: "--TR", cost: &cost))
        XCTAssertTrue(checkout.hasEntry(withFoldedPrefix: "-b", cost: &cost))
        XCTAssertFalse(checkout.hasEntry(withFoldedPrefix: "--trz", cost: &cost))
        XCTAssertFalse(checkout.hasEntry(withFoldedPrefix: "-c", cost: &cost))
        XCTAssertEqual(cost, SearchCost(variantsProbed: 4, entriesScanned: 0))
    }

    func testToolPrefixProbeAtTheEdgesOfTheIndex() {
        let tree = CommandTree(tools: ["git", "docker", "grep", "ls"].map {
            CommandNode(name: $0, score: 100, children: [], flags: [])
        }, pipeTargets: [])
        XCTAssertTrue(tree.hasTool(withFoldedPrefix: "docker"), "first entry")
        XCTAssertTrue(tree.hasTool(withFoldedPrefix: "ls"), "last entry")
        XCTAssertTrue(tree.hasTool(withFoldedPrefix: "GR"), "folded")
        XCTAssertFalse(tree.hasTool(withFoldedPrefix: "lt"), "one past the last")
        XCTAssertFalse(tree.hasTool(withFoldedPrefix: "lsx"), "longer than the last")
        XCTAssertFalse(tree.hasTool(withFoldedPrefix: "a"), "before the first")
    }

    func testPrefixIndexHasPrefixAtTheEdges() {
        var index = PrefixIndex()
        XCTAssertFalse(index.hasPrefix(""), "empty index")
        for token in ["cherry", "apple", "banana"] { index.insert(token) }
        XCTAssertTrue(index.hasPrefix(""))
        XCTAssertTrue(index.hasPrefix("apple"), "first entry")
        XCTAssertTrue(index.hasPrefix("ch"), "last entry")
        XCTAssertTrue(index.hasPrefix("cherry"))
        XCTAssertFalse(index.hasPrefix("cherryx"), "one past the last")
        XCTAssertFalse(index.hasPrefix("ci"))
        XCTAssertFalse(index.hasPrefix("Apple"), "case-sensitive")

        var vocabulary = LearnedVocabulary()
        vocabulary.record("GitHub")
        XCTAssertTrue(vocabulary.hasLiteral(withPrefix: "Git"))
        XCTAssertFalse(vocabulary.hasLiteral(withPrefix: "git"))
    }
}
