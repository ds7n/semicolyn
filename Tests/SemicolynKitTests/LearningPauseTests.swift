// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import SemicolynKit

/// Privacy P-M6 part 2: learning pauses while the active tmux pane runs a full-screen
/// program or a REPL (read from the tmux title our launch configures), or, without
/// tmux, while the terminal itself is on the alternate screen.
final class LearningPauseTests: XCTestCase {

    // MARK: full-screen suffix

    func testFullScreenSuffixPausesWithTheCommand() {
        XCTAssertEqual(learningPause(forTitle: "vi (full screen)"), .fullScreen(command: "vi"))
        XCTAssertEqual(learningPause(forTitle: "less (full screen)"), .fullScreen(command: "less"))
    }

    /// The suffix wins over the REPL list: a REPL in full-screen mode reports full screen.
    func testFullScreenSuffixOnAReplReportsFullScreen() {
        XCTAssertEqual(learningPause(forTitle: "python3 (full screen)"), .fullScreen(command: "python3"))
    }

    /// Our format always ends in the exact suffix; a near miss is not ours.
    func testSuffixMustMatchExactly() {
        XCTAssertNil(learningPause(forTitle: "vi (full screen"))
        XCTAssertNil(learningPause(forTitle: "vi(full screen)"))
        XCTAssertNil(learningPause(forTitle: "vi (Full Screen)"))
        XCTAssertNil(learningPause(forTitle: "vi (full screen) "))
    }

    // MARK: REPL list

    func testVersionedReplNamePausesAsRepl() {
        XCTAssertEqual(learningPause(forTitle: "python3.12"), .repl(command: "python3.12"))
        XCTAssertEqual(learningPause(forTitle: "python3"), .repl(command: "python3"))
        XCTAssertEqual(learningPause(forTitle: "python"), .repl(command: "python"))
    }

    func testReplMatchIsCaseInsensitiveAndKeepsTheOriginalName() {
        XCTAssertEqual(learningPause(forTitle: "PSQL"), .repl(command: "PSQL"))
    }

    func testSqlite3NormalizesToSqlite() {
        XCTAssertEqual(learningPause(forTitle: "sqlite3"), .repl(command: "sqlite3"))
        XCTAssertTrue(replCommands.contains("sqlite"))
        XCTAssertFalse(replCommands.contains("sqlite3"))
    }

    func testReplListIsTheSpecList() {
        XCTAssertEqual(replCommands, [
            "python", "ipython", "bpython", "node", "deno", "bun", "irb", "pry", "ghci",
            "lua", "r", "julia", "php", "psql", "mysql", "mariadb", "sqlite", "redis-cli",
            "mongosh", "mongo", "sqlplus", "cqlsh", "clickhouse-client",
        ])
    }

    func testHyphenatedAndShortReplNamesPause() {
        XCTAssertEqual(learningPause(forTitle: "redis-cli"), .repl(command: "redis-cli"))
        XCTAssertEqual(learningPause(forTitle: "R"), .repl(command: "R"))
        XCTAssertEqual(learningPause(forTitle: "lua5.4"), .repl(command: "lua5.4"))
    }

    // MARK: titles that pause nothing

    func testShellsPauseNothing() {
        XCTAssertNil(learningPause(forTitle: "bash"))
        XCTAssertNil(learningPause(forTitle: "zsh"))
    }

    func testEmptyAndForeignTitlesPauseNothing() {
        XCTAssertNil(learningPause(forTitle: ""))
        XCTAssertNil(learningPause(forTitle: "my vi notes"))
        XCTAssertNil(learningPause(forTitle: "vim-like-name"))
        XCTAssertNil(learningPause(forTitle: "user@host: ~/src"))
    }

    /// Only trailing digits and dots are stripped: a REPL name with a different
    /// prefix or a non-version suffix is not in the list.
    func testOnlyTrailingVersionCharactersAreStripped() {
        XCTAssertNil(learningPause(forTitle: "python-config"))
        XCTAssertNil(learningPause(forTitle: "3python"))
        XCTAssertNil(learningPause(forTitle: "nodemon"))
        XCTAssertNil(learningPause(forTitle: "3.12"))
    }

    // MARK: display title

    func testDisplayTitleStripsTheSuffix() {
        XCTAssertEqual(displayTitle(fromTmuxTitle: "less (full screen)"), "less")
        XCTAssertEqual(displayTitle(fromTmuxTitle: "bash"), "bash")
        XCTAssertEqual(displayTitle(fromTmuxTitle: "vi (full screen"), "vi (full screen")
        XCTAssertEqual(tmuxFullScreenTitleSuffix, " (full screen)")
    }

    // MARK: resolution per session kind

    /// With tmux, the outer terminal is on the alternate screen all session, so only the
    /// title decides.
    func testTmuxSessionUsesTheTitleAndIgnoresTheAlternateScreen() {
        XCTAssertNil(resolvedLearningPause(tmuxAttached: true, titlePause: nil, alternateScreen: true, suggestionsShown: true))
        XCTAssertEqual(resolvedLearningPause(tmuxAttached: true, titlePause: .fullScreen(command: "vi"),
                                             alternateScreen: true, suggestionsShown: true),
                       .fullScreen(command: "vi"))
        XCTAssertEqual(resolvedLearningPause(tmuxAttached: true, titlePause: .repl(command: "node"),
                                             alternateScreen: false, suggestionsShown: true),
                       .repl(command: "node"))
    }

    /// Without tmux, the alternate screen decides and titles (not produced by our
    /// format) pause nothing.
    func testRawSessionUsesTheAlternateScreenAndIgnoresTitles() {
        XCTAssertEqual(resolvedLearningPause(tmuxAttached: false, titlePause: nil, alternateScreen: true, suggestionsShown: true),
                       .altScreen)
        XCTAssertNil(resolvedLearningPause(tmuxAttached: false, titlePause: .repl(command: "python3"),
                                           alternateScreen: false, suggestionsShown: true))
        XCTAssertEqual(resolvedLearningPause(tmuxAttached: false, titlePause: .fullScreen(command: "vi"),
                                             alternateScreen: true, suggestionsShown: true),
                       .altScreen)
    }

    // MARK: log fields

    func testLogFields() {
        XCTAssertEqual(LearningPause.fullScreen(command: "vi").logKind, "fullScreen")
        XCTAssertEqual(LearningPause.fullScreen(command: "vi").command, "vi")
        XCTAssertEqual(LearningPause.repl(command: "psql").logKind, "repl")
        XCTAssertEqual(LearningPause.repl(command: "psql").command, "psql")
        XCTAssertEqual(LearningPause.altScreen.logKind, "altScreen")
        XCTAssertNil(LearningPause.altScreen.command)
    }
    // MARK: window id prefix (grouped app session)

    func testWindowIDIsReadFromTheTitlePrefix() {
        XCTAssertEqual(tmuxWindowID(fromTitle: "@14 vim"), "@14")
        XCTAssertEqual(tmuxWindowID(fromTitle: "@0 less (full screen)"), "@0")
        XCTAssertEqual(tmuxWindowID(fromTitle: "@123456789 zsh"), "@123456789")   // max id
        XCTAssertEqual(tmuxWindowID(fromTitle: "@7 "), "@7")                     // empty command
    }

    func testTitleWithoutAValidPrefixHasNoWindowID() {
        XCTAssertNil(tmuxWindowID(fromTitle: "vim"))
        XCTAssertNil(tmuxWindowID(fromTitle: "@14"))                 // no separator
        XCTAssertNil(tmuxWindowID(fromTitle: "@x vim"))
        XCTAssertNil(tmuxWindowID(fromTitle: "@+vim"))               // no digits
        XCTAssertNil(tmuxWindowID(fromTitle: "@1234567890 vim"))     // max + 1 digits
        XCTAssertNil(tmuxWindowID(fromTitle: "user@host: ~/src"))
        XCTAssertNil(tmuxWindowID(fromTitle: ""))
        XCTAssertEqual(tmuxWindowID(fromTitle: "@123456789+vi"), "@123456789")   // max digits
    }

    /// The format's two shapes: a space for a normal pane, `+` for full screen.
    func testTitleParsesBothSeparators() {
        XCTAssertEqual(TmuxTitle("@14 zsh"), TmuxTitle(windowID: "@14", fullScreen: false, command: "zsh"))
        XCTAssertEqual(TmuxTitle("@14+vim"), TmuxTitle(windowID: "@14", fullScreen: true, command: "vim"))
        XCTAssertEqual(TmuxTitle("@0 "), TmuxTitle(windowID: "@0", fullScreen: false, command: ""))
        // The command may itself hold either separator: only the first one splits.
        XCTAssertEqual(TmuxTitle("@2 a+b c"), TmuxTitle(windowID: "@2", fullScreen: false, command: "a+b c"))
        XCTAssertNil(TmuxTitle("vim (full screen)"))
    }

    /// The full-screen mark and REPL commands pause; anything else does not.
    func testPauseReadsTheCompactFormat() {
        XCTAssertEqual(learningPause(forTitle: "@3+vi"), .fullScreen(command: "vi"))
        XCTAssertEqual(learningPause(forTitle: "@3+python3"), .fullScreen(command: "python3"))   // full screen wins
        XCTAssertEqual(learningPause(forTitle: "@3 python3"), .repl(command: "python3"))
        XCTAssertNil(learningPause(forTitle: "@3 bash"))
        XCTAssertNil(learningPause(forTitle: "@3 "))
        // The earlier format (no window id) still reads the same.
        XCTAssertEqual(learningPause(forTitle: "vi (full screen)"), .fullScreen(command: "vi"))
        // Not ours: the old suffix after a space-separated id is just a command.
        XCTAssertNil(learningPause(forTitle: "@3 vi (full screen)"))
    }

    func testDisplayTitleShowsOnlyTheCommand() {
        XCTAssertEqual(displayTitle(fromTmuxTitle: "@3+vi"), "vi")
        XCTAssertEqual(displayTitle(fromTmuxTitle: "@3 zsh"), "zsh")
        XCTAssertEqual(displayTitle(fromTmuxTitle: "vi (full screen)"), "vi")
        XCTAssertEqual(displayTitle(fromTmuxTitle: "@x zsh"), "@x zsh")   // not our prefix
    }

    // MARK: - Title trust (privacy P-M6)

    func testTitleIsUntrustedUntilOneInOurFormatArrives() {
        var trust = TmuxTitleTrust()
        XCTAssertFalse(trust.trusted)
        trust.noteAlternateScreen(true)
        XCTAssertFalse(trust.trusted)
        trust.noteTitle("@1 zsh")
        XCTAssertTrue(trust.trusted)
    }

    /// tmux detached or exited (SSH): the outer terminal leaves the alternate screen, so
    /// the last title stops counting even though no new title arrives.
    func testLeavingTheAlternateScreenRevokesTrust() {
        var trust = TmuxTitleTrust()
        trust.noteTitle("@1 zsh")
        trust.noteAlternateScreen(true)
        XCTAssertTrue(trust.trusted)
        trust.noteAlternateScreen(false)
        XCTAssertFalse(trust.trusted)
        trust.noteAlternateScreen(true)                 // re-entering is not enough
        XCTAssertFalse(trust.trusted)
        trust.noteTitle("@1 zsh")
        XCTAssertTrue(trust.trusted)
    }

    /// Under Mosh the alternate screen never drops, so the end marker is what revokes
    /// trust after tmux ends; a later title in our format (a relaunch) restores it.
    func testTmuxEndRevokesTrust() {
        var trust = TmuxTitleTrust()
        trust.noteTitle("@1 zsh")
        trust.noteAlternateScreen(true)
        trust.noteTmuxEnded()
        XCTAssertFalse(trust.trusted)
        XCTAssertEqual(resolvedLearningPause(tmuxAttached: trust.trusted, titlePause: learningPause(forTitle: "@1 zsh"),
                                             alternateScreen: true, suggestionsShown: true),
                       .altScreen)
        trust.noteTitle("@2 zsh")
        XCTAssertTrue(trust.trusted)
    }

    /// A title our format did not produce (a program's own, or another session's)
    /// revokes trust: it cannot speak for what runs on screen.
    func testForeignTitleRevokesTrust() {
        var trust = TmuxTitleTrust()
        trust.noteTitle("@1+vim")
        trust.noteTitle("user@host: ~/src")
        XCTAssertFalse(trust.trusted)
    }

    /// With trust revoked, the caller passes `tmuxAttached: false`, so the alternate
    /// screen tmux keeps on pauses learning instead of the stale title's nil.
    func testUntrustedTitleFallsBackToTheAlternateScreen() {
        var trust = TmuxTitleTrust()
        trust.noteTitle("@1 zsh")
        trust.noteAlternateScreen(false)
        XCTAssertEqual(resolvedLearningPause(tmuxAttached: trust.trusted, titlePause: learningPause(forTitle: "@1 zsh"),
                                             alternateScreen: true, suggestionsShown: true),
                       .altScreen)
    }
}
