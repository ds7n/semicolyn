// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// The iPhone QWERTY letter keys as points, and how plausible a slip between two of them
/// is. Key centres are in key-width units: row 0 `qwertyuiop` at x = col + 0.5, row 1
/// `asdfghjkl` at x = col + 1.0, row 2 `zxcvbnm` at x = col + 2.0 (`z` sits under `s`,
/// `m` under `k`), rows 1.0 apart. Pure and static: a table lookup, no layout detection.
/// Case-insensitive; a "letter" here is one of the 26 ASCII letter keys.
package enum KeyboardGeometry {
    /// Centre distance up to which two keys touch: same-row neighbours (1.0), the
    /// top-to-middle diagonals (1.118, `f` and `g` for `t`) and the middle-to-bottom
    /// straight (1.0) and diagonal (1.414) neighbours. The nearest pair that does not
    /// touch is 1.803 apart (`t`/`d`).
    package static let touchRadius = 1.5

    /// Each step of 0.5 key widths past ``touchRadius`` multiplies a substitution's
    /// plausibility by this (0.4 at distance 2.0, 0.16 at 2.5).
    static let falloffBase = 0.4

    /// The lowest substitution factor between two letters (reached from about 3.13 on).
    static let falloffFloor = 0.05

    /// The factor of a substitution with a non-letter (digits, `-`, `_`, `.`, `'`): the
    /// value every non-touching substitution had before the graded model, so tool and
    /// literal corrections over the token alphabet keep their strength.
    static let nonLetterFactor = 0.8

    /// The extra keys that are spelling slips rather than fat fingers (`truely`,
    /// `arguement`), repaired at full strength wherever they sit.
    static let vowels: Set<Character> = ["a", "e", "i", "o", "u"]

    private static let centres: [Character: (x: Double, y: Double)] = {
        var out: [Character: (x: Double, y: Double)] = [:]
        for (row, keys, offset) in [(0, "qwertyuiop", 0.5), (1, "asdfghjkl", 1.0), (2, "zxcvbnm", 2.0)] {
            for (col, key) in keys.enumerated() { out[key] = (Double(col) + offset, Double(row)) }
        }
        return out
    }()

    /// `c` lowercased when it is one of the 26 letter keys, else nil.
    private static func key(_ c: Character) -> Character? {
        guard c.isASCII, c.isLetter else { return nil }
        return Character(c.lowercased())
    }

    /// True when `c` is one of the 26 ASCII letter keys (either case).
    static func isLetterKey(_ c: Character) -> Bool { key(c) != nil }

    /// Centre distance between two letter keys (case-insensitive), nil when either is
    /// not a letter.
    package static func keyDistance(_ a: Character, _ b: Character) -> Double? {
        guard let ka = key(a), let kb = key(b), let p = centres[ka], let q = centres[kb] else { return nil }
        return ((p.x - q.x) * (p.x - q.x) + (p.y - q.y) * (p.y - q.y)).squareRoot()
    }

    /// True when `a` and `b` are different letter keys within ``touchRadius`` of each
    /// other. Symmetric; false for a non-letter and for a key and itself.
    static func touches(_ a: Character, _ b: Character) -> Bool {
        guard key(a) != key(b), let d = keyDistance(a, b) else { return false }
        return d <= touchRadius
    }

    /// The plausibility of a slip between keys `distance` apart: 1.0 up to
    /// ``touchRadius``, then `max(0.05, 0.4^(2 x (distance - 1.5)))`, continuous at 1.5.
    static func falloff(distance: Double) -> Double {
        guard distance > touchRadius else { return 1.0 }
        return max(falloffFloor, pow(falloffBase, 2 * (distance - touchRadius)))
    }

    /// How plausible it is that the finger hit `hit` aiming for `intended`, `0...1`: 1.0
    /// for touching (or equal) keys, graded down by distance for letters further apart
    /// (see ``falloff(distance:)``), ``nonLetterFactor`` when either is not a letter.
    /// Symmetric.
    package static func substitutionFactor(intended: Character, hit: Character) -> Double {
        guard let d = keyDistance(intended, hit) else { return nonLetterFactor }
        return falloff(distance: d)
    }

    /// How plausible it is that `extra` was typed by mistake between `before` and `after`
    /// (the typed letters beside it, nil at a word edge), `0...1`. Full strength when
    /// `extra` is not a letter or a neighbour is not one, when `extra` is a vowel (a
    /// spelling slip), when it equals a neighbour (`thhe`) or touches one (`tghe`);
    /// otherwise the best ``substitutionFactor(intended:hit:)`` against its neighbours
    /// (`xthe`: 0.16 against `t`). Full strength when it has no neighbours at all.
    static func extraKeyFactor(_ extra: Character, before: Character?, after: Character?) -> Double {
        guard let removed = key(extra) else { return 1.0 }
        let neighbours = [before, after].compactMap { $0 }
        guard !neighbours.isEmpty, neighbours.allSatisfy(isLetterKey) else { return 1.0 }
        if vowels.contains(removed) { return 1.0 }
        return neighbours.map { substitutionFactor(intended: $0, hit: removed) }.max() ?? 1.0
    }
}

/// The user's learned key slips (intended key, key actually hit), read by the typo search
/// to lift the substitution factor of a slip the user habitually makes. Each pair carries a
/// learned term in `0...1`; an unknown pair, or any non-letter, has term 0. ``none`` (no
/// learned slips) leaves every factor at its static value.
struct KeySlips: Equatable, Sendable {
    /// No learned slips: every term is 0.
    static let none = KeySlips()

    /// How much a saturated learned slip multiplies its lifted factor (1.25x at term 1).
    static let keySlipBoost = 0.25

    private var terms: [Int: Double] = [:]

    init() {}

    /// Slips from (intended, hit, term) triples; terms are clamped to `0...1` and pairs
    /// that are not two letter keys are ignored.
    init(terms: [(intended: Character, hit: Character, term: Double)]) {
        for entry in terms {
            guard let index = Self.index(entry.intended, entry.hit) else { continue }
            self.terms[index] = min(1, max(0, entry.term))
        }
    }

    private static let letters: [Character] = Array("abcdefghijklmnopqrstuvwxyz")

    private static func index(_ intended: Character, _ hit: Character) -> Int? {
        guard KeyboardGeometry.isLetterKey(intended), KeyboardGeometry.isLetterKey(hit),
              let i = letters.firstIndex(of: Character(intended.lowercased())),
              let h = letters.firstIndex(of: Character(hit.lowercased())) else { return nil }
        return i * letters.count + h
    }

    /// The learned term for hitting `hit` while aiming for `intended`, `0...1`; 0 when
    /// nothing was learned for the pair.
    func term(intended: Character, hit: Character) -> Double {
        guard !terms.isEmpty, let index = Self.index(intended, hit) else { return 0 }
        return terms[index] ?? 0
    }

    /// `base` (a static substitution factor) lifted by the learned term `t` of the pair:
    /// `(base + (1 - base) x t) x (1 + keySlipBoost x t)`; exactly `base` when `t` is 0.
    func factor(base: Double, intended: Character, hit: Character) -> Double {
        let t = term(intended: intended, hit: hit)
        guard t > 0 else { return base }
        return (base + (1 - base) * t) * (1 + Self.keySlipBoost * t)
    }
}
