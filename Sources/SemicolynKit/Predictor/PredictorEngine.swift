// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// The runtime facade: one type the app records into and queries for suggestions,
/// composing the write-time privacy filter, the learned stores, the shipped
/// English dictionary and command tree, and the single ranker. Holds no I/O: the app
/// loads its inputs (``LearnedStore``, the bundled dictionaries) and flushes `state`
/// back. See `2026-06-21-predictor-engine-design`.
public struct PredictorEngine: Sendable {
    private var learned: LearnedState
    /// Ephemeral output-token context (not persisted); screen words for the ranker.
    private var output: OutputHarvest
    /// Harvest context carried across `harvest(output:)` chunks: escape-filter state,
    /// the last complete token (for the secret-flag check) and an unfinished
    /// trailing token (UTF-8) joined with the start of the next chunk.
    private var harvestFilter = ANSIByteFilter()
    private var harvestPrevious: String?
    /// The previous harvested token was an auth scheme dropped as a secret header's
    /// value (`Authorization: Bearer`): the next token is the credential. Mirrors
    /// `InputTokenTracker.credentialFollowsScheme`.
    private var harvestCredentialPending = false
    private var harvestPartial: [UInt8] = []
    /// The cursor jumped next to or inside the token being read, so it may be only pieces
    /// of the word on screen.
    private var harvestBroken = false
    /// Exclusion rules: applied at write time by `record` and `harvest`, and
    /// re-applied at read time by every suggestion query as a safety net.
    public var filter: TokenFilter
    /// Shipped English dictionary; `nil` adds nothing.
    private let english: WordDictionary?
    /// Shipped command tree; `nil` adds nothing.
    private let commands: CommandTree?
    /// Shipped English trigram table; `nil` adds nothing.
    private let englishTrigrams: (any TrigramSuccessorSource)?
    /// Single-ranker weights.
    public var weights: RankingWeights
    /// `false` for a private ("Don't learn from my typing") session: ``record`` and
    /// ``harvest(_:)`` are no-ops, so nothing typed or shown is learned, while
    /// ``suggestions(line:lineOptedOut:limit:)`` still ranks the shipped dictionaries
    /// (and whatever `learned` the engine was built with).
    public let learns: Bool
    /// Set while the foreground program is full screen or a REPL (privacy P-M6, see
    /// ``LearningPause``): like `learns: false`, ``record`` and ``harvest(_:)`` do
    /// nothing, and the harvest context resets so no token spans the pause. Suggestions
    /// keep working. Defaults to `false`.
    public var learningPaused = false

    /// Applies the session's resolved pause (`resolvedLearningPause`): any pause stops
    /// recording and harvesting; `nil` resumes learning.
    public mutating func apply(learningPause pause: LearningPause?) {
        learningPaused = pause != nil
    }

    /// An engine for the single ranker (``suggestions(line:lineOptedOut:limit:)``),
    /// reading the shipped English dictionary and command tree. Either may be `nil`
    /// (that source then adds nothing). `learns: false` makes a private engine
    /// (see ``learns``). `englishTrigrams` is an optional shipped two-word successor
    /// table (default none). `learningPause` is the pause already in effect.
    public init(learned: LearnedState, english: WordDictionary?, commands: CommandTree?,
                filter: TokenFilter = .init(), weights: RankingWeights = .init(),
                learns: Bool = true, englishTrigrams: (any TrigramSuccessorSource)? = nil,
                learningPause: LearningPause? = nil) {
        // Built already paused when a pause is in effect (suggestions off, a full-screen
        // program), so it is never unpaused while waiting for the first pause update.
        self.learningPaused = learningPause != nil
        self.englishTrigrams = englishTrigrams
        self.learns = learns
        self.learned = learned
        self.output = OutputHarvest(capacity: 512)
        self.filter = filter
        self.english = english
        self.commands = commands
        self.weights = weights
    }

    /// L6 frequency-graduation tier, ephemeral, never persisted (not part of
    /// `LearnedState`). Defers learning until a token recurs across N distinct
    /// contexts, so a once-typed secret never enters the suggestable store.
    private var graduation = GraduationTier()

    /// The slip events of the last committed line (D9), ephemeral: folded into
    /// `learned.slips` at the next ``beginLine()``, dropped by ``forgetLastLine()``.
    private var slipJournal: [SlipEvent] = []

    /// The current learned state, for the app to flush via ``LearnedStore``.
    public var state: LearnedState { learned }

    /// Learn `count` occurrences of `token`, optionally as the successor of
    /// `previous`. Write-time privacy is applied here, once: an excluded `token` is
    /// learned nowhere; an excluded `previous` suppresses only the adjacency (the
    /// non-excluded `token` is still a unigram). Data recorded through this path
    /// never needs read-time filtering; but `suggestions` also re-applies `filter`
    /// as a safety net, since a bundled dictionary (unlike `record`) can carry an
    /// excluded token (e.g. profanity) that never passed through this gate.
    ///
    /// Normalization: the learned form is `lookupWord(fromToken: token).word` (a
    /// token that is only punctuation is not recorded), and the bigram is keyed on
    /// the previous token's lookup word lowercased, the key every bigram read uses.
    ///
    /// Trigrams: `secondPrevious` is the token before `previous`. A trigram is learned
    /// only when both context tokens are word-like (a pipe or other punctuation-only
    /// token on either side ends the chain, as it does for bigrams), neither is
    /// excluded, and it graduates with its token exactly as the bigram does.
    ///
    /// L6: tokens are deferred until they recur across N distinct contexts; see
    /// ``GraduationTier``.
    ///
    /// L7: `echoConfirmed` and `optedOut` thread through to ``LearnConfidence``.
    /// A token with `.low` confidence graduates count-only (no stored literal) so it
    /// never surfaces as a completion, the core secret-exclusion invariant.
    public mutating func record(_ token: String, count: UInt32 = 1, after previous: String? = nil,
                                secondPrevious: String? = nil, echoConfirmed: Bool = true, optedOut: Bool = false,
                                accepted: Bool = false) {
        guard learns, !learningPaused else { return }
        // Normalize: learn the lookup word (surrounding punctuation trimmed; paths and
        // flags whole). Both the raw token and the word must pass the filter, so
        // trimming can never let an excluded form through.
        guard !filter.excludes(token) else { return }
        let word = lookupWord(fromToken: token).word
        guard !word.isEmpty, !filter.excludes(word) else { return }
        // L7: derive graduation confidence from all visible layers. High iff the
        // echo oracle confirmed the character, the line was not marked opted-out,
        // and neither form is in the soft entropy band (L5 near-miss).
        let nearMiss = filter.isPatternAdjacent(token) || filter.isPatternAdjacent(word)
        let confidence: LearnConfidence = (echoConfirmed && !optedOut && !nearMiss) ? .high : .low
        // D3: a typo is not learned (a tapped chip never counts as one).
        if !accepted, looksLikeTypo(word, sources: rankingSources()) { return }
        // L6: defer until the token has recurred across N distinct contexts. `admit`
        // returns the occurrences to persist now (empty while deferred; the full
        // backfill on graduation; just this one once already graduated).
        let context = previous.flatMap(chainContext(forPrevious:))
        // A trigram needs both context tokens; without the first there is no chain, and a
        // typo'd first token breaks it too.
        let context2 = context == nil || context == Self.brokenChain
            ? nil : secondPrevious.flatMap(chainContext(forPrevious:))
        let chained = !(previous.map(Self.endsShellSegment) ?? false)
            && !(secondPrevious.map(Self.endsShellSegment) ?? false)
        let required = requiredContexts(forWord: word, accepted: accepted)
        for occ in graduation.admit(token: word, previous: context, previous2: chained ? context2 : nil,
                                    count: count,
                                    confidence: confidence, requiredContexts: required) {
            let storeLiteral = (occ.confidence == .high)
            learned.unigram.record(occ.token, count: occ.count, storeLiteral: storeLiteral)
            if let prev = occ.previous, prev != Self.brokenChain, !filter.excludes(prev) {
                learned.bigram.record(previous: prev, next: occ.token, count: occ.count,
                                      storeLiteral: storeLiteral)
                if let prev2 = occ.previous2, prev2 != Self.brokenChain, !filter.excludes(prev2) {
                    learned.trigram.record(first: prev2, second: prev, next: occ.token, count: occ.count,
                                           storeLiteral: storeLiteral)
                }
            }
            learned.noteLearned(words: Int(occ.count))
        }
        if learned.exceedsCap { learned.enforceCap() }
    }

    /// Number of learned words currently stored as suggestable literals.
    public var learnedWordCount: Int { learned.unigram.literalCount }

    /// Distinct contexts a word needs before it graduates: 1 when the user tapped it
    /// or it was already learned in an earlier session, 2 for a dictionary word or
    /// known tool, otherwise the tier default (nil = 3). Only speed changes: the
    /// token filter and the confidence rule still gate what is stored.
    private func requiredContexts(forWord word: String, accepted: Bool) -> Int? {
        if accepted || learned.unigram.containsLiteral(word) { return 1 }
        if english?.bestStoredForm(ofFolded: word.lowercased()) != nil { return 2 }
        if commands?.isKnownTool(word) == true { return 2 }
        return nil
    }

    /// The graduation context and bigram key for a raw previous token: its lookup word
    /// folded to lowercase (the one key convention every bigram read uses), or `nil`
    /// when nothing word-like is left (treated as start of line). When the raw token
    /// or its lookup word is excluded, that excluded form is returned instead, so the
    /// context still counts toward graduation but the write-time `filter.excludes(prev)`
    /// gate drops the adjacency (folding can lower entropy, so only an already-excluded
    /// form is safe to carry). A folded key that is itself excluded is dropped by the
    /// same gate.
    private func bigramContext(forPrevious raw: String) -> String? {
        if filter.excludes(raw) { return raw }
        let word = lookupWord(fromToken: raw).word
        guard !word.isEmpty else { return nil }
        if filter.excludes(word) { return word }
        return word.lowercased()
    }

    /// The graduation context of a previous token that reads as a typo (D3): it counts as one
    /// distinct context toward graduation (so the next token gets no fake start-of-line
    /// credit) but writes no bigram or trigram. Never a lookup word (a control character).
    private static let brokenChain = "\u{1}"

    /// ``bigramContext(forPrevious:)``, except that a previous token reading as a typo
    /// (``looksLikeTypo(_:sources:)``) becomes ``brokenChain``.
    private func chainContext(forPrevious raw: String) -> String? {
        guard let context = bigramContext(forPrevious: raw) else { return nil }
        let word = lookupWord(fromToken: raw).word
        guard !filter.excludes(raw), !filter.excludes(word) else { return context }
        return looksLikeTypo(word, sources: rankingSources()) ? Self.brokenChain : context
    }

    /// The read-only sources for one ranking pass or verdict.
    func rankingSources() -> RankingSources {
        RankingSources(english: english, englishTrigrams: englishTrigrams, commands: commands, learned: learned,
                       screen: output, filter: filter, weights: weights)
    }

    /// True when `raw` is a shell separator (`|`, `&&`, `;`, ...) or ends with one
    /// (`foo;`): the next token starts a new command segment, so no trigram may span
    /// it. The ranker reads context per segment, so a spanning key could never be hit.
    private static func endsShellSegment(_ raw: String) -> Bool {
        guard let last = raw.last else { return false }
        return last == ";" || last == "|" || last == "&" && !raw.contains(">") && !raw.contains("<")
    }

    /// Clear the ephemeral graduation tier (context/host switch / incognito). The
    /// persistent learned store is untouched, only un-graduated deferrals are lost.
    public mutating func resetGraduation() {
        graduation.reset()
        slipJournal = []
        learned.slips.dropPending()
    }

    /// Mark an input-line boundary for surgical forget-last-line (App calls at Enter).
    /// The previous line's slip events are learned now.
    public mutating func beginLine() {
        graduation.beginLine()
        if !slipJournal.isEmpty { learned.slips.promote(slipJournal) }
        slipJournal = []
    }

    /// Drop the current line's still-pending (un-graduated) tokens, the "oops, I just
    /// typed a secret" tool. A clean ephemeral delete: no CMS decrement, no index surgery.
    /// The line's slip events go too.
    public mutating func forgetLastLine() {
        graduation.forgetLastLine()
        slipJournal = []
    }

    /// Learn the correction chips tapped on the line just committed (D9), through the same
    /// gate as ``record``: nothing while not learning or paused. An event is dropped when
    /// its typo or correction is excluded or pattern-adjacent (L5, L7), when the typo is not
    /// letters only or not 3...32 characters long, or when the correction's verdict is not
    /// `.word` (no slip toward a junk word). The kept events wait in the line's journal
    /// until the next ``beginLine()``, so ``forgetLastLine()`` can still drop them.
    public mutating func recordSlips(_ events: [SlipEvent]) {
        guard learns, !learningPaused else { return }
        let sources = rankingSources()
        slipJournal = events.filter { event in
            let forms = [event.typo, event.correction]
            guard !forms.contains(where: { filter.excludes($0) || filter.isPatternAdjacent($0) }),
                  (3...32).contains(event.typo.count), event.typo.allSatisfy(\.isLetter) else { return false }
            var cost = SearchCost()
            return wordVerdict(event.correction, commandPosition: false, proseLine: false, sources: sources,
                               cost: &cost) == .word
        }
    }

    /// Wipe all user-derived learned state (persistent learned axes + ephemeral output
    /// + L6 tier). The bundled dictionaries are `let`s and are untouched. Panic-purge's Kit half.
    public mutating func purgeLearned() {
        learned = .empty
        slipJournal = []
        output.clear()
        resetHarvestContext()
        graduation.reset()
    }

    /// Harvest screen words from command `output` so they surface as completions.
    /// Chunk-safe: escape sequences, the secret-flag context and a token not yet
    /// ended by whitespace all carry into the next call. A kept token is
    /// screen-word shaped (``isScreenWordShaped(_:)``), passes the privacy
    /// `filter`, and is not the value of a secret flag. Rejected tokens are
    /// harvested nowhere.
    ///
    /// A token the cursor jumped next to or inside is rejected too: Mosh repaints only the
    /// cells that changed and jumps over the rest, so `checkpointer` can arrive as
    /// `ch`, jump, `ckpoint`, jump, `r`. Its pieces still join for the secret checks, so
    /// a jump never lets a secret value through.
    public mutating func harvest(output: String) {
        harvest(HarvestChunk(bytes: Array(output.utf8), droppedBefore: false))
    }

    /// Harvest one coalesced output chunk (see ``HarvestBuffer``). When
    /// `droppedBefore` is set, output was lost right before the chunk, so nothing
    /// carries across the gap: the escape, secret-flag and partial-token context
    /// resets, and the chunk's leading fragment (up to its first whitespace, which
    /// may be the tail of a cut word or escape sequence) is not harvested.
    public mutating func harvest(_ chunk: HarvestChunk) {
        guard learns else { return }
        // Paused: drop the chunk and any carried context, so the fragment before the
        // pause never joins the output after it.
        if learningPaused { resetHarvestContext(); return }
        if chunk.droppedBefore { resetHarvestContext() }
        var clean = harvestFilter.filter(chunk.bytes, jumpMarker: Self.harvestJump)
        if chunk.droppedBefore {
            let start = clean.firstIndex(where: Self.isHarvestDelimiter) ?? clean.endIndex
            clean.removeSubrange(clean.startIndex..<start)
        }
        var tokens: [(bytes: [UInt8], broken: Bool)] = []
        var current = harvestPartial
        for b in clean {
            if Self.isHarvestDelimiter(b) {
                if !current.isEmpty { tokens.append((current, harvestBroken)); current = [] }
                harvestBroken = false
            } else if b == Self.harvestJump {
                harvestBroken = true
            } else {
                current.append(b)
            }
        }
        // An unfinished trailing token waits for the next chunk. Over 65 bytes it
        // can never be shape-valid, so only a prefix is kept (bounded memory).
        harvestPartial = Array(current.prefix(65))
        var kept: [String] = []
        for (raw, broken) in tokens {
            let token = String(decoding: raw, as: UTF8.self)
            let credentialPending = harvestCredentialPending
            harvestCredentialPending = false
            let previous = harvestPrevious
            harvestPrevious = token
            // The secret checks run on every token (even non-word-shaped ones such as
            // the `Authorization:` header) so the credential reach is never skipped.
            if credentialPending { continue }
            if isSecretValueToken(token, precededBy: previous) {
                harvestCredentialPending = isAuthScheme(token) && (previous.map(isSecretHeaderToken) ?? false)
                continue
            }
            guard !broken, isScreenWordShaped(token), !filter.excludes(token) else { continue }
            kept.append(token)
        }
        self.output.harvest(kept)
    }

    /// Stands for a cursor jump in the filtered output. NUL prints nothing, so a real one
    /// in the output only costs the token it touches.
    private static let harvestJump: UInt8 = 0

    /// Whitespace that ends a harvested token: space, tab, LF, CR.
    private static func isHarvestDelimiter(_ b: UInt8) -> Bool {
        b == 0x20 || b == 0x09 || b == 0x0a || b == 0x0d
    }

    private mutating func resetHarvestContext() {
        harvestFilter = ANSIByteFilter()
        harvestPrevious = nil
        harvestCredentialPending = false
        harvestPartial = []
        harvestBroken = false
    }

    /// Drop harvested output tokens, for a context change (host switch, incognito).
    public mutating func clearHarvest() {
        output.clear()
        resetHarvestContext()
    }

    /// Up to `limit` ranked suggestions for the token at the end of `line`, from one
    /// comparable score over the English dictionary, command tree, learned words,
    /// screen words, bigram context and spelling corrections. `filter` is re-applied
    /// at read time. No minimum prefix: one letter gets suggestions. Returns `[]` when
    /// the cursor follows trailing punctuation. With no word being typed it predicts the
    /// next word; after a finished word it adds lower-weight next-word chips.
    /// `lineOptedOut` suppresses every next-word chip; completions stay allowed on an
    /// opted-out line. `forceProse` treats the line as prose (an AI agent's prompt, see
    /// ``promptLine(_:inAgent:)``).
    public func suggestions(line: String, lineOptedOut: Bool, limit: Int = 12,
                            forceProse: Bool = false) -> [Suggestion] {
        suggestionsWithCost(line: line, lineOptedOut: lineOptedOut, limit: limit,
                            forceProse: forceProse).suggestions
    }

    /// ``suggestions(line:lineOptedOut:limit:)`` plus the pass's deterministic search cost
    /// (``SearchCost``), for the replay harness and the per-keystroke budget tests.
    package func suggestionsWithCost(line: String, lineOptedOut: Bool, limit: Int = 12,
                                     forceProse: Bool = false) -> (suggestions: [Suggestion], cost: SearchCost) {
        let sources = rankingSources()
        var cost = SearchCost()
        let ranked = rankSuggestions(line: line, lineOptedOut: lineOptedOut, sources: sources, limit: limit,
                                     forceProse: forceProse, cost: &cost)
        return (ranked, cost)
    }
}
