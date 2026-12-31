// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import SemicolynKit

/// PredictorEngine: Core tier (privacy rules: Critical). The runtime facade composing
/// the privacy filter, the learned stores, screen-word harvest and the single ranker.
/// Engines here carry no dictionaries unless a test says so, so every suggestion comes
/// from what the test recorded or harvested. See `2026-06-21-predictor-engine-design`.
final class PredictorEngineTests: XCTestCase {
    private func engine(filter: TokenFilter = .init(), english: WordDictionary? = nil) -> PredictorEngine {
        PredictorEngine(learned: .empty, english: english, commands: nil, filter: filter)
    }

    private func texts(_ e: PredictorEngine, _ line: String) -> [String] {
        e.suggestions(line: line, lineOptedOut: false).map(\.text)
    }

    /// The learned successors of `previous` in the persisted state, with their counts.
    private func learnedSuccessors(_ e: PredictorEngine, after previous: String) -> [String: UInt32] {
        Dictionary(uniqueKeysWithValues: e.state.bigram.candidates(after: previous)
            .map { ($0.token, $0.count) })
    }

    // MARK: harvest (output -> screen words)

    /// Regression (device bug): a colored prompt line harvested from output must
    /// contribute the visible WORD, never the SGR escape codes around it.
    func testHarvestStripsEscapeCodesFromColoredOutput() {
        var e = engine()
        e.harvest(output: "\u{1b}[38;2;122;162;247muser\u{1b}[0m.host\n")
        // The reset between `user` and `.host` is stripped, so they fuse into one token.
        XCTAssertEqual(texts(e, "user"), ["user.host"])
        XCTAssertEqual(texts(e, "u"), ["user.host"])
        // The SGR numeric params never became words.
        XCTAssertEqual(texts(e, "38"), [])
    }

    /// Device bug: Mosh repainted `checkpointer` over a row that already had some of its
    /// letters, jumping over them, and the pieces were suggested as `chckpointr`.
    func testHarvestDropsAWordPaintedInPiecesAroundCursorJumps() {
        var e = engine()
        e.harvest(output: "postgres: ch\u{1b}[12;40Hckpoint\u{1b}[12;48Hr done\n")
        XCTAssertEqual(texts(e, "ch"), [])
        XCTAssertEqual(texts(e, "ckp"), [])
        XCTAssertEqual(texts(e, "don"), ["done"], "a word after the next space is whole again")
    }

    /// A jump touching only one end still means the word may be cut there.
    func testHarvestDropsAWordTouchingACursorJumpAtEitherEnd() {
        var e = engine()
        e.harvest(output: "alpha \u{1b}[3;9Hpointer middle check\u{1b}[4;1H omega\n")
        XCTAssertEqual(texts(e, "poi"), [])
        XCTAssertEqual(texts(e, "che"), [])
        XCTAssertEqual(texts(e, "alp"), ["alpha"])
        XCTAssertEqual(texts(e, "mid"), ["middle"])
        XCTAssertEqual(texts(e, "ome"), ["omega"])
    }

    /// Leaving a full-screen program restores the cursor, so text from the two screens is
    /// not one word; hiding the cursor in the middle of a word does not split it.
    func testHarvestDropsAWordJoinedAcrossAScreenSwitch() {
        var e = engine()
        e.harvest(output: "alpha\u{1b}[?1049lomega whole\u{1b}[?25lword\n")
        XCTAssertEqual(texts(e, "alp"), [])
        XCTAssertEqual(texts(e, "who"), ["wholeword"])
    }

    /// The jump and the rest of the word can arrive in different chunks, and an ended word
    /// does not taint the next chunk.
    func testHarvestRemembersACursorJumpAcrossChunks() {
        var e = engine()
        e.harvest(output: "ch\u{1b}[12;4")
        e.harvest(output: "0Hckpointr")
        e.harvest(output: " later\n")
        XCTAssertEqual(texts(e, "ch"), [])
        XCTAssertEqual(texts(e, "lat"), ["later"])
    }

    /// Pieces still join for the secret checks, so a jump inside the flag hides its value.
    func testHarvestCursorJumpInsideASecretFlagStillDropsTheValue() {
        var e = engine()
        e.harvest(output: "mysql --pass\u{1b}[5;20Hword hunterword next\n")
        XCTAssertEqual(texts(e, "hun"), [])
        XCTAssertEqual(texts(e, "nex"), ["next"])
    }

    func testHarvestRespectsPrivacyFilter() {
        var e = engine()
        e.harvest(output: "build.log secret-aikey\n")   // "secret" excluded by default
        XCTAssertEqual(texts(e, "secret"), [], "an excluded output token must never be harvested or surfaced")
        XCTAssertEqual(texts(e, "build"), ["build.log"])
    }

    func testClearHarvestDropsOutputTokens() {
        var e = engine()
        e.harvest(output: "ephemeral.tmp\n")
        XCTAssertEqual(texts(e, "eph"), ["ephemeral.tmp"])
        e.clearHarvest()
        XCTAssertEqual(texts(e, "eph"), [])
    }

    // MARK: learned words

    func testLearnedUnigramRanksByCount() {
        var e = engine()
        for _ in 0..<4 { e.record("claude") }
        for _ in 0..<3 { e.record("clasp") }
        XCTAssertEqual(texts(e, "cl"), ["claude", "clasp"])
    }

    func testLearnedNextWordAfterPrevious() {
        var e = engine()
        for _ in 0..<3 { e.record("status") }
        for _ in 0..<3 { e.record("status", after: "git") }
        for _ in 0..<3 { e.record("commit") }
        for _ in 0..<2 { e.record("commit", after: "git") }
        XCTAssertEqual(texts(e, "git "), ["status", "commit"])
        XCTAssertEqual(learnedSuccessors(e, after: "git"), ["status": 3, "commit": 2])
    }

    // MARK: privacy (write-time)

    func testExcludedTokenNeverLearned() {
        var e = engine()
        for _ in 0..<5 { e.record("mypassword") }   // matches default .contains("password")
        XCTAssertEqual(texts(e, "my"), [], "an excluded token must be learned nowhere")
        XCTAssertFalse(e.state.unigram.containsLiteral("mypassword"))
    }

    func testExcludedPreviousSuppressesAdjacencyButNotUnigram() {
        var e = engine()
        for _ in 0..<3 { e.record("deploy") }
        for _ in 0..<2 { e.record("deploy", after: "secret-token") }
        XCTAssertEqual(texts(e, "de"), ["deploy"], "the non-excluded next token is still a valid unigram")
        XCTAssertEqual(learnedSuccessors(e, after: "secret-token"), [:],
                       "no adjacency may be learned from an excluded previous token")
    }

    func testExcludedNextTokenSuppressesBothAxes() {
        var e = engine()
        for _ in 0..<3 { e.record("apitoken", after: "curl") }   // "token" excluded
        XCTAssertEqual(texts(e, "api"), [])
        XCTAssertEqual(texts(e, "curl "), [])
        XCTAssertEqual(learnedSuccessors(e, after: "curl"), [:])
    }

    // MARK: lifecycle

    func testStateExposesLearnedForPersistence() {
        var e = engine()
        for _ in 0..<3 { e.record("status") }
        e.record("status", after: "git")
        XCTAssertEqual(learnedSuccessors(e, after: "git"), ["status": 1])
    }

    // MARK: L6 frequency graduation through the engine

    func testTokenNotLearnedBeforeThreeDistinctContexts() {
        var e = engine()
        e.record("hunter2", after: "sudo")           // one context (a one-off password)
        XCTAssertEqual(texts(e, "hunter"), [])
        XCTAssertEqual(texts(e, "sudo "), [])
        XCTAssertFalse(e.state.unigram.containsLiteral("hunter2"))
    }

    func testTokenLearnedAfterThreeDistinctContexts() {
        var e = engine()
        e.record("deploy", after: "git")
        e.record("deploy", after: "make")
        XCTAssertEqual(texts(e, "dep"), [], "two contexts are not enough for an unknown word")
        e.record("deploy", after: "npm")             // third context graduates
        XCTAssertEqual(texts(e, "dep"), ["deploy"])
    }

    func testOrdinaryWordWithClausePunctuationLearnsTrimmedLiteral() {
        var e = engine()
        for prev in ["git", "make", "npm"] { e.record("passwords,", after: prev) }
        XCTAssertEqual(texts(e, "pass"), ["passwords"])
    }

    func testGraduationBackfillsBigramContexts() {
        var e = engine()
        e.record("deploy", after: "git")
        e.record("deploy", after: "git")
        e.record("deploy", after: "make")
        e.record("deploy", after: "npm")             // graduates and backfills every context
        XCTAssertEqual(learnedSuccessors(e, after: "git"), ["deploy": 2])
        XCTAssertEqual(learnedSuccessors(e, after: "make"), ["deploy": 1])
        XCTAssertEqual(texts(e, "git "), ["deploy"])
    }

    func testFilterExcludedTokenNeverEntersTierOrStore() {
        var e = engine()
        for prev in ["a", "b", "c", "d"] { e.record("ghp_secretA", after: prev) }
        XCTAssertEqual(texts(e, "ghp"), [])
        XCTAssertFalse(e.state.unigram.containsLiteral("ghp_secretA"))
    }

    func testResetGraduationClearsDeferredCounts() {
        var e = engine()
        e.record("deploy", after: "git")
        e.record("deploy", after: "make")
        e.resetGraduation()
        e.record("deploy", after: "npm")             // only 1 context post-reset
        XCTAssertEqual(texts(e, "dep"), [])
    }

    // MARK: L7 confidence derivation + storeLiteral wiring

    func testLowConfidenceTokenNeverCompletes() {
        var e = engine()
        XCTAssertFalse(e.filter.excludes("deployxyz"), "control: the token filter must not be what hides it")
        for prev in ["run", "make", "just"] {
            e.record("deployxyz", count: 2, after: prev, echoConfirmed: false)
        }
        XCTAssertEqual(texts(e, "deploy"), [], "low-confidence token must never surface as a literal completion")
        XCTAssertFalse(e.state.unigram.containsLiteral("deployxyz"))
    }

    func testUnechoedGraduatingOccurrenceWithholdsTheLiteral() {
        // Echoed twice, then unechoed in the third context that graduates it: the
        // graduating call is low, so nothing is stored as a literal.
        var e = engine()
        e.record("deployxyz", count: 2, after: "run", echoConfirmed: true)
        e.record("deployxyz", count: 2, after: "make", echoConfirmed: true)
        e.record("deployxyz", count: 2, after: "just", echoConfirmed: false)
        XCTAssertEqual(texts(e, "deploy"), [])
        XCTAssertFalse(e.state.unigram.containsLiteral("deployxyz"))
    }

    func testLowConfidenceSuccessorNeverSuggestedAsNextWord() {
        var e = engine()
        for prev in ["run", "make", "just"] {
            e.record("deployxyz", count: 2, after: prev, echoConfirmed: false)
        }
        XCTAssertEqual(texts(e, "run "), [], "a low-confidence successor must not surface as a next word")
        XCTAssertEqual(learnedSuccessors(e, after: "run"), [:])
    }

    func testLowConfidenceGraduationThenOneEchoedUseCompletesAtOnce() {
        // The low-confidence graduation is real (count-only): one later echoed use
        // passes straight through and stores the literal, where a fresh engine
        // would still defer a single occurrence.
        var e = engine()
        for prev in ["run", "make", "just"] {
            e.record("deployprod", count: 2, after: prev, echoConfirmed: false)
        }
        XCTAssertEqual(texts(e, "deploy"), [])
        e.record("deployprod", after: "ship", echoConfirmed: true)
        XCTAssertEqual(texts(e, "deploy"), ["deployprod"])

        var fresh = engine()
        fresh.record("deployprod", after: "ship", echoConfirmed: true)
        XCTAssertEqual(texts(fresh, "deploy"), [], "control: one occurrence alone stays deferred")
    }

    func testHighConfidenceTokenCompletes() {
        var e = engine()
        for prev in ["run", "make", "just"] {
            e.record("deployprod", count: 2, after: prev, echoConfirmed: true)
        }
        XCTAssertEqual(texts(e, "deploy"), ["deployprod"])
    }

    func testOptedOutForcesLowConfidence() {
        var e = engine()
        for prev in ["run", "make", "just"] {
            e.record("deployxyz", count: 2, after: prev, echoConfirmed: true, optedOut: true)
        }
        XCTAssertEqual(texts(e, "deploy"), [], "opted-out line forces low confidence, so no literal")
    }

    /// Positive control for `testHighConfidenceTokenCompletes`: the only difference is a
    /// pattern-adjacent token (entropy about 3.32 bits/char, inside the soft band [3.25, 4.0)
    /// for threshold 4.0), so dropping `isPatternAdjacent` from the derivation fails this.
    func testPatternAdjacentForcesLowConfidence() {
        var e = engine(filter: TokenFilter(entropyThreshold: 4.0, entropyMinLength: 16))
        let token = "aabbccddeeffgghhiijj"
        XCTAssertFalse(e.filter.excludes(token))
        XCTAssertTrue(e.filter.isPatternAdjacent(token))
        for prev in ["run", "make", "just"] {
            e.record(token, count: 2, after: prev, echoConfirmed: true, optedOut: false)
        }
        XCTAssertEqual(texts(e, "aabb"), [])
    }

    // MARK: purgeLearned + forgetLastLine + beginLine

    func testPurgeLearnedClearsUserStateKeepsDictionary() throws {
        let english = try XCTUnwrap(WordDictionary(deserializing: try WordDictionary(
            entries: [ScoredWord(text: "sshd", score: 100)], successors: [:]).serialize()))
        var e = engine(english: english)
        for prev in ["a", "b", "c"] { e.record("sshconfig", count: 2, after: prev, echoConfirmed: true) }
        e.harvest(output: "sshkeys.txt\n")
        XCTAssertEqual(Set(texts(e, "ssh")), ["sshconfig", "sshd", "sshkeys.txt"])  // precondition
        e.purgeLearned()
        XCTAssertEqual(texts(e, "ssh"), ["sshd"], "learned and harvested words are gone; the dictionary stays")
        XCTAssertFalse(e.state.unigram.containsLiteral("sshconfig"))
    }

    func testForgetLastLineOnEngineDropsPendingLine() {
        var e = engine()
        e.beginLine()
        e.record("hunter2pass", count: 1, after: "sudo", echoConfirmed: true)   // pending, not graduated
        e.forgetLastLine()
        // Forgotten, so two more distinct contexts still leave it short of three.
        e.record("hunter2pass", count: 1, after: "x", echoConfirmed: true)
        e.record("hunter2pass", count: 1, after: "y", echoConfirmed: true)
        XCTAssertEqual(texts(e, "hunter"), [])
    }

    // MARK: learning pause (privacy P-M6)

    func testEngineIsNotPausedByDefault() {
        XCTAssertFalse(engine().learningPaused)
    }

    /// While paused nothing is recorded; unpausing resumes learning at once.
    func testPausedEngineRecordsNothingThenResumes() {
        var e = engine()
        e.learningPaused = true
        e.record("alpha", accepted: true)
        XCTAssertEqual(e.learnedWordCount, 0)
        XCTAssertEqual(e.state, .empty)
        e.learningPaused = false
        e.record("alpha", accepted: true)
        XCTAssertEqual(e.learnedWordCount, 1)
        XCTAssertEqual(texts(e, "alp"), ["alpha"])
    }

    /// Paused records do not count toward graduation either: two contexts seen while
    /// paused plus one after leave the word one context short of three.
    func testPausedRecordsDoNotCountTowardGraduation() {
        var e = engine()
        e.learningPaused = true
        e.record("zymurgy", after: "a")
        e.record("zymurgy", after: "b")
        e.learningPaused = false
        e.record("zymurgy", after: "c")
        XCTAssertEqual(texts(e, "zym"), [])
        // Control: two more distinct contexts while unpaused graduate it.
        e.record("zymurgy", after: "d")
        e.record("zymurgy", after: "e")
        XCTAssertEqual(texts(e, "zym"), ["zymurgy"])
    }

    func testPausedEngineHarvestsNothingThenResumes() {
        var e = engine()
        e.learningPaused = true
        e.harvest(output: "deploy.yaml\n")
        XCTAssertEqual(texts(e, "dep"), [])
        e.learningPaused = false
        e.harvest(output: "deploy.yaml\n")
        XCTAssertEqual(texts(e, "dep"), ["deploy.yaml"])
    }

    /// A word cut by the pause never fuses across it: the fragment before the pause
    /// and the output after it are not joined into one token.
    func testPauseDropsThePartialTokenCarriedAcrossIt() {
        var e = engine()
        e.harvest(output: "deplo")
        e.learningPaused = true
        e.harvest(output: "hidden-fullscreen-text")
        e.learningPaused = false
        e.harvest(output: "y.yaml done\n")
        XCTAssertEqual(texts(e, "dep"), [])
        XCTAssertEqual(texts(e, "hid"), [])
        XCTAssertEqual(texts(e, "don"), ["done"])
    }

    /// Suggestions keep working while paused (only learning stops).
    func testPausedEngineStillSuggests() {
        var e = engine()
        e.record("alpha", accepted: true)
        e.learningPaused = true
        XCTAssertEqual(texts(e, "alp"), ["alpha"])
    }
}
