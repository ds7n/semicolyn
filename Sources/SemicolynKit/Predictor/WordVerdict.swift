// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only

/// Real word or likely typo, for one whole token (its lookup form). Replaces "is it a
/// dictionary entry" wherever the predictor asks whether a token is spelled as meant: the
/// shipped dictionary holds junk entries (`TGE`, `Teh`, `ADN`) that would otherwise settle
/// a typo. Dictionary scores are log-frequency bytes, so a score difference is a
/// frequency ratio.
enum WordVerdict: Equatable, Sendable {
    /// Settled: a known tool, a learned literal, or an English entry common enough
    /// (score >= ``realWordFloor``) to need no typo search. On a prose line a confident
    /// dictionary typo overrides a learned literal, and a known tool outside command
    /// position.
    case word
    /// A rare English entry (score < ``realWordFloor``) that no fix dominates: a junk
    /// acronym (`EWR`, `ADT`, `GTI`) or a rare real word (`kube`). Still gets the typo
    /// search while typed.
    case weak
    /// A likely typo with a confident correction (the stored form of the best fix).
    case typo(correction: String)
    /// No real word and no confident correction; `nearest` is the best one-edit English
    /// word, if any.
    case unknown(nearest: String?)

    /// Dictionary score at and above which an English entry is settled.
    static let realWordFloor: UInt8 = 55
    /// How far the best fix's weighted score must beat the token's own score (or, for a
    /// token that is no entry, how high it must be) to call the token a typo.
    static let typoMargin = 120

    /// True for `.word` and `.weak`: an English word, a tool or a learned literal, which
    /// keeps its own next-word context.
    var isRealWord: Bool {
        switch self {
        case .word, .weak: return true
        case .typo, .unknown: return false
        }
    }
}

/// True when the English verdict on `token` needs its one-slip fixes: 3+ letters (`'`
/// allowed) and not an entry scored at least ``WordVerdict/realWordFloor`` (`own`).
private func verdictNeedsFixes(_ token: String, own: UInt8?) -> Bool {
    guard token.count >= 3, token.allSatisfy({ $0.isLetter || $0 == "'" }) else { return false }
    return (own ?? 0) < WordVerdict.realWordFloor
}

/// The verdict on `token` from the English dictionary alone, given its own entry score
/// `own` (nil when it is no entry) and its one-slip fixes
/// (``englishOneSlipFixes(for:in:keySlips:cost:)``; only read when the rules below need
/// them). `best` is the fix with the highest static weighted score (ties: UTF-8 text order):
/// - shorter than 3, or not letters only (`'` allowed): `.word` for an entry, else
///   `.unknown(nearest: nil)`;
/// - an entry of score `s`: `.word` when `s >= realWordFloor`, `.typo(best)` when
///   `weighted(best) - s >= typoMargin`, else `.weak`;
/// - no entry: `.typo(best)` when `weighted(best) >= typoMargin`, else `.unknown(nearest: best)`.
func englishVerdict(_ token: String, own: UInt8?, fixes: [OneSlipFix]) -> WordVerdict {
    guard verdictNeedsFixes(token, own: own) else {
        return own == nil ? .unknown(nearest: nil) : .word
    }
    let best = fixes.min { a, b in
        a.staticScore != b.staticScore
            ? a.staticScore > b.staticScore : a.stored.text.utf8.lexicographicallyPrecedes(b.stored.text.utf8)
    }
    let bestScore = best.map { Int($0.staticScore) } ?? 0
    if let own {
        guard let best, bestScore - Int(own) >= WordVerdict.typoMargin else { return .weak }
        return .typo(correction: best.stored.text)
    }
    guard let best else { return .unknown(nearest: nil) }
    return bestScore >= WordVerdict.typoMargin ? .typo(correction: best.stored.text)
        : .unknown(nearest: best.stored.text)
}

/// The verdict on `token` (a lookup form) on a line of kind `proseLine ? .prose : other`.
/// On command and undecided lines a known tool or a learned literal (as typed or
/// lowercased) is `.word` in every position (`git init`, `man sed`, a learned alias). On a
/// prose line a confident English typo wins first, even for a learned literal and for a
/// known tool outside `commandPosition` (`I think tye` reads `the`); otherwise a tool or a
/// learned literal is `.word`. Everything else is ``englishVerdict(_:own:fixes:)``.
/// `commandPosition`: the token stands where a tool name goes (empty segment words, not in
/// quotes). Charges one probe per store consulted, plus the one-slip search only when the
/// English reading needs it (not for an entry at or above the floor); returns the fixes it
/// computed (empty when it did not need them).
func wordVerdictAndFixes(_ token: String, commandPosition: Bool, proseLine: Bool, sources: RankingSources,
                         cost: inout SearchCost) -> (verdict: WordVerdict, fixes: [OneSlipFix]) {
    var isTool = false
    if let commands = sources.commands {
        cost.variantsProbed += 1
        isTool = commands.isKnownTool(token)
    }
    let unigram = sources.learned.unigram
    cost.variantsProbed += 1
    var isLearned = unigram.containsLiteral(token)
    let lower = token.lowercased()
    if !isLearned, lower != token {
        cost.variantsProbed += 1
        isLearned = unigram.containsLiteral(lower)
    }
    if !proseLine, isTool || isLearned { return (.word, []) }
    var own: UInt8?
    var fixes: [OneSlipFix] = []
    if let english = sources.english {
        cost.variantsProbed += 1
        own = english.score(ofFolded: token)
        if verdictNeedsFixes(token, own: own) {
            fixes = englishOneSlipFixes(for: token, in: english, keySlips: .none, cost: &cost)
        }
    }
    let verdict = englishVerdict(token, own: own, fixes: fixes)
    if case .typo = verdict, isLearned || (isTool && !commandPosition) { return (verdict, fixes) }
    if isTool || isLearned { return (.word, fixes) }
    return (verdict, fixes)
}

/// The form of a completed word to use as next-word and trigram context (D5): its confident
/// correction when its verdict is `.typo(c)`, else the word itself. A word in a secret
/// position (`inSecretReach`) is never corrected, and neither is a learned literal in
/// command position (a learned alias keeps its own successors). One slip only.
func contextWord(_ word: String, inSecretReach: Bool, commandPosition: Bool, proseLine: Bool,
                 sources: RankingSources, cost: inout SearchCost) -> String {
    guard !inSecretReach, !word.isEmpty else { return word }
    if commandPosition, sources.learned.unigram.containsLiteral(word)
        || sources.learned.unigram.containsLiteral(word.lowercased()) {
        return word
    }
    if let contraction = contractionForm(of: word, sources: sources, cost: &cost) { return contraction }
    let verdict = wordVerdict(word, commandPosition: commandPosition, proseLine: proseLine, sources: sources,
                              cost: &cost)
    guard case .typo(let correction) = verdict else { return word }
    return correction
}

/// Words typed without their apostrophe that stand for the contraction even though the
/// bare spelling is also a (rare) English word.
let bareContractionsPreferred: Set<String> = ["cant", "wont", "dont", "didnt", "isnt", "im", "ive", "youre", "thats", "whats", "theyre",
                                                "wasnt", "arent"]

/// The contraction `word` was typed for without its apostrophe (`doesnt` reads as
/// `doesn't`, `youre` as `you're`), or nil. Used for next-word context only: a letters-only
/// word with no English successors of its own (or one of ``bareContractionsPreferred``)
/// becomes the first of `word` with `'` before its last letter, or before its last two,
/// that has successors.
func contractionForm(of word: String, sources: RankingSources, cost: inout SearchCost) -> String? {
    guard let english = sources.english, word.count >= 2, word.count <= 9,
          word.allSatisfy({ $0.isASCII && $0.isLetter }) else { return nil }
    let folded = word.lowercased()
    cost.variantsProbed += 1
    guard bareContractionsPreferred.contains(folded)
            || english.successors(of: word, limit: 1).isEmpty else { return nil }
    for tail in [1, 2] where word.count > tail {
        let cut = word.index(word.endIndex, offsetBy: -tail)
        let candidate = String(word[..<cut]) + "'" + String(word[cut...])
        cost.variantsProbed += 1
        if !english.successors(of: candidate, limit: 1).isEmpty { return candidate }
    }
    return nil
}

/// `ctx` with its previous and second-previous words replaced by their
/// ``contextWord(_:inSecretReach:commandPosition:proseLine:sources:cost:)`` forms. Everything
/// else (the token being typed, the raw words the secret rules read) is unchanged.
func correctedContext(_ ctx: LineContext, sources: RankingSources, cost: inout SearchCost) -> LineContext {
    let prose = ctx.kind == .prose
    let previous = ctx.previousWord.map {
        contextWord($0, inSecretReach: isInSecretReach(ctx, back: 1),
                    commandPosition: !ctx.inQuotes && ctx.segmentWords.count == 1, proseLine: prose,
                    sources: sources, cost: &cost)
    }
    let previous2 = ctx.previousWord2.map {
        contextWord($0, inSecretReach: isInSecretReach(ctx, back: 2),
                    commandPosition: !ctx.inQuotes && ctx.segmentWords.count == 2, proseLine: prose,
                    sources: sources, cost: &cost)
    }
    guard previous != ctx.previousWord || previous2 != ctx.previousWord2 else { return ctx }
    return LineContext(kind: ctx.kind, segmentWords: ctx.segmentWords, afterPipe: ctx.afterPipe,
                       currentToken: ctx.currentToken, previousWord: previous, previousWord2: previous2,
                       inQuotes: ctx.inQuotes, recentRawWords: ctx.recentRawWords)
}

/// True when `word` (a lookup form) should not be learned because it reads as a typo (D3):
/// letters only, not a known tool or learned literal, and either a confident typo or not a
/// dictionary entry with some English word one edit away. English words, common or rare
/// (`.weak`, D3a), are never typos.
func looksLikeTypo(_ word: String, sources: RankingSources) -> Bool {
    guard !word.isEmpty, word.allSatisfy(\.isLetter) else { return false }
    if sources.commands?.isKnownTool(word) == true { return false }
    let unigram = sources.learned.unigram
    if unigram.containsLiteral(word) || unigram.containsLiteral(word.lowercased()) { return false }
    var cost = SearchCost()
    switch wordVerdict(word, commandPosition: false, proseLine: false, sources: sources, cost: &cost) {
    case .typo: return true
    case .unknown(let nearest): return nearest != nil
    case .word, .weak: return false
    }
}

/// ``wordVerdictAndFixes(_:commandPosition:proseLine:sources:cost:)``'s verdict alone.
func wordVerdict(_ token: String, commandPosition: Bool, proseLine: Bool, sources: RankingSources,
                 cost: inout SearchCost) -> WordVerdict {
    wordVerdictAndFixes(token, commandPosition: commandPosition, proseLine: proseLine, sources: sources,
                        cost: &cost).verdict
}
