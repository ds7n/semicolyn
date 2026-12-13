// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import XCTest
import Foundation
#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
@testable import SemicolynKit

/// KEYBAR-15, Critical tier (privacy): with "Show suggestions" off the predictor must
/// record and harvest NOTHING, and "Clear learned words" must really empty the store.
/// Each test drives the same path the app does: the setting resolves to a pause
/// (`resolvedLearningPause`), the pause is applied to the engine, and typing and screen
/// output are fed to it.
final class SuggestionsOffLearningTests: XCTestCase {
    private func engine() -> PredictorEngine {
        PredictorEngine(learned: .empty, english: nil, commands: nil)
    }

    private func texts(_ e: PredictorEngine, _ line: String) -> [String] {
        e.suggestions(line: line, lineOptedOut: false).map(\.text)
    }

    /// The pause the app computes for a session, from the saved settings.
    private func pause(_ settings: KeybarSettings, tmux: Bool = false, title: LearningPause? = nil,
                       alternate: Bool = false) -> LearningPause? {
        resolvedLearningPause(tmuxAttached: tmux, titlePause: title, alternateScreen: alternate,
                              suggestionsShown: settings.showSuggestions)
    }

    private func typeAndHarvest(_ e: inout PredictorEngine) {
        for previous in ["git", "sudo", "ls"] {
            e.record("zebrafish", after: previous, accepted: true)
        }
        e.harvest(output: "deploy.yaml build.log\n")
    }

    // MARK: - Off: nothing recorded

    func testSettingOffRecordsAndHarvestsNothing() {
        var e = engine()
        e.apply(learningPause: pause(KeybarSettings(showSuggestions: false)))
        typeAndHarvest(&e)
        XCTAssertEqual(e.state, .empty)
        XCTAssertEqual(e.learnedWordCount, 0)
        XCTAssertEqual(texts(e, "zeb"), [])
        XCTAssertEqual(texts(e, "dep"), [])
    }

    /// Control: the same calls with suggestions ON do learn, so the test above is not vacuous.
    func testSettingOnLearnsTheSameInput() {
        var e = engine()
        e.apply(learningPause: pause(KeybarSettings(showSuggestions: true)))
        typeAndHarvest(&e)
        XCTAssertNotEqual(e.state, .empty)
        XCTAssertEqual(texts(e, "zeb"), ["zebrafish"])
        XCTAssertEqual(texts(e, "dep"), ["deploy.yaml"])
    }

    /// Off wins over every other state: a tmux title or alternate screen that would pause
    /// (or not) cannot let learning back in.
    func testOffWinsOverTmuxAndAlternateScreenStates() {
        let off = KeybarSettings(showSuggestions: false)
        XCTAssertEqual(pause(off), .suggestionsOff)
        XCTAssertEqual(pause(off, tmux: true), .suggestionsOff)
        XCTAssertEqual(pause(off, tmux: true, title: .fullScreen(command: "vi")), .suggestionsOff)
        XCTAssertEqual(pause(off, alternate: true), .suggestionsOff)
    }

    /// Turning it back on resumes learning at once; turning it off again stops it again.
    func testTogglingOffThenOnThenOffFollowsTheSetting() {
        var e = engine()
        e.apply(learningPause: pause(KeybarSettings(showSuggestions: false)))
        e.record("alpha", accepted: true)
        XCTAssertEqual(e.learnedWordCount, 0)
        e.apply(learningPause: pause(KeybarSettings(showSuggestions: true)))
        e.record("alpha", accepted: true)
        XCTAssertEqual(e.learnedWordCount, 1)
        e.apply(learningPause: pause(KeybarSettings(showSuggestions: false)))
        e.record("beta", accepted: true)
        XCTAssertEqual(e.learnedWordCount, 1, "beta typed while off must not be learned")
        XCTAssertEqual(texts(e, "bet"), [])
    }

    func testOnDefersToTheExistingTmuxAndAltScreenRules() {
        let on = KeybarSettings(showSuggestions: true)
        XCTAssertNil(pause(on))
        XCTAssertEqual(pause(on, alternate: true), .altScreen)
        XCTAssertEqual(pause(on, tmux: true, title: .repl(command: "node")), .repl(command: "node"))
    }

    func testSuggestionsOffPauseLogFields() {
        XCTAssertEqual(LearningPause.suggestionsOff.logKind, "suggestionsOff")
        XCTAssertNil(LearningPause.suggestionsOff.command)
    }

    // MARK: - The setting itself

    func testShowSuggestionsDefaultsOnAndPersists() throws {
        XCTAssertTrue(KeybarSettings.default.showSuggestions)
        XCTAssertFalse(KeybarSettings.default.largerKeys)
        var settings = KeybarSettings.default
        settings.showSuggestions = false
        settings.largerKeys = true
        let decoded = try JSONDecoder().decode(KeybarSettings.self,
                                               from: JSONEncoder().encode(settings))
        XCTAssertFalse(decoded.showSuggestions)
        XCTAssertTrue(decoded.largerKeys)
    }

    /// A blob saved before these options existed keeps learning on and the bar standard.
    func testOlderBlobDefaultsToSuggestionsOnAndStandardKeys() throws {
        let old = Data(#"{"layout":{"left":[{"kind":"escPill"}],"middle":[],"right":[{"kind":"pad"}]}}"#.utf8)
        let decoded = try JSONDecoder().decode(KeybarSettings.self, from: old)
        XCTAssertTrue(decoded.showSuggestions)
        XCTAssertFalse(decoded.largerKeys)
    }

    /// Reset Keybar must not turn learning back on (or undo the user's key size).
    func testResetKeepsSuggestionsAndKeySizePreferences() {
        let settings = KeybarSettings(hideKeybarWithHardwareKeyboard: true, largerKeys: true,
                                      showSuggestions: false)
        let reset = settings.resettingKeepingLibrary()
        XCTAssertFalse(reset.showSuggestions)
        XCTAssertTrue(reset.largerKeys)
        XCTAssertFalse(reset.hideKeybarWithHardwareKeyboard)
    }

    // MARK: - Clear learned words

    /// What `AppStores.purgePredictorLearned` does: reset the running engine, then delete
    /// the sealed file. Afterwards the store is absent, a reload learns nothing, and the
    /// words no longer suggest.
    func testClearLearnedWordsEmptiesEngineAndStore() throws {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("clearlearned-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = LearnedStore(directory: dir, key: SymmetricKey(size: .bits256))

        var e = engine()
        for previous in ["a", "b", "c"] { e.record("kubectl", after: previous, accepted: true) }
        XCTAssertGreaterThan(e.learnedWordCount, 0, "precondition: something was learned")
        try store.save(e.state)
        guard case let .found(saved) = store.load() else { return XCTFail("precondition: saved state loads") }
        XCTAssertEqual(saved, e.state)

        e.purgeLearned()
        try store.delete()

        XCTAssertEqual(e.learnedWordCount, 0)
        XCTAssertEqual(e.state, .empty)
        XCTAssertEqual(texts(e, "kube"), [])
        guard case .absent = store.load() else { return XCTFail("store must be empty after a clear") }
    }
}
