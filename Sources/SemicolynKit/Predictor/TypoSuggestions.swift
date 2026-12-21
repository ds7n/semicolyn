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
    /// The search runs only when fewer than this many ordinary completions were found.
    static let triggerBelow = 3
    /// Hard cap on the one-edit prefixes examined per keystroke. Variants are taken
    /// likeliest first (transposes, touching-key replacements, deletes, inserts, then
    /// other replacements), so a word of up to 7 letters keeps every one of the first
    /// four groups (at most 230 variants) and a longer one loses its last inserts
    /// first.
    static let maxVariants = 256
    /// Shortest variant that is probed (a 2-letter prefix matches too much).
    static let minVariantLength = 3
    /// Hard cap on fuzzy chips offered.
    static let maxResults = 3
    /// Completions kept per source for each variant (after the privacy filter).
    static let probeLimit = 5
    /// Completions requested from a source before the filter, so a few excluded words
    /// cannot crowd out the clean ones.
    static let probeScan = 16
    /// Letters substituted and inserted.
    static let alphabet: [Character] = Array("abcdefghijklmnopqrstuvwxyz")

    /// Priority of an edit kind: likeliest slips first, so a cap drops the least likely.
    private static func rank(_ kind: EditKind) -> Int {
        switch kind {
        case .transposition: return 0
        case .substitution(adjacent: true): return 1
        case .deletion: return 2
        case .insertion: return 3
        case .substitution(adjacent: false): return 4
        }
    }

    /// The one-edit prefixes of `typed` to probe: likeliest edits first, at most
    /// ``maxVariants``, each at least ``minVariantLength`` long, never `typed` itself
    /// and never `typed` plus appended letters (an ordinary completion already covers
    /// those). Empty when `typed` is shorter than ``minTypedLength``.
    static func variants(of typed: String) -> [EditVariant] {
        guard typed.count >= minTypedLength else { return [] }
        let lower = Array(typed.lowercased())
        let all = editDistanceOneVariants(of: Array(typed), alphabet: alphabet)
        let kept = all.enumerated().filter { _, variant in
            variant.text.count >= minVariantLength && !Array(variant.text.lowercased()).starts(with: lower)
        }
        let ordered = kept.sorted { a, b in
            let (ra, rb) = (rank(a.element.kind), rank(b.element.kind))
            return ra != rb ? ra < rb : a.offset < b.offset
        }
        return ordered.prefix(maxVariants).map(\.element)
    }
}

/// Whole-word typo corrections for the typed token beyond the English dictionary:
/// tool names when the token is in command position and is not a known tool (`gti`
/// to `git`), and learned literals anywhere. Scored `weights.correction` times the
/// source term times the edit plausibility factor. `[]` when the token is not typo
/// searchable or is already a finished word. The read-time privacy filter is applied
/// to every offered text; the secret-value gate is the caller's.
/// Every tool-name and learned-literal lookup is charged one probe to `cost`.
func extraCorrections(typed: String, ctx: LineContext, sources: RankingSources,
                      cost: inout SearchCost) -> [String: Double] {
    guard isTypoSearchable(typed), !isFinishedWord(typed, sources: sources, cost: &cost) else { return [:] }
    let folded = typed.lowercased()
    let bases = folded == typed ? [typed] : [typed, folded]
    let w = sources.weights
    var out: [String: Double] = [:]
    func offer(_ text: String, _ score: Double) {
        guard !sources.filter.excludes(text) else { return }
        out[text] = max(out[text] ?? 0, score)
    }
    if ctx.segmentWords.isEmpty, !ctx.inQuotes, let commands = sources.commands {
        for base in bases {
            for variant in editDistanceOneVariants(of: Array(base), alphabet: tokenAlphabet) {
                cost.variantsProbed += 1
                guard let score = commands.toolScore(named: variant.text) else { continue }
                offer(variant.text, w.correction * Double(score) / 255 * variant.kind.factor)
            }
        }
    }
    let unigram = sources.learned.unigram
    for base in bases {
        for variant in editDistanceOneVariants(of: Array(base), alphabet: tokenAlphabet) {
            cost.variantsProbed += 1
            guard unigram.containsLiteral(variant.text) else { continue }
            let count = roundedUpCount(unigram.estimate(variant.text))
            guard count > 0 else { continue }
            offer(variant.text,
                  w.correction * learnedTerm(count: count, saturation: w.learnedSaturation) * variant.kind.factor)
        }
    }
    return out
}

/// Fuzzy prefix completions: words that complete a prefix ONE EDIT away from `typed`
/// (`porgr` finds `program` through `progr`), for when `typed` itself completes to
/// little. At most ``FuzzyPrefix/maxResults`` chips, each scored
/// `weights.fuzzyPrefix * edit factor * source term` (`score/255` for English and command
/// words, the learned-count term for learned ones, English halved on a command line) so they sit below ordinary completions and corrections.
/// Words in `taken`, words that complete `typed` itself and the typed word are left to
/// the ordinary path. Probes at most ``FuzzyPrefix/maxVariants`` variants, each with
/// one O(log n) existence check before any scan. The read-time filter is applied to
/// every offered text; the secret-value gate is the caller's. The chips are corrections (accepting one replaces
/// the typed token).
func fuzzyPrefixCandidates(typed: String, ctx: LineContext, sources: RankingSources,
                           taken: Set<String>, cost: inout SearchCost) -> [(text: String, score: Double)] {
    guard isTypoSearchable(typed) else { return [] }
    let w = sources.weights
    let lowerTyped = typed.lowercased()
    let takenFolded = Set(taken.map { $0.lowercased() })
    var best: [String: Double] = [:]
    /// Offers `text` unless the ordinary path owns it (any case) or the filter excludes
    /// it; returns whether it counted toward the per-source `probeLimit`.
    func offer(_ text: String, term: Double, _ variant: EditVariant) -> Bool {
        let folded = text.lowercased()
        guard text != typed, !takenFolded.contains(folded), !folded.hasPrefix(lowerTyped),
              !sources.filter.excludes(text) else { return false }
        best[text] = max(best[text] ?? 0, w.fuzzyPrefix * variant.kind.factor * term)
        return true
    }
    let learnedSource = sources.learned.unigram.learnedSource()
    for variant in FuzzyPrefix.variants(of: typed) {
        if let english = sources.english, probe(&cost, english.hasWord(withFoldedPrefix: variant.text)) {
            let weight = ctx.kind == .command ? w.englishInCommand : w.english
            var kept = 0
            cost.variantsProbed += 1
            for word in english.completions(typed: variant.text, limit: FuzzyPrefix.probeScan,
                                            scanned: &cost.entriesScanned) {
                guard kept < FuzzyPrefix.probeLimit else { break }
                if offer(word.text, term: Double(word.score) / 255 * weight, variant) { kept += 1 }
            }
        }
        if ctx.kind != .prose, let commands = sources.commands {
            let found = commands.candidates(
                segmentWords: ctx.segmentWords, typed: variant.text, afterPipe: ctx.afterPipe,
                limit: FuzzyPrefix.probeScan, scanned: &cost.entriesScanned)
            // Plain `score / 255`: the command weight (3.0) would push a one-edit-away
            // prefix above a whole-word correction, the opposite of "lower weight".
            var kept = 0
            for word in found {
                guard kept < FuzzyPrefix.probeLimit else { break }
                if offer(word.text, term: Double(word.score) / 255, variant) { kept += 1 }
            }
        }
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
            if offer(entry.token, term: term, variant) { keptLearned += 1 }
        }
    }
    let ranked = best.sorted { a, b in
        a.value != b.value ? a.value > b.value : a.key.utf8.lexicographicallyPrecedes(b.key.utf8)
    }
    return ranked.prefix(FuzzyPrefix.maxResults).map { (text: $0.key, score: $0.value) }
}

/// Charges one probe to `cost` and passes `found` through, for a lookup inside a condition.
private func probe(_ cost: inout SearchCost, _ found: Bool) -> Bool {
    cost.variantsProbed += 1
    return found
}
