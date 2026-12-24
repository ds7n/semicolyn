// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import SeedKit
import SemicolynKit

struct ScriptedPredictor: ReplayPredictor {
    var table: [String: [String]]
    var commits: [String] = []
    mutating func suggestions(line: String) -> [String] { table[line] ?? [] }
    mutating func commit(line: String) { commits.append(line) }
}

final class ReplayHarnessTests: XCTestCase {
    func testHitsJumpAndConsumeSpace() {
        var p = ScriptedPredictor(table: ["g": ["git"], "git ": ["status"]])
        let r = replay(lines: ["git status"], predictor: &p, config: .init())
        XCTAssertEqual(r.keystrokes, 10)
        XCTAssertEqual(r.keystrokesSaved, 7)       // "it " (3-1) + "status" (6-1)
        XCTAssertEqual(r.hitsBySlot, [2, 0, 0, 0, 0])
        XCTAssertEqual(r.lookups, 1)
        XCTAssertEqual(r.emptyLookups, 0)
    }

    func testEmptyLookupsCounted() {
        var p = ScriptedPredictor(table: [:])
        let r = replay(lines: ["ab"], predictor: &p, config: .init())
        XCTAssertEqual(r.lookups, 2)
        XCTAssertEqual(r.emptyLookups, 2)
        XCTAssertEqual(r.zeroRate, 1.0)
        XCTAssertEqual(r.keystrokesSaved, 0)
    }

    func testSlotBoundary() {
        var p = ScriptedPredictor(table: ["a": ["x1", "x2", "x3", "x4", "x5", "ab"]])
        XCTAssertEqual(replay(lines: ["ab"], predictor: &p, config: .init(visibleSlots: 5)).keystrokesSaved, 0)
        var q = ScriptedPredictor(table: ["a": ["x1", "x2", "x3", "x4", "ab"]])
        XCTAssertEqual(replay(lines: ["ab"], predictor: &q, config: .init(visibleSlots: 5)).hitsBySlot[4], 1)
    }

    func testPunctuationAfterWordCostsAKeystroke() {
        var p = ScriptedPredictor(table: ["m": ["me"]])
        XCTAssertEqual(replay(lines: ["me, ok"], predictor: &p, config: .init()).keystrokesSaved, -1)
    }

    func testSlashWordGetsNoSpace() {
        // "src/" ends in "/": no chip space, so the line's own space is still typed.
        var p = ScriptedPredictor(table: ["cd s": ["src/"]])
        XCTAssertEqual(replay(lines: ["cd src/ x"], predictor: &p, config: .init()).keystrokesSaved, 2)
    }

    func testCommitOnlyWhenLearning() {
        var p = ScriptedPredictor(table: [:])
        _ = replay(lines: ["a", "b"], predictor: &p, config: .init(learn: false))
        XCTAssertEqual(p.commits, [])
        _ = replay(lines: ["a", "b"], predictor: &p, config: .init(learn: true))
        XCTAssertEqual(p.commits, ["a", "b"])
    }

    func testReportEqualityIgnoresLatencies() {
        var a = ReplayReport(keystrokes: 1, keystrokesSaved: 0, lookups: 0, emptyLookups: 0,
                             hitsBySlot: [0], latenciesMs: [1.0])
        var b = a
        b.latenciesMs = [9.0, 3.0]
        XCTAssertEqual(a, b)
        b.keystrokesSaved = 1
        XCTAssertNotEqual(a, b)
        a.keystrokesSaved = 1
        XCTAssertEqual(a, b)
    }

    func testDerivedMetrics() {
        let r = ReplayReport(keystrokes: 200, keystrokesSaved: 50, lookups: 4, emptyLookups: 1,
                             hitsBySlot: [0], latenciesMs: (1...20).map(Double.init))
        XCTAssertEqual(r.savedPer100, 25.0)
        XCTAssertEqual(r.zeroRate, 0.25)
        XCTAssertEqual(r.p95LatencyMs, 19.0)
        let empty = ReplayReport(keystrokes: 0, keystrokesSaved: 0, lookups: 0, emptyLookups: 0,
                                 hitsBySlot: [], latenciesMs: [])
        XCTAssertEqual(empty.savedPer100, 0)
        XCTAssertEqual(empty.zeroRate, 0)
        XCTAssertEqual(empty.p95LatencyMs, 0)
    }
}

/// A scripted predictor that reports a cost per lookup: probes = line length, scans = 10x.
struct CostedPredictor: ReplayPredictor {
    var table: [String: [String]]
    var last = 0
    mutating func suggestions(line: String) -> [String] {
        last = line.count
        return table[line] ?? []
    }
    mutating func commit(line: String) {}
    mutating func lastLookupCost() -> (variantsProbed: Int, entriesScanned: Int)? { (last, last * 10) }
}

/// Typo mode: typed/intended split and its accounting (Core).
final class ReplayTypoModeTests: XCTestCase {
    /// `fxi` (meant `fix`) taken from a chip after `fx`; `teh` (meant `the`) never offered;
    /// `bug` then taken from a next-word chip.
    private let line = TypoLine(typed: "fxi teh bug", intendedWords: ["fix", "the", "bug"],
                                hasTypo: [true, true, false])

    func testTypoAccounting() {
        // Lookups see the intended `fix` once its chip is taken.
        var p = ScriptedPredictor(table: ["fx": ["fix"], "fix ": ["zzz"], "fix teh": ["thee"],
                                          "fix teh ": ["bug"]])
        let r = replay(typoLines: [line], predictor: &p, config: .init(visibleSlots: 3, learn: true))
        XCTAssertEqual(r.keystrokes, 11)
        XCTAssertEqual(r.keystrokesSaved, 3)             // "i " (2-1) + "bug" (3-1)
        XCTAssertEqual(r.hitsBySlot, [2, 0, 0])
        XCTAssertEqual(r.lookups, 5)                     // f, fx, fix t, fix te, fix teh
        XCTAssertEqual(r.emptyLookups, 3)
        XCTAssertEqual(r.typoTokens, 2)
        XCTAssertEqual(r.typoRecoveredBySlot, [1, 0, 0])
        XCTAssertEqual(r.typoLookups, 5)
        XCTAssertEqual(r.typoEmptyLookups, 3)
        XCTAssertEqual(r.wordsAfterUncorrectedTypo, 1)   // `bug` (after `teh`); not `the` (after a fixed `fxi`)
        XCTAssertEqual(r.nextWordHitsAfterTypo, 1)
        XCTAssertEqual(r.typoRecoveredRate, 0.5)
        XCTAssertEqual(r.typoZeroRate, 0.6)
        XCTAssertEqual(p.commits, ["fix teh bug"], "the line as it ends up on screen")
    }

    func testTypedWordIsNotATarget() {
        // A chip equal to the typed slip is no hit: scoring is against the intended word.
        var p = ScriptedPredictor(table: ["fx": ["fxi"]])
        let r = replay(typoLines: [line], predictor: &p, config: .init(visibleSlots: 3))
        XCTAssertEqual(r.hitsBySlot, [0, 0, 0])
        XCTAssertEqual(r.typoRecoveredBySlot, [0, 0, 0])
        XCTAssertEqual(r.wordsAfterUncorrectedTypo, 2, "`the` and `bug` each follow an uncorrected slip")
        XCTAssertEqual(r.nextWordHitsAfterTypo, 0)
    }

    func testPhraseChipCountsWhenItsFirstWordIsIntended() {
        let tge = TypoLine(typed: "x tge", intendedWords: ["x", "the"], hasTypo: [false, true])
        var hit = ScriptedPredictor(table: ["x t": ["they are", "the same"]])
        let r = replay(typoLines: [tge], predictor: &hit, config: .init(visibleSlots: 3))
        XCTAssertEqual(r.hitsBySlot, [0, 1, 0], "`the same` in slot 1; `they are` is not `the`")
        XCTAssertEqual(r.typoRecoveredBySlot, [0, 1, 0])
        XCTAssertEqual(r.keystrokesSaved, 1)             // "ge" left of `tge` (2-1)

        var miss = ScriptedPredictor(table: ["x t": ["thesame", "they are"]])
        let m = replay(typoLines: [tge], predictor: &miss, config: .init(visibleSlots: 3))
        XCTAssertEqual(m.hitsBySlot, [0, 0, 0], "no space: not a phrase chip; first word `they`")
    }

    func testRateOneSlipsEveryEligibleWordOfTheCorpus() {
        var p = ScriptedPredictor(table: [:])
        let config = ReplayConfig(visibleSlots: 3, typoRate: 1, seed: 9)
        let r = replay(lines: ["fix the bug, ok", "a bc def"], predictor: &p, config: config)
        XCTAssertEqual(r.typoTokens, 4)                  // fix the bug def
        var again = ScriptedPredictor(table: [:])
        XCTAssertEqual(replay(lines: ["fix the bug, ok", "a bc def"], predictor: &again, config: config), r)
    }

    func testRateZeroMatchesThePlainReplay() {
        let lines = ["git status", "me, ok"]
        let table = ["g": ["git"], "git ": ["status"], "m": ["me"]]
        var plain = ScriptedPredictor(table: table)
        var zero = ScriptedPredictor(table: table)
        let expected = replay(typoLines: lines.map {
            TypoLine(typed: $0, intendedWords: $0.split(separator: " ", omittingEmptySubsequences: false)
                        .map { lookupWord(fromToken: String($0)).word },
                     hasTypo: Array(repeating: false, count: $0.split(separator: " ").count))
        }, predictor: &plain, config: .init())
        let r = replay(lines: lines, predictor: &zero, config: .init(typoRate: 0, seed: 5))
        XCTAssertEqual(r, expected)
        XCTAssertEqual(r.keystrokesSaved, 6)             // 7 (git status) - 1 (me, needs a delete)
        XCTAssertEqual(r.typoTokens, 0)
    }

    func testCostIsRecordedPerLookup() {
        var p = CostedPredictor(table: [:])
        let r = replay(lines: ["ab"], predictor: &p, config: .init())
        XCTAssertEqual(r.probesPerLookup, [0, 1, 2])    // "", "a", "ab" (final lookup)
        XCTAssertEqual(r.scansPerLookup, [0, 10, 20])
        var silent = ScriptedPredictor(table: [:])
        XCTAssertEqual(replay(lines: ["ab"], predictor: &silent, config: .init()).probesPerLookup, [],
                       "a predictor without costs records none")
    }

    func testNearestRankPercentile() {
        XCTAssertEqual(nearestRankPercentile(Array(1...10), 0.9), 9)
        XCTAssertEqual(nearestRankPercentile(Array(1...10), 1.0), 10)
        XCTAssertEqual(nearestRankPercentile([7], 0.9), 7)
        XCTAssertEqual(nearestRankPercentile([], 0.9), 0)
        XCTAssertEqual(nearestRankPercentile([30, 10, 20], 0.5), 20, "sorts first")
    }
}

final class EngineReplayTests: XCTestCase {
    private func englishBlob() throws -> [UInt8] {
        try WordDictionary(entries: [ScoredWord(text: "hello", score: 200),
                                     ScoredWord(text: "help", score: 100)],
                           successors: [:]).serialize()
    }

    func testDictionaryWordsRankByScore() throws {
        var p = EngineReplay(english: try englishBlob(), commands: nil)
        XCTAssertEqual(p.suggestions(line: "hel"), ["hello", "help"])
    }

    func testUnreadableBlobAddsNothing() {
        var p = EngineReplay(english: [1, 2, 3], commands: [4, 5])
        XCTAssertEqual(p.suggestions(line: "hel"), [])
    }

    func testNoDictionariesYieldNothingUntilCommitsLearnTheWord() {
        var p = EngineReplay(english: nil, commands: nil)
        XCTAssertEqual(p.suggestions(line: "gitf"), [])
        // The graduation tier defers an unknown word until it recurs in distinct contexts.
        for prev in ["a", "b", "c", "d"] { p.commit(line: "\(prev) gitfoo") }
        XCTAssertEqual(p.suggestions(line: "gitf"), ["gitfoo"])
    }

    func testLastLookupCostIsTheLastSuggestionPass() throws {
        let blob = try WordDictionary(entries: [ScoredWord(text: "hello", score: 200),
                                                ScoredWord(text: "help", score: 100)],
                                      successors: ["hello": [ScoredWord(text: "help", score: 100)]]).serialize()
        var p = EngineReplay(english: blob, commands: nil)
        XCTAssertNil(p.lastLookupCost(), "no pass yet")
        XCTAssertEqual(p.suggestions(line: "hello "), ["help"])
        // The context verdict on `hello` (learned literal, dictionary entry: 2 probes), the
        // bare contraction check (1), English successors (1 probe, 1 scanned) and learned
        // bigrams (1 probe).
        let cost = try XCTUnwrap(p.lastLookupCost())
        XCTAssertEqual(cost.variantsProbed, 5)
        XCTAssertEqual(cost.entriesScanned, 1)
        var scripted = ScriptedPredictor(table: [:])
        XCTAssertNil(scripted.lastLookupCost(), "the protocol default measures nothing")
    }

    func testOneCommitDoesNotLearnAnUnknownWord() {
        var p = EngineReplay(english: nil, commands: nil)
        p.commit(line: "a gitfoo")
        XCTAssertEqual(p.suggestions(line: "gitf"), [])
    }
}
