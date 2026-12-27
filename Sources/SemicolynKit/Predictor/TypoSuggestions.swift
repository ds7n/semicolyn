// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// Characters tool names and learned literals are made of (variants are drawn from
/// these): lowercase letters, digits, `-`, `_` and `.`.
private let tokenAlphabet: [Character] = Array("abcdefghijklmnopqrstuvwxyz0123456789-_.")

/// True when `typed` is long enough and made only of characters a tool name or a
/// learned literal is made of, so a typo search over it is meaningful.
private func isTypoSearchable(_ typed: String) -> Bool {
    typed.count >= 3 && typed.allSatisfy { $0.isLetter || $0.isNumber || "-_.'".contains($0) }
}

/// The fuzzy-prefix search and its cost bounds. The ranker runs on every keystroke on
/// the device, so every limit here is a constant and `variants(of:)` is the only
/// thing that fans out.
enum FuzzyPrefix {
    /// Shortest typed prefix that is searched (shorter ones have too many neighbors).
    static let minTypedLength = 3
    /// Hard cap on the one-edit prefixes examined per keystroke. Variants are taken
    /// likeliest first (highest factor, then transposes, replacements, deletes, inserts),
    /// so a longer word loses its least plausible edits first.
    static let maxVariants = 256
    /// Shortest variant that is probed (a 2-letter prefix matches too much).
    static let minVariantLength = 3
    /// Hard cap on prefix-completion chips offered (fuzzy and two-slip, over all ladder steps).
    static let maxResults = 3
    /// Completions kept per source for each variant (after the privacy filter).
    static let probeLimit = 5
    /// Completions requested from a source before the filter, so a few excluded words
    /// cannot crowd out the clean ones.
    static let probeScan = 16
    /// Letters substituted and inserted.
    static let alphabet: [Character] = Array("abcdefghijklmnopqrstuvwxyz")

    /// The one-edit prefixes of `typed` to probe: likeliest edits first (factor desc,
    /// learned key slips included, then ``EditKind/order``, then generation order), at
    /// most ``maxVariants``, each at least ``minVariantLength`` long, never `typed` itself
    /// and never `typed` plus appended letters (an ordinary completion already covers
    /// those). Empty when `typed` is shorter than ``minTypedLength``.
    static func variants(of typed: String, keySlips: KeySlips = .none) -> [EditVariant] {
        guard typed.count >= minTypedLength else { return [] }
        let lower = Array(typed.lowercased())
        let all = editDistanceOneVariants(of: Array(typed), alphabet: alphabet, keySlips: keySlips)
        let kept = all.enumerated().filter { _, variant in
            variant.text.count >= minVariantLength && !Array(variant.text.lowercased()).starts(with: lower)
        }
        let ordered = kept.sorted { a, b in
            if a.element.factor != b.element.factor { return a.element.factor > b.element.factor }
            let (ra, rb) = (a.element.kind.order, b.element.kind.order)
            return ra != rb ? ra < rb : a.offset < b.offset
        }
        return ordered.prefix(maxVariants).map(\.element)
    }
}

/// Typo candidates gathered over the ladder steps that ran, merged per text and source so
/// the overall caps and the command-position fix slots can be applied once at the end.
struct TypoCandidates {
    /// One whole-word fix text's best score per source.
    struct Fix: Equatable {
        /// A tool-name fix over a near edit (command position only): fix slot A.
        var nearTool = 0.0
        /// An English fix (one-slip, the verdict's far correction, two-slip), before the
        /// command-position discount.
        var english = 0.0
        /// Any other source: a learned literal, a tool-name fix over a far edit.
        var other = 0.0
    }

    /// One prefix-completion text's best score per source.
    struct Prefix: Equatable {
        /// English, before the line-kind (or command-position) English weight.
        var english = 0.0
        /// Command tree or learned literals.
        var other = 0.0
    }

    var fixes: [String: Fix] = [:]
    var prefixes: [String: Prefix] = [:]
    /// True once a candidate (or an ordinary completion) with settled standing was found:
    /// a tool or command-tree candidate, a learned literal, or an English word whose
    /// dictionary score is at least ``WordVerdict/realWordFloor``. Stops the ladder.
    var plausible = false
}

/// What one typo search knows about the typed token and its line.
struct TypoSearch {
    let typed: String
    let ctx: LineContext
    let sources: RankingSources
    /// The pass's command scope (nil on a prose line or without a command tree).
    let scope: CommandScope?
    /// Folded texts of the ordinary completions, which keep their own chip.
    let completionsFolded: Set<String>
    /// The typed token stands where a tool name goes.
    let commandPosition: Bool
    /// Tool-name fixes may run: command position, not itself a known tool.
    let toolFixes: Bool
    /// The user's learned key slips: they lift the scores of the edits they explain and
    /// reorder variants, never the ladder step an edit belongs to (static factors decide).
    var keySlips: KeySlips = .none

    /// Runs the widening ladder (plan D4, D10) for a token whose verdict is not `.word`:
    /// step 1 always (near one-slip whole-word fixes from English, tool names and learned
    /// literals; the verdict's own correction even when far; near fuzzy prefixes); step 2
    /// (two touching slips, English, whole word and prefix) only for 4+ letters and while
    /// nothing plausible was found; step 3 (one far slip over the step-1 sources) only while
    /// still nothing plausible. Candidates are never filtered for plausibility: they compete
    /// in the overall caps.
    func ladder(verdict: WordVerdict, englishFixes: [OneSlipFix], plausibleCompletion: Bool,
                cost: inout SearchCost) -> TypoCandidates {
        var pool = TypoCandidates()
        pool.plausible = plausibleCompletion
        guard isTypoSearchable(typed) else { return pool }
        let toolVariants = wholeWordVariants()
        let fuzzyVariants = FuzzyPrefix.variants(of: typed, keySlips: keySlips)
        var verdictFix: OneSlipFix?
        if case .typo(let correction) = verdict {
            verdictFix = englishFixes.first { $0.stored.text == correction }
        }

        // Step 1: near.
        addEnglish(englishFixes.filter { $0.isNear || $0 == verdictFix }, to: &pool)
        addToolAndLearned(toolVariants.filter(\.kind.isNear), to: &pool, cost: &cost)
        addFuzzy(fuzzyVariants.filter(\.kind.isNear), to: &pool, cost: &cost)
        // Step 2: two touching slips, English only.
        if !pool.plausible, typed.count >= TwoSlip.minTypedLength,
           typed.allSatisfy({ $0.isLetter || $0 == "'" }) {
            addTwoSlips(to: &pool, cost: &cost)
        }
        // Step 3: one far slip.
        if !pool.plausible {
            addEnglish(englishFixes.filter { !$0.isNear && $0 != verdictFix }, to: &pool)
            addToolAndLearned(toolVariants.filter { !$0.kind.isNear }, to: &pool, cost: &cost)
            addFuzzy(fuzzyVariants.filter { !$0.kind.isNear }, to: &pool, cost: &cost)
        }
        return pool
    }

    /// Step 1's near tool-name fixes alone, for a settled token in command position that is
    /// not a known tool (a learned literal or an English entry such as `gti`).
    func nearToolFixes(cost: inout SearchCost) -> TypoCandidates {
        var pool = TypoCandidates()
        guard toolFixes, isTypoSearchable(typed) else { return pool }
        let near = wholeWordVariants().filter(\.kind.isNear)
        addToolAndLearned(near, learned: false, to: &pool, cost: &cost)
        return pool
    }

    /// Step 1's English whole-word fixes alone, for a secret value: near fixes and the
    /// verdict's own correction, static geometry. No other source looks near a secret.
    func secretValueFixes(verdict: WordVerdict, englishFixes: [OneSlipFix]) -> TypoCandidates {
        var pool = TypoCandidates()
        guard verdict != .word else { return pool }
        var verdictFix: OneSlipFix?
        if case .typo(let correction) = verdict {
            verdictFix = englishFixes.first { $0.stored.text == correction }
        }
        addEnglish(englishFixes.filter { $0.isNear || $0 == verdictFix }, to: &pool)
        return pool
    }

    /// The one-edit variants of the typed token (as typed, and folded when that differs)
    /// over the tool and literal alphabet; computing them probes nothing.
    private func wholeWordVariants() -> [EditVariant] {
        let folded = typed.lowercased()
        let bases = folded == typed ? [typed] : [typed, folded]
        return bases.flatMap { editDistanceOneVariants(of: Array($0), alphabet: tokenAlphabet, keySlips: keySlips) }
    }

    private func addEnglish(_ fixes: [OneSlipFix], to pool: inout TypoCandidates) {
        let w = sources.weights
        for fix in fixes where !sources.filter.excludes(fix.text) {
            pool.fixes[fix.text, default: .init()].english =
                max(pool.fixes[fix.text]?.english ?? 0, w.correction * Double(fix.score) / 255)
            if fix.stored.score >= WordVerdict.realWordFloor { pool.plausible = true }
        }
    }

    /// Tool-name fixes (command position, not a known tool) and learned-literal fixes over
    /// `variants`, each charged one probe per store looked up.
    private func addToolAndLearned(_ variants: [EditVariant], learned: Bool = true, to pool: inout TypoCandidates,
                                   cost: inout SearchCost) {
        let w = sources.weights
        if toolFixes, let commands = sources.commands {
            for variant in variants {
                cost.variantsProbed += 1
                guard let score = commands.toolScore(named: variant.text),
                      !sources.filter.excludes(variant.text) else { continue }
                let value = w.correction * Double(score) / 255 * variant.factor
                if variant.kind.isNear {
                    pool.fixes[variant.text, default: .init()].nearTool =
                        max(pool.fixes[variant.text]?.nearTool ?? 0, value)
                } else {
                    pool.fixes[variant.text, default: .init()].other = max(pool.fixes[variant.text]?.other ?? 0, value)
                }
                pool.plausible = true
            }
        }
        guard learned else { return }
        let unigram = sources.learned.unigram
        for variant in variants {
            cost.variantsProbed += 1
            guard unigram.containsLiteral(variant.text), !sources.filter.excludes(variant.text) else { continue }
            let count = roundedUpCount(unigram.estimate(variant.text))
            guard count > 0 else { continue }
            let value = w.correction * learnedTerm(count: count, saturation: w.learnedSaturation) * variant.factor
            pool.fixes[variant.text, default: .init()].other = max(pool.fixes[variant.text]?.other ?? 0, value)
            pool.plausible = true
        }
    }

    /// Fuzzy prefix completions: words that complete a prefix ONE EDIT away from `typed`
    /// (`porgr` finds `program` through `progr`), scored `weights.fuzzyPrefix * edit factor *
    /// source term` (`score/255` for English and command words, the learned-count term for
    /// learned ones; the English weight is applied at the end). Each variant pays one
    /// O(log n) existence check per source before any scan; at most
    /// ``FuzzyPrefix/probeLimit`` words per source per variant. Never plausible.
    private func addFuzzy(_ variants: [EditVariant], to pool: inout TypoCandidates, cost: inout SearchCost) {
        let w = sources.weights
        let learnedSource = sources.learned.unigram.learnedSource()
        for variant in variants {
            let factor = w.fuzzyPrefix * variant.factor
            if let english = sources.english {
                addEnglishPrefixes(of: variant.text, english: english, factor: factor, to: &pool, cost: &cost)
            }
            if let scope, scope.hasEntry(withFoldedPrefix: variant.text, cost: &cost) {
                // Plain `score / 255`: the command weight (3.0) would push a one-edit-away
                // prefix above a whole-word correction, the opposite of "lower weight".
                var kept = 0
                for word in scope.candidates(typed: variant.text, limit: FuzzyPrefix.probeScan,
                                             scanned: &cost.entriesScanned) {
                    guard kept < FuzzyPrefix.probeLimit else { break }
                    if offer(word.text, other: factor * Double(word.score) / 255, to: &pool) { kept += 1 }
                }
            }
            cost.variantsProbed += 1
            guard sources.learned.unigram.hasLiteral(withPrefix: variant.text) else { continue }
            let learnedRun = learnedSource.candidates(forPrefix: variant.text)
            cost.variantsProbed += 1
            cost.entriesScanned += learnedRun.count
            let learned = learnedRun
                .filter { $0.count > 0 }
                .sorted { $0.count != $1.count ? $0.count > $1.count : $0.token.utf8.lexicographicallyPrecedes($1.token.utf8) }
            var keptLearned = 0
            for entry in learned {
                guard keptLearned < FuzzyPrefix.probeLimit else { break }
                let term = learnedTerm(count: entry.count, saturation: w.learnedSaturation)
                if offer(entry.token, other: factor * term, to: &pool) { keptLearned += 1 }
            }
        }
    }

    /// English completions of `prefix`, offered as prefix chips at `factor * score/255`
    /// (one existence probe, then the completion run).
    private func addEnglishPrefixes(of prefix: String, english: WordDictionary, factor: Double,
                                    to pool: inout TypoCandidates, cost: inout SearchCost) {
        cost.variantsProbed += 1
        guard english.hasWord(withFoldedPrefix: prefix) else { return }
        var kept = 0
        cost.variantsProbed += 1
        for word in english.completions(typed: prefix, limit: FuzzyPrefix.probeScan, scanned: &cost.entriesScanned) {
            guard kept < FuzzyPrefix.probeLimit else { break }
            if offer(word.text, english: factor * Double(word.score) / 255, to: &pool) { kept += 1 }
        }
    }

    /// Offers a prefix chip unless the ordinary path owns it (any case: an ordinary
    /// completion, a word completing `typed` itself, the typed word) or the filter excludes
    /// it; returns whether it counted toward the per-source ``FuzzyPrefix/probeLimit``.
    private func offer(_ text: String, english: Double = 0, other: Double = 0,
                       to pool: inout TypoCandidates) -> Bool {
        let folded = text.lowercased()
        guard text != typed, !completionsFolded.contains(folded), !folded.hasPrefix(typed.lowercased()),
              !sources.filter.excludes(text) else { return false }
        var entry = pool.prefixes[text] ?? .init()
        entry.english = max(entry.english, english)
        entry.other = max(entry.other, other)
        pool.prefixes[text] = entry
        return true
    }

    /// Step 2: two touching slips (D8), English only. Each variant pays one existence
    /// probe; a hit pays for the whole-word lookup and the prefix run. Whole-word fixes
    /// score `correction * weighted(score, factor)`, prefix chips
    /// `fuzzyPrefix * factor * score/255`, `factor` carrying ``TwoSlip/factor``.
    private func addTwoSlips(to pool: inout TypoCandidates, cost: inout SearchCost) {
        guard let english = sources.english else { return }
        let w = sources.weights
        let capitalize = typed.first?.isUppercase ?? false
        for variant in twoSlipVariants(of: typed, keySlips: keySlips) {
            cost.variantsProbed += 1
            guard english.hasWord(withFoldedPrefix: variant.text) else { continue }
            cost.variantsProbed += 1
            if let word = english.bestStoredForm(ofFolded: variant.text) {
                var text = word.text
                if capitalize, let first = text.first { text = first.uppercased() + text.dropFirst() }
                if !sources.filter.excludes(text) {
                    let value = w.correction * Double(weightedScore(word.score, factor: variant.factor)) / 255
                    pool.fixes[text, default: .init()].english = max(pool.fixes[text]?.english ?? 0, value)
                    if word.score >= WordVerdict.realWordFloor { pool.plausible = true }
                }
            }
            var kept = 0
            cost.variantsProbed += 1
            for word in english.completions(typed: variant.text, limit: FuzzyPrefix.probeScan,
                                            scanned: &cost.entriesScanned) {
                guard kept < FuzzyPrefix.probeLimit else { break }
                if offer(word.text, english: w.fuzzyPrefix * variant.factor * Double(word.score) / 255,
                         to: &pool) { kept += 1 }
            }
        }
    }
}

/// The typo chips from `pool`, after the overall caps: at most 2 whole-word fixes and
/// ``FuzzyPrefix/maxResults`` prefix completions, over every ladder step that ran.
///
/// Fix slots (command position with a near tool-name fix): slot A holds the best near
/// tool fix, slot B the best other fix (English, learned literals), a text qualifying for
/// both taking one at its higher score; with no other fix slot B takes the second best near
/// tool fix. For a `.weak` or `.unknown` token there, English candidates (fixes and prefix
/// chips) are weighted by `englishInCommand`, once. Otherwise the best 2 fixes by score.
/// A fix whose text is an ordinary completion or the typed token is dropped; prefix chips
/// never repeat a chosen fix (any case).
func typoChips(_ pool: TypoCandidates, search: TypoSearch, verdict: WordVerdict,
               completionTexts: Set<String>) -> [Suggestion] {
    let w = search.sources.weights
    let eligible = pool.fixes.filter { !completionTexts.contains($0.key) && $0.key != search.typed }
    let hasNearTool = search.commandPosition && eligible.values.contains { $0.nearTool > 0 }
    let uncertain: Bool
    switch verdict {
    case .weak, .unknown: uncertain = true
    case .word, .typo: uncertain = false
    }
    let discount = hasNearTool && uncertain
    func otherScore(_ f: TypoCandidates.Fix) -> Double {
        max(f.english * (discount ? w.englishInCommand : 1), f.other)
    }
    func bestScore(_ f: TypoCandidates.Fix) -> Double { max(f.nearTool, otherScore(f)) }
    func best(_ items: [(key: String, value: Double)]) -> (key: String, value: Double)? {
        items.filter { $0.value > 0 }.min { a, b in
            a.value != b.value ? a.value > b.value : a.key.utf8.lexicographicallyPrecedes(b.key.utf8)
        }
    }

    var chosen: [(text: String, score: Double)] = []
    if hasNearTool {
        let tools = eligible.map { (key: $0.key, value: $0.value.nearTool) }
        if let a = best(tools), let fixA = eligible[a.key] {
            chosen.append((a.key, bestScore(fixA)))
            let others = eligible.filter { $0.key != a.key }.map { (key: $0.key, value: otherScore($0.value)) }
            if let b = best(others), let fixB = eligible[b.key] {
                chosen.append((b.key, bestScore(fixB)))
            } else if let b = best(tools.filter { $0.key != a.key }), let fixB = eligible[b.key] {
                chosen.append((b.key, bestScore(fixB)))
            }
        }
    } else {
        var all = eligible.map { (key: $0.key, value: bestScore($0.value)) }
        while chosen.count < 2, let top = best(all) {
            chosen.append((top.key, top.value))
            all.removeAll { $0.key == top.key }
        }
    }
    var out = chosen.map { Suggestion(text: $0.text, kind: .correction, score: $0.score, repair: .wholeWord) }

    let chosenFolded = Set(chosen.map { $0.text.lowercased() })
    let englishWeight = discount || search.ctx.kind == .command ? w.englishInCommand : w.english
    let prefixes = pool.prefixes
        .filter { !chosenFolded.contains($0.key.lowercased()) }
        .map { (key: $0.key, value: max($0.value.english * englishWeight, $0.value.other)) }
        .filter { $0.value > 0 }
        .sorted { a, b in a.value != b.value ? a.value > b.value : a.key.utf8.lexicographicallyPrecedes(b.key.utf8) }
    out += prefixes.prefix(FuzzyPrefix.maxResults).map {
        Suggestion(text: $0.key, kind: .correction, score: $0.value, repair: .prefix)
    }
    return out
}
