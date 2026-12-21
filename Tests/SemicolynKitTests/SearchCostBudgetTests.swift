// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import XCTest
@testable import SemicolynKit

/// The per-keystroke search-cost scenarios of the typo-model plan, measured on the shipped
/// dictionaries with a full learned store.
enum SearchCostScenarios {
    struct Scenario {
        let name: String
        let lines: [String]
    }

    /// Every keystroke of `line`'s last token from its 3rd letter on (from its last letter
    /// when the token is shorter), each as the full line typed so far.
    static func keystrokes(_ line: String) -> [String] {
        let tokenStart = line.lastIndex(of: " ").map { line.index(after: $0) } ?? line.startIndex
        let tokenLength = line.distance(from: tokenStart, to: line.endIndex)
        let first = min(3, tokenLength)
        return (first...tokenLength).map { String(line[..<line.index(tokenStart, offsetBy: $0)]) }
    }

    static let all: [Scenario] = {
        let firstWordTokens = ["docke", "dokcer", "gti", "kubectl", "wgwre", "tpeir", "asdfghjklasd"]
        let argumentTokens = ["cou", "con", "thr", "pro", "str", "the", "wgwre", "tpeir", "asdfghjklasd"]
        var out: [Scenario] = []
        for token in firstWordTokens {
            out.append(Scenario(name: "first word: \(token)", lines: keystrokes(token)))
            out.append(Scenario(name: "after pipe: \(token)", lines: keystrokes("cat x | \(token)")))
        }
        for token in argumentTokens {
            out.append(Scenario(name: "prose: \(token)", lines: keystrokes("I think \(token)")))
            out.append(Scenario(name: "argument: \(token)", lines: keystrokes("echo \(token)")))
        }
        for line in ["echo tge x", "echo tge wgwre", "asdfghjklasd asdfghjklasd asdfghjklasd",
                     "npm isntall", "npm asdfghjklasd", "systemctl restrat", "tmux attahc",
                     "tmux asdfghjklasd", "aws cloudfromation", "aws asdfghjklasd", "git stash aplpy",
                     "I thr", "I asdfghjklasd"] {
            out.append(Scenario(name: line, lines: keystrokes(line)))
        }
        return out
    }()
}

/// FNV-1a 64 over every ranked chip (text, kind, exact score bits) for `lines`.
func rankingDigest(_ lines: [String], _ rank: (String) -> [Suggestion]) -> (digest: UInt64, chips: Int) {
    var h: UInt64 = 0xcbf2_9ce4_8422_2325
    var chips = 0
    func feed(_ s: String) {
        for b in s.utf8 {
            h ^= UInt64(b)
            h = h &* 0x0000_0100_0000_01b3
        }
    }
    for line in lines {
        feed(line + "\u{1}")
        for s in rank(line) {
            chips += 1
            feed("\(s.text)\u{2}\(s.kind)\u{2}\(s.score.bitPattern)\n")
        }
    }
    return (h, chips)
}

/// The ceiling one keystroke's search may cost (typo-model plan 3.3).
enum SearchCostCeiling {
    static let probes = 8_192
    static let scans = 16_384
}

/// The scenarios and corpus prefixes ranked once per test process (about a minute in a
/// debug build), shared by the tests below.
private struct Measurement {
    struct ScenarioCost {
        let name: String
        let maxProbes: Int
        let maxScans: Int
    }

    let digest: UInt64
    let chips: Int
    let scenarios: [ScenarioCost]

    static let shared: Result<Measurement, Error> = Result { try measure() }

    /// Every keystroke prefix of the scenarios, then of the first 8 lines of each corpus.
    static func goldenLines() throws -> [String] {
        var lines = SearchCostScenarios.all.flatMap(\.lines)
        for name in ["commands_eval.txt", "dev_v1.txt", "prompt_v1.txt"] {
            for line in try ShippedPredictorFixture.corpus(name).prefix(8) {
                let chars = Array(line)
                lines += (0...chars.count).map { String(chars[0..<$0]) }
            }
        }
        return lines
    }

    private static func measure() throws -> Measurement {
        let engine = try ShippedPredictorFixture.engine()
        var costs: [String: SearchCost] = [:]
        let ranked = rankingDigest(try goldenLines()) { line in
            let result = engine.suggestionsWithCost(line: line, lineOptedOut: false)
            costs[line] = result.cost
            return result.suggestions
        }
        let scenarios = SearchCostScenarios.all.map { scenario in
            let measured = scenario.lines.compactMap { costs[$0] }
            return ScenarioCost(name: scenario.name, maxProbes: measured.map(\.variantsProbed).max() ?? 0,
                                maxScans: measured.map(\.entriesScanned).max() ?? 0)
        }
        return Measurement(digest: ranked.digest, chips: ranked.chips, scenarios: scenarios)
    }
}

/// Search-cost instrumentation (Core): it must count exactly what the ranker looks up and
/// scans, and it must never change a ranking.
final class SearchCostBudgetTests: XCTestCase {
    /// The ranking on these lines, engine and learned store. First captured from the ranker
    /// before `SearchCost` existed (base 848b830: `0xe51a_2769_c2c0_cd03`, 13,253 chips) and
    /// matched by the instrumented ranker; re-pinned deliberately with the graded keyboard
    /// factors (typo-model step 2), which change correction and fuzzy scores and the
    /// fuzzy variant order. Any other change to it is a ranking change.
    private static let goldenDigest: UInt64 = 0x77bb_c52d_a165_c60a
    private static let goldenChips = 13_247

    /// Scenarios whose measured maximum is over the ceiling on the step-1 ranker (every
    /// probe count is under it): recorded in the implementation log, asserted from the
    /// ladder step on (plan 3.3). All are the command tree's linear scans: the full tool list
    /// per fuzzy variant at top level or after an unknown head, and large child lists.
    private static let overProbeCeiling: Set<String> = []
    private static let overScanCeiling: Set<String> = [
        "first word: dokcer", "after pipe: dokcer", "first word: kubectl", "after pipe: kubectl",
        "first word: wgwre", "after pipe: wgwre", "first word: tpeir", "after pipe: tpeir",
        "first word: asdfghjklasd", "after pipe: asdfghjklasd", "npm isntall", "npm asdfghjklasd",
        "systemctl restrat", "tmux attahc", "tmux asdfghjklasd", "aws cloudfromation", "aws asdfghjklasd",
        "I asdfghjklasd",
    ]

    func testRankingMatchesTheGoldenDigest() throws {
        let m = try Measurement.shared.get()
        XCTAssertEqual(m.chips, Self.goldenChips)
        XCTAssertEqual(m.digest, Self.goldenDigest,
                       "a chip's text, kind or score differs from the pinned ranking")
    }

    func testScenariosWithinTheCeilingStayWithinIt() throws {
        let m = try Measurement.shared.get()
        XCTAssertEqual(m.scenarios.count, 45)
        for s in m.scenarios {
            print(String(format: "search-cost %@ probes=%d scans=%d", s.name, s.maxProbes, s.maxScans))
            XCTAssertGreaterThan(s.maxProbes, 0, s.name)
            if !Self.overProbeCeiling.contains(s.name) {
                XCTAssertLessThanOrEqual(s.maxProbes, SearchCostCeiling.probes, s.name)
            }
            if !Self.overScanCeiling.contains(s.name) {
                XCTAssertLessThanOrEqual(s.maxScans, SearchCostCeiling.scans, s.name)
            }
        }
    }

    func testKeystrokesStartAtTheThirdLetter() {
        XCTAssertEqual(SearchCostScenarios.keystrokes("echo wgwre"), ["echo wgw", "echo wgwr", "echo wgwre"])
        XCTAssertEqual(SearchCostScenarios.keystrokes("gti"), ["gti"])
        XCTAssertEqual(SearchCostScenarios.keystrokes("echo tge x"), ["echo tge x"], "short token: its last letter")
    }

    // MARK: exact counts on fixtures

    private func english(_ words: [(String, UInt8)], successors: [String: [ScoredWord]] = [:]) throws -> WordDictionary {
        try WordDictionary(entries: words.map { ScoredWord(text: $0.0, score: $0.1) }, successors: successors)
    }

    private func gitTree() -> CommandTree {
        let commit = CommandNode(name: "commit", score: 200, children: [],
                                 flags: [ScoredWord(text: "-m", score: 200), ScoredWord(text: "--amend", score: 100)])
        let git = CommandNode(name: "git", score: 255, children: [
            CommandNode(name: "add", score: 220, children: [], flags: []),
            commit,
            CommandNode(name: "push", score: 180, children: [], flags: []),
        ], flags: [])
        return CommandTree(tools: [CommandNode(name: "ls", score: 250, children: [], flags: []), git],
                           pipeTargets: [])
    }

    func testNextWordModeChargesOneProbePerListAndOneScanPerSuccessor() throws {
        let dict = try english([("hello", 200), ("world", 150), ("there", 120)],
                               successors: ["hello": [ScoredWord(text: "world", score: 150),
                                                      ScoredWord(text: "there", score: 90)]])
        let e = PredictorEngine(learned: .empty, english: dict, commands: nil)
        let result = e.suggestionsWithCost(line: "hello ", lineOptedOut: false)
        XCTAssertEqual(result.suggestions.map(\.text), ["world", "there"])
        // English successors (1 probe, 2 scanned) + learned bigrams (1 probe, 0 scanned).
        XCTAssertEqual(result.cost, SearchCost(variantsProbed: 2, entriesScanned: 2))
    }

    func testShortTokenChargesCompletionRunLearnedProbesAndFinishedWordChecks() throws {
        let dict = try english([("hello", 200), ("help", 100), ("hat", 90)])
        var state = LearnedState.empty
        state.unigram.record("hexagon", count: 2)
        let e = PredictorEngine(learned: state, english: dict, commands: nil)
        let result = e.suggestionsWithCost(line: "he", lineOptedOut: false)
        XCTAssertEqual(result.suggestions.map(\.text), ["hello", "help", "hexagon"])
        // Completion run (1 probe, `hello` and `help` scanned); learned prefix queries `h`
        // and `H` (2 probes, `hexagon` scanned); the next-word gate's finished-word check
        // (English, learned as typed, learned lowercased: 3 probes). Three completions skip
        // the fuzzy gate's check, and a 2-letter token gets no spelling, tool or learned
        // variant search.
        XCTAssertEqual(result.cost, SearchCost(variantsProbed: 6, entriesScanned: 3))

        let fewer = PredictorEngine(learned: .empty, english: dict, commands: nil)
            .suggestionsWithCost(line: "he", lineOptedOut: false)
        XCTAssertEqual(fewer.suggestions.map(\.text), ["hello", "help"])
        // Two completions: the fuzzy gate's finished-word check runs too (3 more probes).
        XCTAssertEqual(fewer.cost, SearchCost(variantsProbed: 9, entriesScanned: 2))
    }

    func testCommandTreeLinearSearchesAreChargedAsScans() {
        let e = PredictorEngine(learned: .empty, english: nil, commands: gitTree())
        let git = e.suggestionsWithCost(line: "git ", lineOptedOut: false)
        XCTAssertEqual(git.suggestions.map(\.text), ["add", "commit", "push"])
        // Tool check for the line kind (1 probe); head search compares `ls`, `git` and the
        // 3 children are mapped (5 scans); learned bigrams (1 probe).
        XCTAssertEqual(git.cost, SearchCost(variantsProbed: 2, entriesScanned: 5))

        let commit = e.suggestionsWithCost(line: "git commit ", lineOptedOut: false)
        XCTAssertEqual(commit.suggestions.map(\.text), ["-m", "--amend"])
        // Tool check (1), learned bigrams (1), learned trigrams (1); head search 2, the walk
        // compares `add` and `commit` (2), the 2 flags mapped (2).
        XCTAssertEqual(commit.cost, SearchCost(variantsProbed: 3, entriesScanned: 6))

        let unknown = e.suggestionsWithCost(line: "nope ", lineOptedOut: false)
        XCTAssertEqual(unknown.suggestions, [])
        // An unknown head compares every tool name (2 scans) and finds nothing.
        XCTAssertEqual(unknown.cost, SearchCost(variantsProbed: 2, entriesScanned: 2))
    }
}
