// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// One ranked chip for the predictor strip.
public struct Suggestion: Equatable, Sendable {
    /// What accepting the chip means.
    public enum Kind: Equatable, Sendable {
        /// Completes the word being typed.
        case completion
        /// A word to follow the last completed word.
        case nextWord
        /// A spelling fix for the word being typed (never applied automatically).
        case correction
    }

    public let text: String
    public let kind: Kind
    /// Comparable across sources; higher ranks first.
    public let score: Double

    public init(text: String, kind: Kind, score: Double) {
        self.text = text
        self.kind = kind
        self.score = score
    }
}

/// The tunable weights of the single ranker. Every source term is normalized to
/// roughly `0...1` before its weight applies, so the weights alone set how sources
/// compare.
public struct RankingWeights: Equatable, Sendable {
    /// English dictionary weight on prose and undecided lines.
    public var english: Double = 1.0
    /// English dictionary weight on a command line.
    public var englishInCommand: Double = 0.5
    /// Command tree weight (not used on prose lines).
    public var commands: Double = 3.0
    /// Learned count at which the learned term reaches its maximum of 1.
    public var learnedSaturation: UInt32 = 64
    /// Weight of the newest screen word; older ones decay linearly.
    public var screen: Double = 0.6
    /// Spelling-correction weight.
    public var correction: Double = 0.7
    /// Next-word weight (used by next-word mode).
    public var nextWord: Double = 0.9
    /// Next-word weight after a plain word (used by next-word mode).
    public var nextWordAfterWord: Double = 0.45
    /// Bigram-context bonus weight for a completion that follows the previous word.
    public var context: Double = 0.5
    /// Multiplier on the next-word term of a trigram successor (a word that follows the
    /// last TWO words), added on top of any bigram term for the same word. Trigram
    /// evidence is more specific than bigram evidence, so it counts double: a word that
    /// is both a bigram and a trigram successor scores 3x its bigram term, and a
    /// trigram-only successor outranks a bigram-only one of equal strength.
    public var trigramNextWord: Double = 2.0
    /// Trigram-context bonus weight for a completion that follows the last two words,
    /// twice the bigram `context` weight for the same reason.
    public var trigramContext: Double = 1.0
    /// Fuzzy-prefix weight: a completion of a prefix one edit away from what was typed
    /// (`porgr` finds `program`). Below `correction` (0.7, a whole-word fix) and well
    /// below a plain completion, since the typed prefix may simply be a rare word.
    public var fuzzyPrefix: Double = 0.35

    public init() {}
}

/// The read-only sources one ranking pass consults, snapshotted from the engine.
struct RankingSources {
    let english: WordDictionary?
    let englishTrigrams: (any TrigramSuccessorSource)?
    let commands: CommandTree?
    let learned: LearnedState
    let screen: OutputHarvest
    let filter: TokenFilter
    let weights: RankingWeights
}

/// `min(1, log2(1 + count) / log2(1 + saturation))`: the learned-count term, rising
/// quickly for the first few uses and capping at 1. A zero saturation is treated as 1.
func learnedTerm(count: UInt32, saturation: UInt32) -> Double {
    let cap = log2(1 + Double(max(1, saturation)))
    return min(1, log2(1 + Double(count)) / cap)
}

/// Ranked suggestions for the token at the end of `line`. Returns `[]` when the
/// cursor sits after trailing punctuation or when `limit <= 0`.
///
/// With no word being typed this is next-word mode (``nextWordSuggestions``). With a
/// word typed it is completion mode, plus next-word candidates for that word at the
/// lower `nextWordAfterWord` weight when it is a finished word (an English word, a
/// known tool or a learned literal) that is not itself a secret value. `lineOptedOut`
/// suppresses every next-word candidate; completions stay allowed. All kinds sort
/// together by score.
func rankSuggestions(line: String, lineOptedOut: Bool, sources: RankingSources, limit: Int) -> [Suggestion] {
    var cost = SearchCost()
    return rankSuggestions(line: line, lineOptedOut: lineOptedOut, sources: sources, limit: limit, cost: &cost)
}

/// ``rankSuggestions(line:lineOptedOut:sources:limit:)``, adding the pass's lookups and
/// scans to `cost` (see ``SearchCost``). Counting never changes the ranking.
func rankSuggestions(line: String, lineOptedOut: Bool, sources: RankingSources, limit: Int,
                     cost: inout SearchCost) -> [Suggestion] {
    guard limit > 0 else { return [] }
    func isKnownTool(_ word: String) -> Bool {
        guard let commands = sources.commands else { return false }
        cost.variantsProbed += 1
        return commands.isKnownTool(word)
    }
    let ctx = lineContext(line: line, isKnownTool: isKnownTool)
    let lw = lookupWord(fromToken: ctx.currentToken)
    guard lw.trailing.isEmpty else { return [] }
    let typed = lw.word

    var ranked: [Suggestion]
    if typed.isEmpty {
        guard !lineOptedOut else { return [] }
        ranked = nextWordSuggestions(ctx: ctx, weight: sources.weights.nextWord, sources: sources, cost: &cost)
    } else {
        // Never predict past a secret value: the typed token follows a secret flag or
        // header, or embeds one (`--password=value`, `user:pass@host`).
        let typedIsSecret = isSecretValueToken(ctx.currentToken, precededBy: ctx.previousWord)
        ranked = completionSuggestions(typed: typed, ctx: ctx, sources: sources, typedIsSecret: typedIsSecret,
                                       cost: &cost)
        if !lineOptedOut, !typedIsSecret, isFinishedWord(typed, sources: sources, cost: &cost) {
            // The context the next word would be typed in: the same line after a space.
            let nextCtx = lineContext(line: line + " ", isKnownTool: isKnownTool)
            let taken = Set(ranked.map(\.text))
            let next = nextWordSuggestions(ctx: nextCtx, weight: sources.weights.nextWordAfterWord, sources: sources,
                                           cost: &cost)
            // A text already offered as a completion or correction keeps that chip only.
            ranked += next.filter { !taken.contains($0.text) }
        }
    }
    ranked.sort { a, b in
        a.score != b.score ? a.score > b.score : a.text.utf8.lexicographicallyPrecedes(b.text.utf8)
    }
    return Array(ranked.prefix(limit))
}

/// True when `typed` is a whole word worth predicting a successor for: an English
/// word (any stored case), a known tool, or a learned literal (as typed or lowercased).
/// Each store consulted is charged one probe to `cost`.
func isFinishedWord(_ typed: String, sources: RankingSources, cost: inout SearchCost) -> Bool {
    if let english = sources.english {
        cost.variantsProbed += 1
        if english.bestStoredForm(ofFolded: typed) != nil { return true }
    }
    if let commands = sources.commands {
        cost.variantsProbed += 1
        if commands.isKnownTool(typed) { return true }
    }
    let unigram = sources.learned.unigram
    cost.variantsProbed += 1
    if unigram.containsLiteral(typed) { return true }
    cost.variantsProbed += 1
    return unigram.containsLiteral(typed.lowercased())
}

/// Next-word candidates for the empty token after `ctx`, scored with `weight` in
/// place of a per-source weight: command-tree candidates on non-prose lines
/// (`weight * s/255`), English successors of the previous word (`weight * s/255`,
/// halved by `englishInCommand` on a command line) and learned bigram successors
/// of the folded previous word (`weight * learnedTerm`), summed per text.
///
/// Returns `[]` at the start of an empty line or segment (no previous word, no
/// segment words, not after a pipe) and when the next token would be a secret
/// value (the previous word is a secret flag or header). `filter` is re-applied.
private func nextWordSuggestions(ctx: LineContext, weight: Double, sources: RankingSources,
                                 cost: inout SearchCost) -> [Suggestion] {
    guard ctx.previousWord != nil || !ctx.segmentWords.isEmpty || ctx.afterPipe else { return [] }
    guard !isSecretValueToken("", precededBy: ctx.previousWord) else { return [] }
    let w = sources.weights
    var scores: [String: Double] = [:]

    if ctx.kind != .prose, let commands = sources.commands {
        let found = commands.candidates(
            segmentWords: ctx.segmentWords, typed: "", afterPipe: ctx.afterPipe, limit: 20,
            scanned: &cost.entriesScanned)
        for word in found {
            scores[word.text, default: 0] += weight * (Double(word.score) / 255)
        }
    }
    if let previous = ctx.previousWord, !previous.isEmpty {
        if let english = sources.english {
            let kindWeight = ctx.kind == .command ? w.englishInCommand : w.english
            let successors = english.successors(of: previous, limit: 20)
            cost.variantsProbed += 1
            cost.entriesScanned += successors.count
            for next in successors {
                scores[next.text, default: 0] += weight * (Double(next.score) / 255) * kindWeight
            }
        }
        // `record` keys bigrams on the folded previous word; read the same key.
        var best: [String: UInt32] = [:]
        let learnedNext = sources.learned.bigram.candidates(after: previous.lowercased())
        cost.variantsProbed += 1
        cost.entriesScanned += learnedNext.count
        for entry in learnedNext where entry.count > 0 {
            best[entry.token] = max(best[entry.token] ?? 0, entry.count)
        }
        for (text, count) in best {
            scores[text, default: 0] += weight * learnedTerm(count: count, saturation: w.learnedSaturation)
        }
        addTrigramNextWord(ctx: ctx, previous: previous, weight: weight, sources: sources, to: &scores,
                           cost: &cost)
    }
    return scores.compactMap { text, score in
        sources.filter.excludes(text) ? nil : Suggestion(text: text, kind: .nextWord, score: score)
    }
}

/// Completion-mode chips for `typed`: summed completion terms (minus the exact typed
/// word), then the best 2 whole-word corrections (English spelling, tool names in
/// command position, learned literals), then, when fewer than
/// ``FuzzyPrefix/triggerBelow`` completions were found and the typed token is not itself
/// a finished word, fuzzy-prefix completions;
/// read-time filtered, unsorted. A secret value being typed gets English spelling
/// fixes only: tool, learned and fuzzy sources never look near it.
private func completionSuggestions(typed: String, ctx: LineContext, sources: RankingSources,
                                   typedIsSecret: Bool, cost: inout SearchCost) -> [Suggestion] {
    var scores = completionScores(typed: typed, ctx: ctx, sources: sources, cost: &cost)
    scores[typed] = nil
    var ranked: [Suggestion] = scores.compactMap { text, score in
        sources.filter.excludes(text) ? nil : Suggestion(text: text, kind: .completion, score: score)
    }
    let completionCount = ranked.count
    var fixes: [String: Double] = [:]
    if let english = sources.english {
        for fix in spellingCorrections(for: typed, in: english, limit: 2, cost: &cost) {
            fixes[fix.text] = sources.weights.correction * Double(fix.score) / 255
        }
    }
    if !typedIsSecret {
        for (text, score) in extraCorrections(typed: typed, ctx: ctx, sources: sources, cost: &cost) {
            fixes[text] = max(fixes[text] ?? 0, score)
        }
    }
    let topFixes = fixes
        .filter { scores[$0.key] == nil && $0.key != typed && !sources.filter.excludes($0.key) }
        .sorted { a, b in
            a.value != b.value ? a.value > b.value : a.key.utf8.lexicographicallyPrecedes(b.key.utf8)
        }
        .prefix(2)
    for (text, score) in topFixes { ranked.append(Suggestion(text: text, kind: .correction, score: score)) }
    if !typedIsSecret, completionCount < FuzzyPrefix.triggerBelow,
       !isFinishedWord(typed, sources: sources, cost: &cost) {
        let taken = Set(ranked.map(\.text))
        for fuzzy in fuzzyPrefixCandidates(typed: typed, ctx: ctx, sources: sources, taken: taken, cost: &cost)
        where !sources.filter.excludes(fuzzy.text) {
            ranked.append(Suggestion(text: fuzzy.text, kind: .correction, score: fuzzy.score))
        }
    }
    return ranked
}

/// Summed completion terms per display text, before the exact-typed drop and filter.
private func completionScores(typed: String, ctx: LineContext, sources: RankingSources,
                              cost: inout SearchCost) -> [String: Double] {
    let w = sources.weights
    var scores: [String: Double] = [:]

    if let english = sources.english {
        let weight = ctx.kind == .command ? w.englishInCommand : w.english
        cost.variantsProbed += 1
        for word in english.completions(typed: typed, limit: 40, scanned: &cost.entriesScanned) {
            scores[word.text, default: 0] += Double(word.score) / 255 * weight
        }
    }
    if ctx.kind != .prose, let commands = sources.commands {
        let found = commands.candidates(
            segmentWords: ctx.segmentWords, typed: typed, afterPipe: ctx.afterPipe, limit: 20,
            scanned: &cost.entriesScanned)
        for word in found {
            scores[word.text, default: 0] += Double(word.score) / 255 * w.commands
        }
    }
    let learnedSource = sources.learned.unigram.learnedSource()
    for (text, count) in learnedMatches(typed: typed, source: learnedSource, cost: &cost) {
        scores[text, default: 0] += learnedTerm(count: count, saturation: w.learnedSaturation)
    }
    for (text, term) in screenTerms(typed: typed, pool: sources.screen, weight: w.screen, cost: &cost) {
        scores[text, default: 0] += term
    }
    if let previous = ctx.previousWord, !previous.isEmpty {
        addContext(previous: previous, typed: typed, sources: sources, to: &scores, cost: &cost)
        addTrigramContext(ctx: ctx, previous: previous, typed: typed, sources: sources, to: &scores, cost: &cost)
    }
    return scores
}

/// Learned tokens that case-match `typed`, keyed by display text (the highest count
/// wins when two stored forms display alike). The prefix index is byte-exact, so it
/// is probed with the first typed character in each case and then narrowed with
/// ``caseMatchedForm(typed:candidate:)``; probing the whole typed prefix would miss
/// mixed-case words such as `GitHub` for `gith`. Tokens with a zero count (faded
/// to nothing) are skipped.
private func learnedMatches(typed: String, source: any CandidateSource, cost: inout SearchCost) -> [String: UInt32] {
    guard let first = typed.first else { return [:] }
    let lead = String(first)
    var probes: [String] = []
    for probe in [lead, lead.lowercased(), lead.uppercased()] where !probes.contains(probe) {
        probes.append(probe)
    }
    var out: [String: UInt32] = [:]
    for probe in probes {
        let found = source.candidates(forPrefix: probe)
        cost.variantsProbed += 1
        cost.entriesScanned += found.count
        // An indexed token whose estimate faded to 0 is not a learned word now.
        for entry in found where entry.count > 0 {
            guard let display = caseMatchedForm(typed: typed, candidate: entry.token) else { continue }
            out[display] = max(out[display] ?? 0, entry.count)
        }
    }
    return out
}

/// Screen-pool words that case-match `typed`, scored `weight * (1 - rankIndex / poolCount)`
/// where `rankIndex` is the word's position in the whole pool, newest first.
private func screenTerms(typed: String, pool: OutputHarvest, weight: Double,
                         cost: inout SearchCost) -> [String: Double] {
    let all = pool.candidates(forPrefix: "")
    cost.entriesScanned += all.count
    guard !all.isEmpty else { return [:] }
    let poolCount = Double(all.count)
    var out: [String: Double] = [:]
    for (rankIndex, entry) in all.enumerated() {
        guard let display = caseMatchedForm(typed: typed, candidate: entry.token) else { continue }
        let term = weight * (1 - Double(rankIndex) / poolCount)
        out[display] = max(out[display] ?? 0, term)
    }
    return out
}

/// Adds the bigram-context bonus to candidates already in `scores` that are known
/// successors of `previous` (English successor table and learned bigrams).
private func addContext(previous: String, typed: String, sources: RankingSources, to scores: inout [String: Double],
                        cost: inout SearchCost) {
    let w = sources.weights
    if let english = sources.english {
        let successors = english.successors(of: previous, limit: 64)
        cost.variantsProbed += 1
        cost.entriesScanned += successors.count
        for next in successors {
            guard let display = caseMatchedForm(typed: typed, candidate: next.text), scores[display] != nil else {
                continue
            }
            scores[display, default: 0] += w.context * Double(next.score) / 255
        }
    }
    let learnedNext = sources.learned.bigram.candidates(after: previous.lowercased())
    cost.variantsProbed += 1
    cost.entriesScanned += learnedNext.count
    var best: [String: UInt32] = [:]
    for entry in learnedNext where entry.count > 0 {
        guard let display = caseMatchedForm(typed: typed, candidate: entry.token), scores[display] != nil else {
            continue
        }
        best[display] = max(best[display] ?? 0, entry.count)
    }
    for (display, count) in best {
        scores[display, default: 0] += w.context * learnedTerm(count: count, saturation: w.learnedSaturation)
    }
}

/// The two folded context words a trigram lookup uses (`first`, `second`), or `nil`
/// when no trigram may be consulted: there is no second-previous word, either word is
/// empty, or the previous word is itself a secret value (it follows a secret flag or
/// header), which must never seed a prediction.
private func trigramContextWords(ctx: LineContext, previous: String) -> (first: String, second: String)? {
    guard let first = ctx.previousWord2, !first.isEmpty, !previous.isEmpty else { return nil }
    guard !isSecretValueToken(previous, precededBy: first) else { return nil }
    return (first.lowercased(), previous.lowercased())
}

/// Adds trigram successors of the last two words to next-word `scores`: English
/// trigram terms (`weight * s/255 * kindWeight * trigramNextWord`) and learned trigram
/// terms (`weight * learnedTerm * trigramNextWord`), summed with the bigram terms.
private func addTrigramNextWord(ctx: LineContext, previous: String, weight: Double,
                                sources: RankingSources, to scores: inout [String: Double],
                                cost: inout SearchCost) {
    guard let words = trigramContextWords(ctx: ctx, previous: previous) else { return }
    let w = sources.weights
    if let table = sources.englishTrigrams {
        let kindWeight = ctx.kind == .command ? w.englishInCommand : w.english
        let successors = table.successors(of: words.first, words.second, limit: 20)
        cost.variantsProbed += 1
        cost.entriesScanned += successors.count
        for next in successors {
            scores[next.text, default: 0] += weight * (Double(next.score) / 255) * kindWeight * w.trigramNextWord
        }
    }
    var best: [String: UInt32] = [:]
    let learnedNext = sources.learned.trigram.candidates(after: words.first, words.second)
    cost.variantsProbed += 1
    cost.entriesScanned += learnedNext.count
    for entry in learnedNext where entry.count > 0 {
        best[entry.token] = max(best[entry.token] ?? 0, entry.count)
    }
    for (text, count) in best {
        scores[text, default: 0] += weight * learnedTerm(count: count, saturation: w.learnedSaturation)
            * w.trigramNextWord
    }
}

/// Adds the trigram-context bonus to candidates already in `scores` that are known
/// successors of the last two words (shipped English trigrams and learned trigrams).
/// Nothing is added when the token being typed is a secret value.
private func addTrigramContext(ctx: LineContext, previous: String, typed: String, sources: RankingSources,
                               to scores: inout [String: Double], cost: inout SearchCost) {
    guard !isSecretValueToken(ctx.currentToken, precededBy: ctx.previousWord),
          let words = trigramContextWords(ctx: ctx, previous: previous) else { return }
    let w = sources.weights
    if let table = sources.englishTrigrams {
        let successors = table.successors(of: words.first, words.second, limit: 64)
        cost.variantsProbed += 1
        cost.entriesScanned += successors.count
        for next in successors {
            guard let display = caseMatchedForm(typed: typed, candidate: next.text), scores[display] != nil else {
                continue
            }
            scores[display, default: 0] += w.trigramContext * Double(next.score) / 255
        }
    }
    var best: [String: UInt32] = [:]
    let learnedNext = sources.learned.trigram.candidates(after: words.first, words.second)
    cost.variantsProbed += 1
    cost.entriesScanned += learnedNext.count
    for entry in learnedNext where entry.count > 0 {
        guard let display = caseMatchedForm(typed: typed, candidate: entry.token), scores[display] != nil else {
            continue
        }
        best[display] = max(best[display] ?? 0, entry.count)
    }
    for (display, count) in best {
        scores[display, default: 0] += w.trigramContext * learnedTerm(count: count, saturation: w.learnedSaturation)
    }
}
