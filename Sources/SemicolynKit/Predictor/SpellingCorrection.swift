// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only

private let spellingAlphabet: [Character] = Array("abcdefghijklmnopqrstuvwxyz'")

/// What one Damerau edit did to the typed word, with its static plausibility.
enum EditKind: Equatable, Sendable {
    /// One typed character removed: the repair of an extra key. `factor` is
    /// ``KeyboardGeometry/extraKeyFactor(_:before:after:)`` of the removed key.
    case deletion(factor: Double)
    case transposition
    /// One character added: the repair of an omitted key, full strength.
    case insertion
    /// One typed character replaced: `factor` is
    /// ``KeyboardGeometry/substitutionFactor(intended:hit:)`` of the two keys.
    case substitution(factor: Double)

    /// How plausible the edit is, `0...1`, multiplying a candidate's score. Static: it
    /// never includes the user's learned slips (``EditVariant/factor`` does).
    var factor: Double {
        switch self {
        case .deletion(let factor), .substitution(let factor): return factor
        case .transposition, .insertion: return 1.0
        }
    }

    /// A static factor at or above this makes an edit **near** (touching letters,
    /// non-letters, transpositions, insertions, a doubled, touching or vowel extra key);
    /// below it, **far**. Letter factors are 1.0 or at most 0.577, so the split is clean.
    static let nearThreshold = 0.8

    /// True when the edit is near (see ``nearThreshold``).
    var isNear: Bool { factor >= Self.nearThreshold }

    /// Tie-break order among equally plausible edits: transpositions, substitutions,
    /// deletions, insertions.
    var order: Int {
        switch self {
        case .transposition: return 0
        case .substitution: return 1
        case .deletion: return 2
        case .insertion: return 3
        }
    }
}

/// A word one Damerau edit from the typed word.
struct EditVariant: Equatable, Sendable {
    let text: String
    /// The edit, with its static factor (near/far reads this).
    let kind: EditKind
    /// The factor that scores the variant: `kind.factor`, lifted for a substitution the
    /// user habitually makes (``KeySlips``). Can exceed 1.0.
    let factor: Double

    init(text: String, kind: EditKind, factor: Double) {
        self.text = text
        self.kind = kind
        self.factor = factor
    }

    /// A variant scored by its static factor.
    init(text: String, kind: EditKind) {
        self.init(text: text, kind: kind, factor: kind.factor)
    }
}

/// Damerau edit-distance-1 variants of `word`: deletes, adjacent transposes, replaces
/// and inserts over `alphabet`, each tagged with its ``EditKind``. A replacement's factor
/// is lifted by `keySlips` (none by default). A string reachable by several edits appears
/// once, with the highest factor (the first generated on a tie). Never contains `word`
/// itself. Order is deterministic (deletes, transposes, replaces, inserts; left to right).
func editDistanceOneVariants(of word: [Character], alphabet: [Character],
                             keySlips: KeySlips = .none) -> [EditVariant] {
    var out: [EditVariant] = []
    var indexOf: [String: Int] = [:]
    let original = String(word)
    func add(_ chars: [Character], _ kind: EditKind, factor: Double? = nil) {
        let text = String(chars)
        guard text != original else { return }
        let variant = EditVariant(text: text, kind: kind, factor: factor ?? kind.factor)
        guard let i = indexOf[text] else {
            indexOf[text] = out.count
            out.append(variant)
            return
        }
        if variant.factor > out[i].factor { out[i] = variant }
    }
    let n = word.count
    for i in 0..<n {
        var w = word
        w.remove(at: i)
        let factor = KeyboardGeometry.extraKeyFactor(word[i], before: i > 0 ? word[i - 1] : nil,
                                                     after: i + 1 < n ? word[i + 1] : nil)
        add(w, .deletion(factor: factor))
    }
    if n > 1 {
        for i in 0..<(n - 1) {
            var w = word
            w.swapAt(i, i + 1)
            add(w, .transposition)
        }
    }
    for i in 0..<n {
        for c in alphabet where c != word[i] {
            var w = word
            w[i] = c
            let base = KeyboardGeometry.substitutionFactor(intended: c, hit: word[i])
            add(w, .substitution(factor: base), factor: keySlips.factor(base: base, intended: c, hit: word[i]))
        }
    }
    for i in 0...n {
        for c in alphabet {
            var w = word
            w.insert(c, at: i)
            add(w, .insertion)
        }
    }
    return out
}

/// Spelling suggestions for `typed`: dictionary words one Damerau edit away, best
/// first (score desc, then text UTF-8 asc), capped at `limit`. Suggestions only,
/// the caller never applies them automatically. Returns `[]` when `typed` is
/// shorter than 3 characters, contains anything but letters and `'`, or is already
/// a dictionary word. A capitalized first letter in `typed` is carried over.
///
/// Keyboard weighting: each word keeps its edit's factor of its dictionary score
/// (rounded, clamped to 1...255): a replacement graded by key distance
/// (``KeyboardGeometry/substitutionFactor(intended:hit:)``), an extra key graded by its
/// neighbours (``KeyboardGeometry/extraKeyFactor(_:before:after:)``), a transposition or
/// an omitted letter at full strength.
public func spellingCorrections(for typed: String, in dictionary: WordDictionary, limit: Int) -> [ScoredWord] {
    guard !dictionary.containsFolded(typed.lowercased()) else { return [] }
    var cost = SearchCost()
    return spellingCorrections(for: typed, in: dictionary, limit: limit, cost: &cost)
}

/// Spelling suggestions for `typed` with NO dictionary-word guard: a dictionary word gets
/// its one-edit neighbours too (the ranker gates this with ``WordVerdict``). The user's
/// learned key slips lift the replacements they explain (none by default). Charges one
/// probe per variant looked up. Otherwise as ``spellingCorrections(for:in:limit:)``.
func spellingCorrections(for typed: String, in dictionary: WordDictionary, limit: Int,
                         keySlips: KeySlips = .none, cost: inout SearchCost) -> [ScoredWord] {
    guard limit > 0 else { return [] }
    let fixes = englishOneSlipFixes(for: typed, in: dictionary, keySlips: keySlips, cost: &cost)
    return fixes.prefix(limit).map { ScoredWord(text: $0.text, score: $0.score) }
}

/// One dictionary word one Damerau edit from the typed word.
struct OneSlipFix: Equatable, Sendable {
    /// The display text: the stored form, first letter uppercased when the typed word's is.
    let text: String
    /// The stored form and its dictionary score.
    let stored: ScoredWord
    /// The dictionary score weighted by the edit's scoring factor (learned key slips
    /// included), rounded and clamped to 1...255: what ranks the fix.
    let score: UInt8
    /// The dictionary score weighted by the edit's static factor: what the word verdict
    /// reads (learned slips never change a verdict).
    let staticScore: UInt8
    /// True when the edit is near (``EditKind/isNear``, static).
    let isNear: Bool
}

/// Every dictionary word one Damerau edit from `typed` (near and far), best first (`score`
/// desc, then display text UTF-8 asc). `[]` when `typed` is shorter than 3 characters or
/// holds anything but letters and `'`. Charges one probe per variant looked up.
func englishOneSlipFixes(for typed: String, in dictionary: WordDictionary, keySlips: KeySlips = .none,
                         cost: inout SearchCost) -> [OneSlipFix] {
    guard typed.count >= 3, typed.allSatisfy({ $0.isLetter || $0 == "'" }) else { return [] }
    let folded = typed.lowercased()
    let capitalize = typed.first?.isUppercase ?? false
    var found: [OneSlipFix] = []
    for variant in editDistanceOneVariants(of: Array(folded), alphabet: spellingAlphabet, keySlips: keySlips) {
        cost.variantsProbed += 1
        guard let word = dictionary.bestStoredForm(ofFolded: variant.text) else { continue }
        var text = word.text
        if capitalize, let first = text.first { text = first.uppercased() + text.dropFirst() }
        found.append(OneSlipFix(text: text, stored: word, score: weightedScore(word.score, factor: variant.factor),
                                staticScore: weightedScore(word.score, factor: variant.kind.factor),
                                isNear: variant.kind.isNear))
    }
    return found.sorted { a, b in
        a.score != b.score ? a.score > b.score : a.text.utf8.lexicographicallyPrecedes(b.text.utf8)
    }
}

/// A word two touching-key substitutions from the typed word (plan D8).
struct TwoSlipVariant: Equatable, Sendable {
    let text: String
    /// ``TwoSlip/factor`` times the two substitutions' factors (1.0 each, lifted by learned
    /// key slips).
    let factor: Double
}

/// The two-slip search's bounds (plan D8, D10 step 2).
enum TwoSlip {
    /// Hard cap on the two-slip variants generated per keystroke.
    static let maxVariants = 1_024
    /// The extra factor on a two-slip candidate, so a one-slip fix outranks an equally
    /// common two-slip one.
    static let factor = 0.6
    /// Shortest typed token searched (a 3-letter word with 2 of 3 letters wrong is noise).
    static let minTypedLength = 4

    private static let letters: [Character] = Array("abcdefghijklmnopqrstuvwxyz")

    /// The letter keys touching `hit`, in the order variants are generated: learned slip
    /// term desc (the user's habitual misses first), then alphabetical.
    static func touchingKeys(of hit: Character, keySlips: KeySlips) -> [Character] {
        letters.filter { KeyboardGeometry.touches($0, hit) }
            .enumerated()
            .sorted { a, b in
                let (ta, tb) = (keySlips.term(intended: a.element, hit: hit), keySlips.term(intended: b.element, hit: hit))
                return ta != tb ? ta > tb : a.offset < b.offset
            }
            .map(\.element)
    }
}

/// The words two touching-key substitutions from `typed`: every pair of positions
/// (i < j), each replaced by a key touching the typed one (static geometry only: learned
/// key slips reorder the keys, never widen the set). Generated in (i, j) order, then key
/// order (``TwoSlip/touchingKeys(of:keySlips:)``), capped at `limit` (``TwoSlip/maxVariants``), so a
/// long token loses its last position pairs first. Replaced keys are lowercase; other
/// characters keep their case. A position holding a non-letter is never replaced.
func twoSlipVariants(of typed: String, keySlips: KeySlips = .none,
                     limit: Int = TwoSlip.maxVariants) -> [TwoSlipVariant] {
    let chars = Array(typed)
    let keys = chars.map { TwoSlip.touchingKeys(of: $0, keySlips: keySlips) }
    var out: [TwoSlipVariant] = []
    for i in chars.indices {
        for j in chars.indices where j > i {
            for a in keys[i] {
                for b in keys[j] {
                    guard out.count < limit else { return out }
                    var w = chars
                    w[i] = a
                    w[j] = b
                    let factor = TwoSlip.factor * keySlips.factor(base: 1.0, intended: a, hit: chars[i])
                        * keySlips.factor(base: 1.0, intended: b, hit: chars[j])
                    out.append(TwoSlipVariant(text: String(w), factor: factor))
                }
            }
        }
    }
    return out
}

/// `score` scaled by an edit's plausibility `factor`, rounded, clamped to 1...255 (a
/// learned slip can lift a factor above 1.0).
func weightedScore(_ score: UInt8, factor: Double) -> UInt8 {
    UInt8(min(255, max(1, (Double(score) * factor).rounded())))
}
