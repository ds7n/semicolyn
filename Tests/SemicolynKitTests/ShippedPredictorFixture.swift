// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import XCTest
@testable import SemicolynKit

/// The shipped predictor dictionaries (`english_v2.bin`, `commands_v2.bin`, the English
/// trigram table) read from the repo, plus a learned store filled to its literal cap with
/// deterministic literals: the worst-case engine the search-cost budget is measured on.
enum ShippedPredictorFixture {
    /// Repo root, three levels above this file (`Tests/SemicolynKitTests/<file>`).
    static let repo = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    static func bytes(_ name: String) throws -> [UInt8] {
        [UInt8](try Data(contentsOf: repo.appendingPathComponent("App/Resources/predictor/\(name)")))
    }

    /// Lines of a committed evaluation corpus (`corpora/eval/<name>`), empty lines dropped.
    static func corpus(_ name: String) throws -> [String] {
        let text = try String(contentsOf: repo.appendingPathComponent("corpora/eval/\(name)"), encoding: .utf8)
        return text.split(separator: "\n").map(String.init).filter { !$0.isEmpty }
    }

    /// `count` distinct lowercase literals of 4 to 9 letters from a fixed SplitMix64 stream
    /// (seed 20_000), so every run fills the store identically.
    static func literals(count: Int) -> [String] {
        var state: UInt64 = 20_000
        func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
        let letters = Array("abcdefghijklmnopqrstuvwxyz")
        var seen = Set<String>()
        var out: [String] = []
        while out.count < count {
            let length = 4 + Int(next() % 6)
            let word = String((0..<length).map { _ in letters[Int(next() % 26)] })
            if seen.insert(word).inserted { out.append(word) }
        }
        return out
    }

    /// A learned state holding exactly ``LearnedState/literalCap`` unigram literals, each
    /// with count 3.
    static func fullLearnedState() -> LearnedState {
        var state = LearnedState.empty
        for word in literals(count: LearnedState.literalCap) { state.unigram.record(word, count: 3) }
        return state
    }

    /// The shipped dictionaries, the trigram table and a full learned store.
    static func engine() throws -> PredictorEngine {
        let english = try XCTUnwrap(WordDictionary(deserializing: try bytes("english_v2.bin")))
        let commands = try XCTUnwrap(CommandTree(deserializing: try bytes("commands_v2.bin")))
        let table = try XCTUnwrap(EnglishTrigramTable(deserializing: try bytes("english_trigrams_v1.bin")))
        return PredictorEngine(learned: fullLearnedState(), english: english, commands: commands,
                               englishTrigrams: EnglishTrigramSuccessors(table: table, english: english))
    }
}
