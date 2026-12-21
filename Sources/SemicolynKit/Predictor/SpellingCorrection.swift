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
    var cost = SearchCost()
    return spellingCorrections(for: typed, in: dictionary, limit: limit, cost: &cost)
}

/// ``spellingCorrections(for:in:limit:)`` with the user's learned key slips lifting the
/// replacements they explain (none by default), charging one probe to `cost` for the
/// dictionary-word guard and one per variant looked up.
func spellingCorrections(for typed: String, in dictionary: WordDictionary, limit: Int,
                         keySlips: KeySlips = .none, cost: inout SearchCost) -> [ScoredWord] {
    guard limit > 0, typed.count >= 3 else { return [] }
    guard typed.allSatisfy({ $0.isLetter || $0 == "'" }) else { return [] }
    let folded = typed.lowercased()
    cost.variantsProbed += 1
    guard !dictionary.containsFolded(folded) else { return [] }
    let capitalize = typed.first?.isUppercase ?? false

    var found: [ScoredWord] = []
    for variant in editDistanceOneVariants(of: Array(folded), alphabet: spellingAlphabet, keySlips: keySlips) {
        cost.variantsProbed += 1
        guard var word = dictionary.bestStoredForm(ofFolded: variant.text) else { continue }
        if capitalize, let first = word.text.first {
            word = ScoredWord(text: first.uppercased() + word.text.dropFirst(), score: word.score)
        }
        found.append(ScoredWord(text: word.text, score: weightedScore(word.score, factor: variant.factor)))
    }
    let ranked = found.sorted { a, b in
        a.score != b.score ? a.score > b.score : a.text.utf8.lexicographicallyPrecedes(b.text.utf8)
    }
    return Array(ranked.prefix(limit))
}

/// `score` scaled by an edit's plausibility `factor`, rounded, clamped to 1...255 (a
/// learned slip can lift a factor above 1.0).
func weightedScore(_ score: UInt8, factor: Double) -> UInt8 {
    UInt8(min(255, max(1, (Double(score) * factor).rounded())))
}
