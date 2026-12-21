// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import SemicolynKit

/// A suggestion engine under evaluation: given the text typed so far on a line, the
/// ordered chips it would show; and told when a full line is committed (for learning).
public protocol ReplayPredictor {
    mutating func suggestions(line: String) -> [String]
    mutating func commit(line: String)
    /// The deterministic search cost of the last ``suggestions(line:)`` call, or nil when
    /// the predictor does not measure one.
    mutating func lastLookupCost() -> (variantsProbed: Int, entriesScanned: Int)?
}

extension ReplayPredictor {
    public mutating func lastLookupCost() -> (variantsProbed: Int, entriesScanned: Int)? { nil }
}

/// Knobs for a replay run.
public struct ReplayConfig: Sendable {
    /// How many leading suggestions the user can see and tap.
    public var visibleSlots: Int
    /// Whether each finished line is fed back to the predictor via `commit`.
    public var learn: Bool
    /// Probability that a word of 3+ ASCII letters is typed with one slip (``injectTypos``).
    public var typoRate: Double
    /// Seed of the ``SplitMix64`` stream the slips are drawn from.
    public var seed: UInt64

    public init(visibleSlots: Int = 5, learn: Bool = false, typoRate: Double = 0, seed: UInt64 = 1) {
        self.visibleSlots = visibleSlots
        self.learn = learn
        self.typoRate = typoRate
        self.seed = seed
    }
}

/// Aggregate quality numbers from one replay. Equality ignores `latenciesMs`
/// (wall-clock noise).
public struct ReplayReport: Equatable, Sendable {
    public var keystrokes: Int
    public var keystrokesSaved: Int
    public var lookups: Int
    public var emptyLookups: Int
    public var hitsBySlot: [Int]
    public var latenciesMs: [Double]
    /// Tokens typed with an injected slip.
    public var typoTokens: Int
    /// Typo'd tokens whose intended word was taken from a visible slot, by slot.
    public var typoRecoveredBySlot: [Int]
    /// Mid-token lookups (as `lookups`) inside typo'd tokens, and those with no suggestion.
    public var typoLookups: Int
    public var typoEmptyLookups: Int
    /// Words that follow a typo'd word left uncorrected (no chip taken for it), and how many
    /// of them were taken from a next-word chip (before any of their letters was typed).
    public var wordsAfterUncorrectedTypo: Int
    public var nextWordHitsAfterTypo: Int
    /// Per lookup, the predictor's ``ReplayPredictor/lastLookupCost()`` (empty when it
    /// measures none).
    public var probesPerLookup: [Int]
    public var scansPerLookup: [Int]

    public init(keystrokes: Int, keystrokesSaved: Int, lookups: Int, emptyLookups: Int,
                hitsBySlot: [Int], latenciesMs: [Double], typoTokens: Int = 0,
                typoRecoveredBySlot: [Int] = [], typoLookups: Int = 0, typoEmptyLookups: Int = 0,
                wordsAfterUncorrectedTypo: Int = 0, nextWordHitsAfterTypo: Int = 0,
                probesPerLookup: [Int] = [], scansPerLookup: [Int] = []) {
        self.keystrokes = keystrokes
        self.keystrokesSaved = keystrokesSaved
        self.lookups = lookups
        self.emptyLookups = emptyLookups
        self.hitsBySlot = hitsBySlot
        self.latenciesMs = latenciesMs
        self.typoTokens = typoTokens
        self.typoRecoveredBySlot = typoRecoveredBySlot
        self.typoLookups = typoLookups
        self.typoEmptyLookups = typoEmptyLookups
        self.wordsAfterUncorrectedTypo = wordsAfterUncorrectedTypo
        self.nextWordHitsAfterTypo = nextWordHitsAfterTypo
        self.probesPerLookup = probesPerLookup
        self.scansPerLookup = scansPerLookup
    }

    /// Fraction of typo'd tokens whose intended word was taken from any visible slot.
    public var typoRecoveredRate: Double {
        typoTokens == 0 ? 0 : Double(typoRecoveredBySlot.reduce(0, +)) / Double(typoTokens)
    }

    /// Fraction of lookups inside typo'd tokens that returned no suggestion.
    public var typoZeroRate: Double {
        typoLookups == 0 ? 0 : Double(typoEmptyLookups) / Double(typoLookups)
    }

    /// Keystrokes saved per 100 typed characters.
    public var savedPer100: Double {
        keystrokes == 0 ? 0 : Double(keystrokesSaved) * 100 / Double(keystrokes)
    }

    /// Fraction of mid-token lookups that returned no suggestion at all.
    public var zeroRate: Double {
        lookups == 0 ? 0 : Double(emptyLookups) / Double(lookups)
    }

    /// 95th percentile (nearest rank) of per-lookup latency in milliseconds.
    public var p95LatencyMs: Double {
        guard !latenciesMs.isEmpty else { return 0 }
        let sorted = latenciesMs.sorted()
        let rank = Int((0.95 * Double(sorted.count)).rounded(.up))
        return sorted[max(0, min(sorted.count - 1, rank - 1))]
    }

    public static func == (lhs: ReplayReport, rhs: ReplayReport) -> Bool {
        lhs.keystrokes == rhs.keystrokes && lhs.keystrokesSaved == rhs.keystrokesSaved
            && lhs.lookups == rhs.lookups && lhs.emptyLookups == rhs.emptyLookups
            && lhs.hitsBySlot == rhs.hitsBySlot && lhs.typoTokens == rhs.typoTokens
            && lhs.typoRecoveredBySlot == rhs.typoRecoveredBySlot && lhs.typoLookups == rhs.typoLookups
            && lhs.typoEmptyLookups == rhs.typoEmptyLookups
            && lhs.wordsAfterUncorrectedTypo == rhs.wordsAfterUncorrectedTypo
            && lhs.nextWordHitsAfterTypo == rhs.nextWordHitsAfterTypo
            && lhs.probesPerLookup == rhs.probesPerLookup && lhs.scansPerLookup == rhs.scansPerLookup
    }
}

/// Nearest-rank percentile `p` (`0...1`) of `values`; 0 when empty.
public func nearestRankPercentile(_ values: [Int], _ p: Double) -> Int {
    guard !values.isEmpty else { return 0 }
    let sorted = values.sorted()
    let rank = Int((p * Double(sorted.count)).rounded(.up))
    return sorted[max(0, min(sorted.count - 1, rank - 1))]
}

/// Replays `lines` character by character against `predictor`, taking a chip whenever the
/// word at the cursor appears in the visible slots, and counts the keystrokes that saves.
/// Taking a chip jumps to the end of the word; a chip adds a trailing space unless the
/// word ends in `/` or `=`, which is free when the line has that space and otherwise
/// costs one keystroke to delete.
///
/// Typo mode (`config.typoRate > 0`): each line is first given slips by ``injectTypos``
/// from one ``SplitMix64`` stream seeded with `config.seed`. The harness types the slipped
/// line but scores against the intended word: a chip equal to the intended word (or a
/// phrase chip, text with a space, whose first word is the intended word) is a hit, which
/// puts the intended word on the line the predictor sees next and saves the rest of the
/// typed token, as for a plain hit. Keystrokes count the typed (slipped) line. At rate 0
/// the typed line is the corpus line and the numbers are those of a plain replay.
public func replay<P: ReplayPredictor>(lines: [String], predictor: inout P,
                                       config: ReplayConfig) -> ReplayReport {
    var rng = SplitMix64(seed: config.seed)
    let typoLines = lines.map { injectTypos(into: $0, rate: config.typoRate, rng: &rng) }
    return replay(typoLines: typoLines, predictor: &predictor, config: config)
}

/// ``replay(lines:predictor:config:)`` over lines whose slips are already applied
/// (`config.typoRate` and `config.seed` are not read).
public func replay<P: ReplayPredictor>(typoLines: [TypoLine], predictor: inout P,
                                       config: ReplayConfig) -> ReplayReport {
    let slots = max(0, config.visibleSlots)
    var report = ReplayReport(keystrokes: 0, keystrokesSaved: 0, lookups: 0, emptyLookups: 0,
                              hitsBySlot: Array(repeating: 0, count: slots), latenciesMs: [],
                              typoRecoveredBySlot: Array(repeating: 0, count: slots))
    let clock = ContinuousClock()
    for typo in typoLines {
        report.typoTokens += typo.hasTypo.filter { $0 }.count
        let chars = Array(typo.typed)
        report.keystrokes += chars.count
        // Token index of each position: spaces before it.
        var tokenIndexAt: [Int] = []
        var spaces = 0
        for c in chars {
            tokenIndexAt.append(spaces)
            if c == " " { spaces += 1 }
        }
        tokenIndexAt.append(spaces)
        // The line the predictor sees at typed position n >= screenFrom: `screen` (with
        // taken chips' intended words) followed by the typed characters from `screenFrom`.
        var screen: [Character] = []
        var screenFrom = 0
        var recovered = Set<Int>()
        var opportunityCounted = Set<Int>()
        var typedCount = 0
        var endedOnJump = false

        /// Queries the predictor for the first `n` typed characters and books latency,
        /// cost and lookup counts.
        func lookup(_ n: Int, tokenStart: Int, token: Int) -> [String] {
            var results: [String] = []
            let shown = String(screen + chars[screenFrom..<n])
            let elapsed = clock.measure { results = predictor.suggestions(line: shown) }
            let parts = elapsed.components
            report.latenciesMs.append(Double(parts.seconds) * 1000 + Double(parts.attoseconds) / 1e15)
            if let cost = predictor.lastLookupCost() {
                report.probesPerLookup.append(cost.variantsProbed)
                report.scansPerLookup.append(cost.entriesScanned)
            }
            guard n > tokenStart else { return results }
            report.lookups += 1
            if results.isEmpty { report.emptyLookups += 1 }
            if typo.hasTypo[token] {
                report.typoLookups += 1
                if results.isEmpty { report.typoEmptyLookups += 1 }
            }
            return results
        }

        while typedCount < chars.count {
            endedOnJump = false
            let tokenStart = (chars[0..<typedCount].lastIndex(of: " ")).map { $0 + 1 } ?? 0
            let tokenEnd = chars[tokenStart...].firstIndex(of: " ") ?? chars.count
            let token = tokenIndexAt[tokenStart]
            let word = lookupWord(fromToken: String(chars[tokenStart..<tokenEnd]))
            let target = typo.intendedWords[token]
            let wordStart = tokenStart + word.leading.count
            let wordEnd = wordStart + word.word.count
            let afterUncorrectedTypo = token > 0 && typo.hasTypo[token - 1] && !recovered.contains(token - 1)
                && !target.isEmpty
            if afterUncorrectedTypo, typedCount == tokenStart, opportunityCounted.insert(token).inserted {
                report.wordsAfterUncorrectedTypo += 1
            }

            let results = lookup(typedCount, tokenStart: tokenStart, token: token)

            let hasTarget = !target.isEmpty && typedCount >= wordStart && typedCount < wordEnd
            let slot = hasTarget ? results.prefix(config.visibleSlots).firstIndex { chip in
                chip == target || (chip.contains(" ") && chip.split(separator: " ").first.map(String.init) == target)
            } : nil
            guard let slot else {
                typedCount += 1
                continue
            }
            report.hitsBySlot[slot] += 1
            if typo.hasTypo[token] {
                report.typoRecoveredBySlot[slot] += 1
                recovered.insert(token)
            }
            if afterUncorrectedTypo, typedCount == tokenStart { report.nextWordHitsAfterTypo += 1 }
            screen += chars[screenFrom..<wordStart]
            screen += Array(target)
            screenFrom = wordEnd
            var jumpTo = wordEnd
            var extra = 0
            if let last = target.last, last != "/", last != "=" {
                if jumpTo < chars.count, chars[jumpTo] == " " {
                    jumpTo += 1
                } else if jumpTo < chars.count {
                    extra = 1
                }
            }
            report.keystrokesSaved += (jumpTo - typedCount) - 1 - extra
            typedCount = jumpTo
            endedOnJump = true
        }
        // A line finished by typing (not by taking a chip) still shows its final suggestions.
        if !endedOnJump, !chars.isEmpty {
            let tokenStart = (chars.lastIndex(of: " ")).map { $0 + 1 } ?? 0
            _ = lookup(chars.count, tokenStart: tokenStart, token: tokenIndexAt[tokenStart])
        }
        if config.learn { predictor.commit(line: String(screen + chars[screenFrom...])) }
    }
    return report
}
