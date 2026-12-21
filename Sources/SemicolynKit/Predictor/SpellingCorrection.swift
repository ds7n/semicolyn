// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only

private let spellingAlphabet: [Character] = Array("abcdefghijklmnopqrstuvwxyz'")

/// What one Damerau edit did to the typed word.
enum EditKind: Equatable, Sendable {
    case deletion
    case transposition
    case insertion
    /// One character replaced; `adjacent` is true when the two keys touch on QWERTY
    /// (see ``areKeyboardNeighbors(_:_:)``), the likeliest slip of the finger.
    case substitution(adjacent: Bool)

    /// How plausible the edit is, `0...1`, multiplying a candidate's score. Only a
    /// substitution between keys that do NOT touch is discounted (a finger rarely
    /// lands two keys away); every other edit is full strength.
    var factor: Double {
        if case .substitution(adjacent: false) = self { return EditKind.distantSubstitutionFactor }
        return 1.0
    }

    /// The discount for a substitution between non-adjacent keys.
    static let distantSubstitutionFactor = 0.8
}

/// A word one Damerau edit from the typed word.
struct EditVariant: Equatable, Sendable {
    let text: String
    let kind: EditKind
}

/// Damerau edit-distance-1 variants of `word`: deletes, adjacent transposes, replaces
/// and inserts over `alphabet`, each tagged with its ``EditKind``. A string reachable
/// by several edits appears once, with the most plausible kind. Never contains `word`
/// itself. Order is deterministic (deletes, transposes, replaces, inserts; left to right).
func editDistanceOneVariants(of word: [Character], alphabet: [Character]) -> [EditVariant] {
    var out: [EditVariant] = []
    var indexOf: [String: Int] = [:]
    let original = String(word)
    func add(_ chars: [Character], _ kind: EditKind) {
        let text = String(chars)
        guard text != original else { return }
        guard let i = indexOf[text] else {
            indexOf[text] = out.count
            out.append(EditVariant(text: text, kind: kind))
            return
        }
        if kind.factor > out[i].kind.factor { out[i] = EditVariant(text: text, kind: kind) }
    }
    let n = word.count
    for i in 0..<n {
        var w = word
        w.remove(at: i)
        add(w, .deletion)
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
            add(w, .substitution(adjacent: areKeyboardNeighbors(word[i], c)))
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
/// Keyboard weighting: a word reached by replacing a letter with a key that does NOT
/// touch it on QWERTY keeps only ``EditKind/distantSubstitutionFactor`` of its
/// dictionary score (rounded, at least 1), so it ranks below an equally common word
/// reached by a touching key, a transposition, a deletion or an insertion.
public func spellingCorrections(for typed: String, in dictionary: WordDictionary, limit: Int) -> [ScoredWord] {
    var cost = SearchCost()
    return spellingCorrections(for: typed, in: dictionary, limit: limit, cost: &cost)
}

/// ``spellingCorrections(for:in:limit:)``, charging one probe to `cost` for the
/// dictionary-word guard and one per variant looked up.
func spellingCorrections(for typed: String, in dictionary: WordDictionary, limit: Int,
                         cost: inout SearchCost) -> [ScoredWord] {
    guard limit > 0, typed.count >= 3 else { return [] }
    guard typed.allSatisfy({ $0.isLetter || $0 == "'" }) else { return [] }
    let folded = typed.lowercased()
    cost.variantsProbed += 1
    guard !dictionary.containsFolded(folded) else { return [] }
    let capitalize = typed.first?.isUppercase ?? false

    var found: [ScoredWord] = []
    for variant in editDistanceOneVariants(of: Array(folded), alphabet: spellingAlphabet) {
        cost.variantsProbed += 1
        guard var word = dictionary.bestStoredForm(ofFolded: variant.text) else { continue }
        if capitalize, let first = word.text.first {
            word = ScoredWord(text: first.uppercased() + word.text.dropFirst(), score: word.score)
        }
        found.append(ScoredWord(text: word.text, score: weightedScore(word.score, variant.kind)))
    }
    let ranked = found.sorted { a, b in
        a.score != b.score ? a.score > b.score : a.text.utf8.lexicographicallyPrecedes(b.text.utf8)
    }
    return Array(ranked.prefix(limit))
}

/// `score` scaled by the edit's plausibility factor, rounded, never below 1.
func weightedScore(_ score: UInt8, _ kind: EditKind) -> UInt8 {
    UInt8(max(1, (Double(score) * kind.factor).rounded()))
}
