// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import SemicolynKit

/// SplitMix64 (Steele, Lea and Flood): a tiny, fully deterministic 64-bit generator, so a
/// replay with typos is reproducible from its seed on every platform.
public struct SplitMix64: Sendable {
    private var state: UInt64

    public init(seed: UInt64) {
        state = seed
    }

    /// The next 64-bit output.
    public mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    /// A uniform double in `0..<1` from the top 53 bits of ``next()``.
    public mutating func nextDouble() -> Double {
        Double(next() >> 11) * 0x1.0p-53
    }

    /// A value in `0..<bound` (`bound` must be positive; modulo bias is negligible here).
    public mutating func nextInt(below bound: Int) -> Int {
        precondition(bound > 0, "bound must be positive")
        return Int(next() % UInt64(bound))
    }
}

/// QWERTY key geometry for the harness's typo model: key centres in key-width units, as on
/// the iPhone keyboard (row 0 `qwertyuiop` at x = col + 0.5, row 1 `asdfghjkl` at
/// x = col + 1.0, row 2 `zxcvbnm` at x = col + 2.0, rows 1.0 apart). Two keys touch when
/// their centres are at most ``touchRadius`` apart.
public enum HarnessKeyboard {
    /// Centre distance up to which two keys count as touching.
    public static let touchRadius = 1.5

    private static let centres: [Character: (x: Double, y: Double)] = {
        var out: [Character: (x: Double, y: Double)] = [:]
        for (row, keys, offset) in [(0, "qwertyuiop", 0.5), (1, "asdfghjkl", 1.0), (2, "zxcvbnm", 2.0)] {
            for (col, key) in keys.enumerated() { out[key] = (Double(col) + offset, Double(row)) }
        }
        return out
    }()

    /// Lowercase ASCII letters in alphabetical order.
    public static let letters: [Character] = Array("abcdefghijklmnopqrstuvwxyz")

    /// Centre distance between two letter keys (case-insensitive), nil for a non-letter.
    public static func distance(_ a: Character, _ b: Character) -> Double? {
        guard let p = centres[Character(a.lowercased())], let q = centres[Character(b.lowercased())] else {
            return nil
        }
        return ((p.x - q.x) * (p.x - q.x) + (p.y - q.y) * (p.y - q.y)).squareRoot()
    }

    /// The other letters whose keys touch `key`, alphabetical; empty for a non-letter.
    public static func touching(_ key: Character) -> [Character] {
        letters.filter { other in
            guard other != Character(key.lowercased()), let d = distance(key, other) else { return false }
            return d <= touchRadius
        }
    }

    /// The letters that neither equal nor touch `key`, alphabetical; empty for a non-letter.
    public static func far(_ key: Character) -> [Character] {
        letters.filter { other in
            guard other != Character(key.lowercased()), let d = distance(key, other) else { return false }
            return d > touchRadius
        }
    }
}

/// One keyboard slip the harness injects into a word.
public enum TypoKind: CaseIterable, Equatable, Sendable {
    case touchingSubstitution
    case transposition
    case omission
    case extraTouchingKey
    case doubledLetter
    case farSubstitution
    case extraFarKey
    case twoTouchingSubstitutions

    /// The fixed error mix, in percent (sums to 100), in `allCases` order.
    public var percent: Int {
        switch self {
        case .touchingSubstitution: return 40
        case .transposition: return 15
        case .omission: return 15
        case .extraTouchingKey: return 10
        case .doubledLetter: return 5
        case .farSubstitution: return 5
        case .extraFarKey: return 5
        case .twoTouchingSubstitutions: return 5
        }
    }

    /// The kind a uniform draw in `0..<100` selects, cumulative over `allCases` order.
    public static func forDraw(_ draw: Int) -> TypoKind {
        precondition((0..<100).contains(draw), "draw must be in 0..<100")
        var upper = 0
        for kind in allCases {
            upper += kind.percent
            if draw < upper { return kind }
        }
        return .twoTouchingSubstitutions
    }
}

/// `replacement` in the case of `original`.
private func matchingCase(_ replacement: Character, of original: Character) -> Character {
    original.isUppercase ? Character(replacement.uppercased()) : replacement
}

/// `word` with one slip of `kind`, every random choice taken from `draw(n)` (a value in
/// `0..<n`), so a test can force each choice. `word` must be 3+ ASCII letters.
///
/// - touching / far substitution: position `draw(n)`, replaced by entry `draw(k)` of the
///   key's touching / far letters (alphabetical), in the original letter's case;
/// - transposition: pair `draw(k)` among the adjacent pairs of different letters (a word
///   with none, such as `aaa`, gets a touching substitution instead);
/// - omission: position `draw(n)` removed;
/// - extra touching / far key: inserted at gap `draw(n + 1)`, entry `draw(k)` of the letters
///   touching either neighbouring letter / touching and equal to neither, in the case of the
///   letter before the gap (the first letter at gap 0);
/// - doubled letter: position `draw(n)` typed twice;
/// - two touching substitutions: positions `i = draw(n)` and `draw(n - 1)` (skipping `i`),
///   the lower position replaced first, each as a touching substitution.
public func injectTypo(_ word: String, kind: TypoKind, draw: (Int) -> Int) -> String {
    var chars = Array(word)
    let n = chars.count
    func substitute(_ i: Int, from pool: (Character) -> [Character]) {
        let options = pool(chars[i])
        guard !options.isEmpty else { return }
        chars[i] = matchingCase(options[draw(options.count)], of: chars[i])
    }
    func insert(from pool: ([Character]) -> [Character]) {
        let gap = draw(n + 1)
        let neighbours = [gap > 0 ? chars[gap - 1] : nil, gap < n ? chars[gap] : nil].compactMap { $0 }
        let options = pool(neighbours.map { Character($0.lowercased()) })
        guard !options.isEmpty else { return }
        let caseSource = gap > 0 ? chars[gap - 1] : chars[0]
        chars.insert(matchingCase(options[draw(options.count)], of: caseSource), at: gap)
    }
    switch kind {
    case .touchingSubstitution:
        substitute(draw(n), from: HarnessKeyboard.touching)
    case .transposition:
        let pairs = (0..<(n - 1)).filter { chars[$0].lowercased() != chars[$0 + 1].lowercased() }
        guard !pairs.isEmpty else { return injectTypo(word, kind: .touchingSubstitution, draw: draw) }
        let i = pairs[draw(pairs.count)]
        chars.swapAt(i, i + 1)
    case .omission:
        chars.remove(at: draw(n))
    case .extraTouchingKey:
        insert { neighbours in
            HarnessKeyboard.letters.filter { key in
                neighbours.contains { HarnessKeyboard.touching($0).contains(key) }
            }
        }
    case .doubledLetter:
        let i = draw(n)
        chars.insert(chars[i], at: i + 1)
    case .farSubstitution:
        substitute(draw(n), from: HarnessKeyboard.far)
    case .extraFarKey:
        insert { neighbours in
            HarnessKeyboard.letters.filter { key in
                neighbours.allSatisfy { $0 != key && !HarnessKeyboard.touching($0).contains(key) }
            }
        }
    case .twoTouchingSubstitutions:
        let i = draw(n)
        var j = draw(n - 1)
        if j >= i { j += 1 }
        substitute(min(i, j), from: HarnessKeyboard.touching)
        substitute(max(i, j), from: HarnessKeyboard.touching)
    }
    return String(chars)
}

/// One corpus line as typed with injected slips, and the words that were meant.
public struct TypoLine: Equatable, Sendable {
    /// The line the harness types (space-separated tokens, slips applied).
    public let typed: String
    /// Per space-separated token: the intended lookup word (``lookupWord(fromToken:)``).
    public let intendedWords: [String]
    /// Per token: whether a slip was injected.
    public let hasTypo: [Bool]

    public init(typed: String, intendedWords: [String], hasTypo: [Bool]) {
        self.typed = typed
        self.intendedWords = intendedWords
        self.hasTypo = hasTypo
    }
}

/// True for a word of 3 or more ASCII letters, the words the typo model touches.
func isTypoEligible(_ word: String) -> Bool {
    word.count >= 3 && word.allSatisfy { $0.isASCII && $0.isLetter }
}

/// `line` with slips: each token whose lookup word is 3+ ASCII letters draws
/// `rng.nextDouble()`, and when it is below `rate` draws a kind (``TypoKind/forDraw(_:)``
/// over `rng.nextInt(below: 100)`) and the kind's choices, then has its word replaced by
/// ``injectTypo(_:kind:draw:)`` (surrounding punctuation kept). Draw order is fixed, so a
/// seed reproduces the same slips.
public func injectTypos(into line: String, rate: Double, rng: inout SplitMix64) -> TypoLine {
    var typedTokens: [String] = []
    var intended: [String] = []
    var hasTypo: [Bool] = []
    for token in line.split(separator: " ", omittingEmptySubsequences: false).map(String.init) {
        let parts = lookupWord(fromToken: token)
        intended.append(parts.word)
        guard isTypoEligible(parts.word), rng.nextDouble() < rate else {
            typedTokens.append(token)
            hasTypo.append(false)
            continue
        }
        let kind = TypoKind.forDraw(rng.nextInt(below: 100))
        let slipped = injectTypo(parts.word, kind: kind) { rng.nextInt(below: $0) }
        typedTokens.append(parts.leading + slipped + parts.trailing)
        hasTypo.append(slipped != parts.word)
    }
    return TypoLine(typed: typedTokens.joined(separator: " "), intendedWords: intended, hasTypo: hasTypo)
}
