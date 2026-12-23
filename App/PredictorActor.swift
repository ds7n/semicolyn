// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import SemicolynKit

/// Off-main-actor owner of the predictor engine. Its serial mailbox IS the FIFO
/// that decouples predictor work from the keystroke send-path: `ConnectionViewModel`
/// writes the byte to the transport, then hands already-echo-classified tokens here
/// via `await`. Consuming (record + vocab, harvest) and `suggestions` run on this
/// actor's executor, never on main; the SwiftTerm grid-reading echo oracle stays on
/// the VM's main actor and never crosses this boundary. Serial isolation preserves
/// the per-line commit/record ordering the L1/L4a invariants require.
actor PredictorActor {
    private var engine: PredictorEngine
    /// Why learning is paused right now (privacy P-M6), nil while learning.
    private var currentPause: LearningPause?

    /// `learningPause` is the pause the engine was built under (see
    /// `PredictorEngine.init`), so the first `setLearningPause` is not mistaken for a change.
    init(engine: PredictorEngine, learningPause: LearningPause? = nil) {
        self.engine = engine
        self.currentPause = learningPause
    }

    /// Pause learning while the foreground program is full screen or a REPL, or resume
    /// it (`nil`). Sets `PredictorEngine.learningPaused` and logs transitions only; a
    /// repeat of the current state is a no-op.
    func setLearningPause(_ pause: LearningPause?) async {
        guard pause != currentPause else { return }
        currentPause = pause
        engine.apply(learningPause: pause)
        let line = decisionLine(
            "predictor:learn",
            inputs: [("pause", pause?.logKind ?? "none"), ("cmd", pause?.command ?? "-")],
            outputs: [("learning", pause == nil ? "on" : "paused")],
            reason: nil)
        await MainActor.run { DebugLog.shared.log(.predictor, line) }
    }

    func beginLine() { engine.beginLine() }

    /// Learn a committed line's tokens. `accepted` holds the words the user tapped on
    /// that line (chip texts); a token whose raw or lookup form is in it graduates
    /// faster (the filter and confidence rules still apply).
    func record(_ tokens: [CommittedToken], echoConfirmed: Bool, optedOut: Bool,
                accepted: Set<String>) {
        for c in tokens {
            let tapped = accepted.contains(c.token)
                || accepted.contains(lookupWord(fromToken: c.token).word)
            engine.record(c.token, after: c.previous, secondPrevious: c.previous2,
                          echoConfirmed: echoConfirmed, optedOut: optedOut, accepted: tapped)
        }
    }

    /// Learn the correction chips tapped on the line just committed (call after `record`).
    /// See `PredictorEngine.recordSlips(_:)`.
    func recordSlips(_ events: [SlipEvent]) { engine.recordSlips(events) }

    /// Ranked chips for the token at the end of `line`, and how long ranking took (ms, for
    /// the `predictor:suggest` log). See `PredictorEngine.suggestions(line:lineOptedOut:limit:)`.
    func suggestions(line: String, lineOptedOut: Bool, forceProse: Bool = false) -> (chips: [Suggestion], ms: Double) {
        let start = DispatchTime.now().uptimeNanoseconds
        let chips = engine.suggestions(line: line, lineOptedOut: lineOptedOut, forceProse: forceProse)
        let elapsed = DispatchTime.now().uptimeNanoseconds - start
        return (chips, Double(elapsed) / 1_000_000)
    }

    /// Harvest one coalesced output chunk. See `PredictorEngine.harvest(_:)`.
    func harvest(_ chunk: HarvestChunk) { engine.harvest(chunk) }

    func snapshotState() -> LearnedState { engine.state }
    /// The engine's learned word count. See `PredictorEngine.learnedWordCount`.
    func learnedWordCount() -> Int { self.engine.learnedWordCount }
    func purgeLearned() { engine.purgeLearned() }
    func forgetLastLine() { engine.forgetLastLine() }
}
