// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import SemicolynKit

/// Trigram learning: the engine's write path (Critical: it applies the same privacy
/// rules as bigrams), the graduation tier's second-previous context, and the input
/// tracker that supplies it.
final class PredictorTrigramLearningTests: XCTestCase {
    private func engine(filter: TokenFilter = .init(), learns: Bool = true) -> PredictorEngine {
        PredictorEngine(learned: .empty, english: nil, commands: nil, filter: filter, learns: learns)
    }

    private func trigramSuccessors(_ e: PredictorEngine, _ first: String, _ second: String) -> [String: UInt32] {
        Dictionary(uniqueKeysWithValues: e.state.trigram.candidates(after: first, second)
            .map { ($0.token, $0.count) })
    }

    private func bigramSuccessors(_ e: PredictorEngine, _ first: String) -> [String: UInt32] {
        Dictionary(uniqueKeysWithValues: e.state.bigram.candidates(after: first).map { ($0.token, $0.count) })
    }

    // MARK: write path (good cases)

    func testTrigramLearnedFromBothContextTokens() {
        var e = engine()
        e.record("main", count: 2, after: "checkout", secondPrevious: "git", accepted: true)
        XCTAssertEqual(trigramSuccessors(e, "git", "checkout"), ["main": 2])
        XCTAssertEqual(bigramSuccessors(e, "checkout"), ["main": 2], "the bigram is learned alongside")
    }

    func testKeysAreLookupWordsLowercased() {
        var e = engine()
        e.record("main", after: "Checkout,", secondPrevious: "(Git", accepted: true)
        XCTAssertEqual(trigramSuccessors(e, "git", "checkout"), ["main": 1])
        XCTAssertEqual(trigramSuccessors(e, "Git", "Checkout"), [:], "reads use the folded key")
    }

    func testNoSecondPreviousLearnsNoTrigram() {
        var e = engine()
        e.record("main", after: "checkout", accepted: true)
        XCTAssertEqual(e.state.trigram.literalCount, 0)
        XCTAssertEqual(bigramSuccessors(e, "checkout"), ["main": 1])
    }

    func testSecondPreviousWithoutPreviousLearnsNoTrigram() {
        var e = engine()
        e.record("main", secondPrevious: "git", accepted: true)
        XCTAssertEqual(e.state.trigram.literalCount, 0)
    }

    // MARK: separators end the chain

    func testPunctuationOnlySecondPreviousEndsTheChain() {
        // `ls | grep foo`: for `foo`, previous is `grep` and second previous is the pipe.
        var e = engine()
        e.record("foo", after: "grep", secondPrevious: "|", accepted: true)
        XCTAssertEqual(e.state.trigram.literalCount, 0)
        XCTAssertEqual(bigramSuccessors(e, "grep"), ["foo": 1], "the bigram still learns")
    }

    func testPunctuationOnlyPreviousEndsTheChain() {
        var e = engine()
        e.record("grep", after: "|", secondPrevious: "ls", accepted: true)
        XCTAssertEqual(e.state.trigram.literalCount, 0)
    }

    func testSemicolonAndAmpersandTerminatedTokensEndTheChain() {
        var e = engine()
        e.record("b", after: "a;", secondPrevious: "x", accepted: true)       // `x a; b`
        e.record("c", after: "b", secondPrevious: "a;", accepted: true)       // `a; b c`
        e.record("d", after: "c&", secondPrevious: "b", accepted: true)       // `b c& d`
        e.record("e", after: "&&", secondPrevious: "d", accepted: true)
        e.record("f", after: "e", secondPrevious: "&&", accepted: true)
        XCTAssertEqual(e.state.trigram.literalCount, 0)
    }

    func testRedirectionAndFlagsDoNotEndTheChain() {
        var e = engine()
        e.record("out.txt", after: "2>&1", secondPrevious: "make", accepted: true)
        XCTAssertEqual(trigramSuccessors(e, "make", "2>&1"), ["out.txt": 1])
    }

    // MARK: write-time privacy (adversarial)

    func testExcludedSecondPreviousSuppressesTheTrigramOnly() {
        var e = engine()
        e.record("deploy", after: "now", secondPrevious: "secret-token", accepted: true)
        XCTAssertEqual(e.state.trigram.literalCount, 0, "no adjacency from an excluded context token")
        XCTAssertEqual(trigramSuccessors(e, "secret-token", "now"), [:])
        XCTAssertEqual(bigramSuccessors(e, "now"), ["deploy": 1], "the clean bigram is unaffected")
        XCTAssertTrue(e.state.unigram.containsLiteral("deploy"))
    }

    func testExcludedPreviousSuppressesTrigramAndBigram() {
        var e = engine()
        e.record("deploy", after: "secret-token", secondPrevious: "run", accepted: true)
        XCTAssertEqual(e.state.trigram.literalCount, 0)
        XCTAssertEqual(e.state.bigram.literalCount, 0)
        XCTAssertTrue(e.state.unigram.containsLiteral("deploy"))
    }

    func testExcludedNextTokenSuppressesEveryAxis() {
        var e = engine()
        e.record("apitoken", after: "curl", secondPrevious: "sudo", accepted: true)   // "token" excluded
        XCTAssertEqual(e.state.trigram.literalCount, 0)
        XCTAssertEqual(e.state.bigram.literalCount, 0)
        XCTAssertEqual(e.state.unigram.literalCount, 0)
    }

    func testExcludedSecondPreviousInAnyCaseSuppressesTheTrigram() {
        // The blocklist matches case-insensitively; the raw form is excluded, and so is
        // the lowercase fold a key would hold. Neither may be learned.
        let filter = TokenFilter(patterns: TokenFilter.defaultPatterns + [.blocklist(["hunter2"])])
        var e = engine(filter: filter)
        e.record("login", after: "now", secondPrevious: "Hunter2", accepted: true)
        XCTAssertEqual(e.state.trigram.literalCount, 0)
        XCTAssertEqual(trigramSuccessors(e, "hunter2", "now"), [:])
    }

    func testLowConfidenceTrigramIsCountOnly() {
        var e = engine()
        e.record("main", after: "checkout", secondPrevious: "git", echoConfirmed: false, accepted: true)
        XCTAssertEqual(e.state.trigram.literalCount, 0, "an unconfirmed token is never stored as a literal")
        XCTAssertEqual(e.state.trigram.candidates(after: "git", "checkout"), [])
    }

    func testOptedOutLineLearnsNoLiteral() {
        var e = engine()
        e.record("main", after: "checkout", secondPrevious: "git", optedOut: true, accepted: true)
        XCTAssertEqual(e.state.trigram.literalCount, 0)
    }

    func testPrivateSessionAndPauseLearnNothing() {
        var priv = engine(learns: false)
        priv.record("main", after: "checkout", secondPrevious: "git", accepted: true)
        XCTAssertEqual(priv.state.trigram.literalCount, 0)

        var paused = engine()
        paused.learningPaused = true
        paused.record("main", after: "checkout", secondPrevious: "git", accepted: true)
        XCTAssertEqual(paused.state.trigram.literalCount, 0)
    }

    // MARK: graduation

    func testUnknownWordGraduatesOnDistinctPreviousAndBackfillsTrigrams() {
        var e = engine()
        e.record("deploy", after: "git", secondPrevious: "a")
        e.record("deploy", after: "make", secondPrevious: "b")
        XCTAssertEqual(e.state.trigram.literalCount, 0, "two contexts: still deferred")
        e.record("deploy", after: "npm", secondPrevious: "c")
        XCTAssertEqual(trigramSuccessors(e, "a", "git"), ["deploy": 1])
        XCTAssertEqual(trigramSuccessors(e, "b", "make"), ["deploy": 1])
        XCTAssertEqual(trigramSuccessors(e, "c", "npm"), ["deploy": 1])
    }

    func testVaryingSecondPreviousDoesNotCountAsANewContext() {
        // A one-off secret typed after one fixed word must not graduate by varying the
        // word before that.
        var e = engine()
        for second in ["a", "b", "c", "d"] { e.record("hunter2", after: "sudo", secondPrevious: second) }
        XCTAssertFalse(e.state.unigram.containsLiteral("hunter2"))
        XCTAssertEqual(e.state.trigram.literalCount, 0)
        XCTAssertEqual(e.state.bigram.literalCount, 0)
    }

    // MARK: GraduationTier

    func testTierBackfillCarriesSecondPrevious() {
        var t = GraduationTier()
        _ = t.admit(token: "x", previous: "p", previous2: "q", count: 2, confidence: .high)
        _ = t.admit(token: "x", previous: "r", previous2: nil, count: 1, confidence: .high)
        let flushed = t.admit(token: "x", previous: "s", previous2: "t", count: 1, confidence: .high)
        XCTAssertEqual(Set(flushed), [
            GraduatedOccurrence(token: "x", previous: "p", previous2: "q", count: 2, confidence: .high),
            GraduatedOccurrence(token: "x", previous: "r", previous2: nil, count: 1, confidence: .high),
            GraduatedOccurrence(token: "x", previous: "s", previous2: "t", count: 1, confidence: .high),
        ])
    }

    func testTierDropsSecondPreviousWhenThereIsNoPrevious() {
        var t = GraduationTier()
        let out = t.admit(token: "x", previous: nil, previous2: "q", count: 1, confidence: .high,
                          requiredContexts: 1)
        XCTAssertEqual(out, [GraduatedOccurrence(token: "x", previous: nil, previous2: nil, count: 1,
                                                 confidence: .high)])
    }

    func testTierSecondPreviousVariationNeverGraduates() {
        var t = GraduationTier()
        for q in ["a", "b", "c", "d", "e"] {
            XCTAssertEqual(t.admit(token: "x", previous: "p", previous2: q, count: 1, confidence: .high), [])
        }
    }

    func testTierForgetLastLineReversesTheTripleContext() {
        var t = GraduationTier()
        t.beginLine()
        _ = t.admit(token: "x", previous: "p", previous2: "q", count: 1, confidence: .high)
        t.forgetLastLine()
        // Two more contexts would graduate it only if the forgotten one were still counted.
        XCTAssertEqual(t.admit(token: "x", previous: "r", previous2: nil, count: 1, confidence: .high), [])
        XCTAssertEqual(t.admit(token: "x", previous: "s", previous2: nil, count: 1, confidence: .high), [])
    }

    // MARK: InputTokenTracker

    private func bytes(_ s: String) -> [UInt8] { Array(s.utf8) }

    func testTrackerSuppliesSecondPrevious() {
        var t = InputTokenTracker()
        let committed = t.observe(bytes("git checkout main dev\r"))
        XCTAssertEqual(committed, [
            CommittedToken(token: "git", previous: nil, previous2: nil),
            CommittedToken(token: "checkout", previous: "git", previous2: nil),
            CommittedToken(token: "main", previous: "checkout", previous2: "git"),
            CommittedToken(token: "dev", previous: "main", previous2: "checkout"),
        ])
    }

    func testTrackerEnterStartsANewChain() {
        var t = InputTokenTracker()
        let committed = t.observe(bytes("a b\rc d e\r"))
        XCTAssertEqual(committed.suffix(3), [
            CommittedToken(token: "c", previous: nil, previous2: nil),
            CommittedToken(token: "d", previous: "c", previous2: nil),
            CommittedToken(token: "e", previous: "d", previous2: "c"),
        ])
    }

    func testTrackerContextBreakStartsANewChain() {
        var t = InputTokenTracker()
        let up: [UInt8] = [0x1b, 0x5b, 0x41]
        let committed = t.observe(bytes("a b c ") + up + bytes("x y z\r"))
        XCTAssertEqual(committed.suffix(3), [
            CommittedToken(token: "x", previous: nil, previous2: nil),
            CommittedToken(token: "y", previous: "x", previous2: nil),
            CommittedToken(token: "z", previous: "y", previous2: "x"),
        ])
    }

    func testTrackerReachesBackOverADroppedSecret() {
        var t = InputTokenTracker()
        let committed = t.observe(bytes("mysql -p hunter2 db\r"))
        XCTAssertEqual(committed.map(\.token), ["mysql", "-p", "db"], "the secret value is dropped")
        XCTAssertEqual(committed.last, CommittedToken(token: "db", previous: "-p", previous2: "mysql"))
    }

    func testTrackerNeverLeaksTheDroppedSecretIntoContext() {
        var t = InputTokenTracker()
        let committed = t.observe(bytes("mysql -p hunter2 db host\r"))
        XCTAssertFalse(committed.contains { $0.previous == "hunter2" || $0.previous2 == "hunter2" })
    }
}
