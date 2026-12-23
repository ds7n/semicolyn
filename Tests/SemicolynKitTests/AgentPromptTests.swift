// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only

import XCTest

@testable import SemicolynKit

/// Lines typed into an AI agent's prompt (Claude Code, Codex, ...) are prose.
final class AgentPromptTests: XCTestCase {
    let tools: Set<String> = ["git", "make", "find"]

    private func kind(_ line: String, forceProse: Bool) -> LineKind {
        lineContext(line: line, isKnownTool: { self.tools.contains($0) }, forceProse: forceProse).kind
    }

    // MARK: forceProse

    func testForceProseOverridesEveryCommandSignal() {
        let lines = ["make the tests pass", "look at src/app.swift now", "use --verbose here", "this & that", "fix"]
        XCTAssertEqual(lines.map { kind($0, forceProse: false) },
                       [.command, .command, .command, .command, .undecided])
        XCTAssertEqual(lines.map { kind($0, forceProse: true) }, [.prose, .prose, .prose, .prose, .prose])
    }

    func testForceProseKeepsTheTokenAndContext() {
        let plain = lineContext(line: "make the te", isKnownTool: { self.tools.contains($0) })
        let forced = lineContext(line: "make the te", isKnownTool: { self.tools.contains($0) }, forceProse: true)
        XCTAssertEqual(forced.currentToken, "te")
        XCTAssertEqual(forced.previousWord, "the")
        XCTAssertEqual(forced.segmentWords, plain.segmentWords)
    }

    // MARK: promptLine

    func testOutsideAnAgentTheLineIsUnchanged() {
        for line in ["make it", "!git st", "/model", ""] {
            XCTAssertEqual(promptLine(line, inAgent: false), PromptLine(text: line, forceProse: false), line)
        }
    }

    func testInAnAgentAPlainLineIsProse() {
        XCTAssertEqual(promptLine("make the tests pass", inAgent: true),
                       PromptLine(text: "make the tests pass", forceProse: true))
        XCTAssertEqual(promptLine("", inAgent: true), PromptLine(text: "", forceProse: true))
    }

    func testInAnAgentABangLineIsTheCommandAfterTheBang() {
        XCTAssertEqual(promptLine("!git st", inAgent: true), PromptLine(text: "git st", forceProse: false))
        XCTAssertEqual(promptLine("!", inAgent: true), PromptLine(text: "", forceProse: false))
        let p = promptLine("!git st", inAgent: true)
        XCTAssertEqual(kind(p.text, forceProse: p.forceProse), .command)
    }

    func testInAnAgentASlashLineGetsTheUsualGuess() {
        XCTAssertEqual(promptLine("/model", inAgent: true), PromptLine(text: "/model", forceProse: false))
        // Not first: an inner `!` or `/` does not count.
        XCTAssertEqual(promptLine("fix a/b now!", inAgent: true).forceProse, true)
    }

    // MARK: isAgentTitle

    func testAgentTitles() {
        XCTAssertTrue(isAgentTitle("claude"))
        XCTAssertTrue(isAgentTitle("Codex"))
        XCTAssertTrue(isAgentTitle("claude (full screen)"))
        XCTAssertTrue(isAgentTitle("gemini2"))
        XCTAssertTrue(isAgentTitle("aider-0.9"))
    }

    func testNonAgentTitles() {
        for title in ["zsh", "node", "ssh", "vim (full screen)", "claudette", "claude-code", "", " (full screen)"] {
            XCTAssertFalse(isAgentTitle(title), title)
        }
    }

    func testCustomAgentList() {
        XCTAssertTrue(isAgentTitle("opencode", agents: ["opencode"]))
        XCTAssertFalse(isAgentTitle("claude", agents: ["opencode"]))
    }

    // MARK: list file

    func testParseProgramList() {
        let text = "# header\n\n  Claude  \ncodex # trailing note\n#gone\naider\r\n"
        XCTAssertEqual(parseProgramList(text), ["claude", "codex", "aider"])
        XCTAssertEqual(parseProgramList("# only comments\n\n"), [])
    }

    func testBundledListMatchesTheFallback() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let file = root.appendingPathComponent("App/Resources/predictor/agent_commands.txt")
        let text = try String(contentsOf: file, encoding: .utf8)
        XCTAssertEqual(parseProgramList(text), defaultAgentCommands)
    }
}
