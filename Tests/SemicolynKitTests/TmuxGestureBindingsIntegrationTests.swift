// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import XCTest
@testable import SemicolynKit
#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

/// Real-tmux integration for the private gesture bindings: the app's launch command
/// installs them, and each action's exact `gestureSequence` makes tmux run its command.
///
/// An OUTER tmux runs the launch command in its pane (that pane is the INNER client's
/// terminal), and `send-keys -H` injects raw bytes in one write. Isolated per test via
/// TMUX_TMPDIR + HOME. Skips when tmux is absent, unless SEMICOLYN_REQUIRE_TMUX=1 (CI).
final class TmuxGestureBindingsIntegrationTests: XCTestCase {
    private struct TmuxRequiredButMissing: Error {}
    private var dir = ""

    private static let tmuxInstalled: Bool = {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "command -v tmux >/dev/null"]
        guard (try? p.run()) != nil else { return false }
        p.waitUntilExit()
        return p.terminationStatus == 0
    }()

    override func setUpWithError() throws {
        guard Self.tmuxInstalled else {
            if ProcessInfo.processInfo.environment["SEMICOLYN_REQUIRE_TMUX"] == "1" {
                throw TmuxRequiredButMissing()
            }
            throw XCTSkip("tmux not installed; real-tmux integration skipped")
        }
        // Short path: tmux's socket lives under TMUX_TMPDIR and Unix socket paths cap ~108.
        dir = "/tmp/smt-" + String(UUID().uuidString.prefix(8))
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        guard !dir.isEmpty else { return }
        _ = try? sh("tmux -L outer kill-server; tmux kill-server")
        try? FileManager.default.removeItem(atPath: dir)
    }

    // MARK: - Tests

    func testEveryActionSequenceRunsItsBoundCommand() throws {
        try launchInner()
        XCTAssertEqual(try paneCount(), 1)

        try send(.splitHorizontal)   // new pane to the RIGHT, becomes active
        try waitUntil("split-window -h") { try self.paneCount() == 2 }
        XCTAssertEqual(try inner("#{pane_top}"), "0")
        XCTAssertNotEqual(try inner("#{pane_left}"), "0")

        try send(.zoom)
        try waitUntil("zoom on") { try self.inner("#{window_zoomed_flag}") == "1" }
        try send(.zoom)
        try waitUntil("zoom off") { try self.inner("#{window_zoomed_flag}") == "0" }

        XCTAssertEqual(try inner("#{pane_index}"), "1")
        try send(.cyclePane)
        try waitUntil("select-pane -t +") { try self.inner("#{pane_index}") == "0" }

        try send(.splitVertical)     // splits the left pane; new pane BELOW it, active
        try waitUntil("split-window -v") { try self.paneCount() == 3 }
        XCTAssertEqual(try inner("#{pane_left}"), "0")
        XCTAssertNotEqual(try inner("#{pane_top}"), "0")

        try send(.closePane)
        try waitUntil("kill-pane") { try self.paneCount() == 2 }

        try send(.newWindow)
        try waitUntil("new-window") { try self.windowCount() == 2 }
        XCTAssertEqual(try inner("#{window_index}"), "1")
        try send(.previousWindow)
        try waitUntil("previous-window") { try self.inner("#{window_index}") == "0" }
        try send(.nextWindow)
        try waitUntil("next-window") { try self.inner("#{window_index}") == "1" }
    }

    /// Programs write OUTPUT; only client INPUT can trigger a binding. A pane printing
    /// split's exact sequence must not split.
    func testPaneOutputOfASequenceDoesNotTriggerIt() throws {
        try launchInner()
        // `DO""NE` is typed; the shell prints `DONE`, so the marker only matches OUTPUT.
        try sh("tmux -L outer send-keys -t outer -l " + shellQuoted(#"printf '\033[9900~'; echo DO""NE"#))
        try sh("tmux -L outer send-keys -t outer Enter")
        try waitUntil("printf executed") {
            try self.sh("tmux capture-pane -p -t semicolyn").split(separator: "\n").contains("DONE")
        }
        Thread.sleep(forTimeInterval: 0.5)
        XCTAssertEqual(try paneCount(), 1)
    }

    /// The app need not start the server: a session created elsewhere (no bindings) is
    /// reused as-is and gets the bindings.
    func testReusesExistingSessionStartedWithoutBindings() throws {
        try sh("tmux -f /dev/null new-session -d -s semicolyn -n mine")
        try launchInner()
        XCTAssertEqual(try windowCount(), 1)
        XCTAssertEqual(try inner("#{window_name}"), "mine")
        try send(.splitHorizontal)
        try waitUntil("split in reused session") { try self.paneCount() == 2 }
    }

    /// Learning pause (privacy P-M6): the launch turns titles on for the APP's session
    /// only, with the exact `tmuxTitlesFormat`. The base session (what a desktop attaches
    /// to), the global values and another session stay untouched (no session-local value,
    /// `show` prints nothing).
    func testLaunchSetsSessionScopedTitleOptions() throws {
        try sh("tmux -f /dev/null new-session -d -s other")
        let globalFormat = try sh("tmux show -g -v set-titles-string")
        try launchInner()
        let app = try appSession()
        XCTAssertEqual(try sh("tmux show -t " + app + " -v set-titles"), "on")
        XCTAssertEqual(try sh("tmux show -t " + app + " -v set-titles-string"), tmuxTitlesFormat)
        XCTAssertEqual(try sh("tmux show -t semicolyn -v set-titles"), "")
        XCTAssertEqual(try sh("tmux show -t semicolyn -v set-titles-string"), "")
        XCTAssertEqual(try sh("tmux show -t other -v set-titles"), "")
        XCTAssertEqual(try sh("tmux show -t other -v set-titles-string"), "")
        XCTAssertEqual(try sh("tmux show -g -v set-titles"), "off")
        XCTAssertEqual(try sh("tmux show -g -v set-titles-string"), globalFormat)
        XCTAssertNotEqual(globalFormat, tmuxTitlesFormat)
    }

    /// A preferred slot the user already uses is left untouched; the gesture claims its
    /// fallback slot instead, so it still works and its bytes never reach the pane.
    func testUserOccupiedSlotIsLeftAloneAndGestureUsesFallbackSlot() throws {
        try sh(#"tmux -f /dev/null new-session -d -s semicolyn \; set -s 'user-keys[900]' "$(printf '\033[1;9Z')""#)
        try launchInner()
        XCTAssertTrue(try sh("tmux show -sv 'user-keys[900]'").hasSuffix("[1;9Z"))
        XCTAssertEqual(try sh("tmux show -sv 'user-keys[800]'"), #"\033[9900~"#)
        XCTAssertTrue(try sh("tmux list-keys -T root User800 2>&1").contains("split-window"))

        try runCatInPane()
        try send(.splitHorizontal)
        try waitUntil("split via fallback slot") { try self.paneCount() == 2 }
        XCTAssertFalse(try sh("tmux capture-pane -p -t " + appSession() + ":0.0").contains("[9900~"))
    }

    /// The documented residual: when BOTH the preferred and fallback slots hold user
    /// values, the action is unbound and its raw sequence reaches the foreground program.
    func testDoubleOccupiedSlotLeaksSequenceToPane() throws {
        try sh(#"tmux -f /dev/null new-session -d -s semicolyn \; set -s 'user-keys[900]' "$(printf '\033[1;9Z')" \; set -s 'user-keys[800]' "$(printf '\033[1;9Y')""#)
        try launchInner()
        XCTAssertTrue(try sh("tmux show -sv 'user-keys[800]'").hasSuffix("[1;9Y"))

        try runCatInPane()
        try send(.splitHorizontal)
        try waitUntil("raw sequence echoed by cat -v") {
            try self.sh("tmux capture-pane -p -t " + self.appSession() + ":0.0").contains("^[[9900~")
        }
        XCTAssertEqual(try paneCount(), 1)
    }

    /// The launch reads ALL slots in one `show`, so it must decide each slot from that
    /// slot's own line. Here the preferred slot is user-occupied and the fallback is
    /// already ours from a prior run: a match against the whole multi-line output would
    /// see `[9900~` (on the 800 line) and wrongly claim 900. It must stay on 800 and leave
    /// the user's 900 untouched.
    func testUserPreferredSlotWithOurFallbackStaysOnFallback() throws {
        try sh(#"tmux -f /dev/null new-session -d -s semicolyn \; set -s 'user-keys[900]' "$(printf '\033[1;9Z')" \; set -s 'user-keys[800]' "$(printf '\033[9900~')""#)
        try launchInner()
        XCTAssertEqual(try sh("tmux show -sv 'user-keys[900]'"), #"\033[1;9Z"#)
        XCTAssertEqual(try sh("tmux show -sv 'user-keys[800]'"), #"\033[9900~"#)
        XCTAssertEqual(try sh("tmux list-keys -T root User900 2>&1"), "unknown key: User900")
        XCTAssertTrue(try sh("tmux list-keys -T root User800 2>&1").contains("split-window -h"))
        // The other actions were unaffected: still on their preferred slots.
        XCTAssertEqual(try sh("tmux show -sv 'user-keys[901]'"), #"\033[9901~"#)
        XCTAssertEqual(try sh("tmux show -sv 'user-keys[801]'"), "")

        try runCatInPane()
        try send(.splitHorizontal)
        try waitUntil("split via existing fallback slot") { try self.paneCount() == 2 }
        XCTAssertFalse(try sh("tmux capture-pane -p -t " + appSession() + ":0.0").contains("[9900~"))
    }

    /// With no tmux on PATH the launch prints the sentinel, then the shell's ONE
    /// `tmux: not found` line from the early `exec tmux`, which the probe classifies as
    /// missing. Runs the real command under /bin/sh with a PATH holding only `sh`.
    func testMissingTmuxPrintsSentinelThenOneNotFoundLine() throws {
        try FileManager.default.createDirectory(atPath: dir + "/bin", withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: dir + "/bin/sh", withDestinationPath: "/bin/sh")
        let out = try sh("PATH=" + dir + "/bin " + plainTmuxLaunchCommand(sessionName: "semicolyn"))
        XCTAssertTrue(out.hasPrefix("SEMICOLYN_LAUNCH\r"), out)
        XCTAssertTrue(out.hasSuffix("exec: tmux: not found"), out)
        XCTAssertEqual(out.components(separatedBy: "not found").count, 2, out)
        XCTAssertEqual(classifyTmuxLaunch(output: out), .tmuxMissing)
    }

    /// tmux aborts a `\;` chain at its first failing command. A `tmux` shim ahead on PATH
    /// makes the launch's set/bind call genuinely fail in real tmux (it prepends an
    /// unknown command to that one call; every other call passes straight through). The
    /// bindings are then lost, but the user must still land in the attached session, not
    /// at a bare shell.
    func testFailedBindingChainStillAttaches() throws {
        let real = try sh("command -v tmux")
        let shimDir = dir + "/shim"
        try FileManager.default.createDirectory(atPath: shimDir, withIntermediateDirectories: true)
        let shim = "#!/bin/sh\n"
            + "if [ \"$1\" = set ]; then exec \(real) no-such-command \\; \"$@\"; fi\n"
            + "exec \(real) \"$@\"\n"
        try shim.write(toFile: shimDir + "/tmux", atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: shimDir + "/tmux")

        try launchInner(envAssignments: "PATH=" + shimDir + ":\"$PATH\" ")
        try assertAttachedThroughAppSession()
        XCTAssertEqual(try sh("tmux show -s user-keys"), "user-keys")   // chain really failed
        XCTAssertEqual(try sh("tmux list-keys -T root User900 2>&1"), "unknown key: User900")
    }

    /// tmux 3.4 prints our value unquoted (`user-keys[900] \033[9900~`), but a tmux that
    /// wraps it in double quotes must still read as OURS on reconnect; otherwise 900 would
    /// look user-occupied and the launch would also claim fallback 800. A `tmux` shim on
    /// PATH quotes every value in the `show` output; the rest passes through to real tmux.
    func testDoubleQuotedOwnValueInShowOutputCountsAsOurs() throws {
        try sh(#"tmux -f /dev/null new-session -d -s semicolyn \; set -s 'user-keys[900]' "$(printf '\033[9900~')""#)
        let real = try sh("command -v tmux")
        let shimDir = dir + "/shim"
        try FileManager.default.createDirectory(atPath: shimDir, withIntermediateDirectories: true)
        let shim = "#!/bin/sh\n"
            + #"if [ "$1" = show ]; then \#(real) "$@" | sed 's/^\(user-keys\[[0-9]*\]\) \([^"].*\)$/\1 "\2"/'; exit 0; fi"#
            + "\nexec \(real) \"$@\"\n"
        try shim.write(toFile: shimDir + "/tmux", atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: shimDir + "/tmux")
        XCTAssertEqual(try sh(shimDir + "/tmux show -s user-keys"), #"user-keys[900] "\033[9900~""#)

        try launchInner(envAssignments: "PATH=" + shimDir + ":\"$PATH\" ")
        XCTAssertEqual(try sh("tmux show -sv 'user-keys[900]'"), #"\033[9900~"#)
        XCTAssertEqual(try sh("tmux show -sv 'user-keys[800]'"), "")   // no fallback claimed
        XCTAssertEqual(try sh("tmux list-keys -T root User800 2>&1"), "unknown key: User800")
        XCTAssertTrue(try sh("tmux list-keys -T root User900 2>&1").contains("split-window -h"))
    }

    // MARK: - Scroll bindings (tmux `mouse` off, the default)

    /// At a shell prompt with `mouse off` (the isolated HOME has no config), scroll-up
    /// enters copy mode and scrolls 5 lines per sequence (tmux's own wheel step); the same
    /// number of scroll-downs returns to the bottom and leaves copy mode (`copy-mode -e`).
    /// Nothing reaches the shell, and the user's `mouse` option is untouched.
    func testScrollUpAtPromptScrollsHistoryAndScrollDownExits() throws {
        try launchInner()
        try fillHistory()
        XCTAssertEqual(try sh("tmux show -gv mouse"), "off")

        try send(.scrollUp, times: 2)
        try waitUntil("copy mode, 10 lines up") {
            try self.inner("#{pane_in_mode}/#{scroll_position}") == "1/10"
        }
        XCTAssertEqual(try inner("#{pane_mode}"), "copy-mode")

        try send(.scrollDown)
        try waitUntil("5 lines up") { try self.inner("#{scroll_position}") == "5" }
        try send(.scrollDown)
        try waitUntil("copy mode exited at the bottom") { try self.inner("#{pane_in_mode}") == "0" }
        XCTAssertEqual(try sh("tmux show -gv mouse"), "off")
        XCTAssertFalse(try sh("tmux capture-pane -p -t " + appSession()).contains("[99"))
    }

    /// A full-screen program (alternate screen) keeps the swipe to itself: no copy mode,
    /// and the sequence is consumed by the binding, not typed into the program.
    func testScrollUpInFullScreenProgramDoesNothing() throws {
        try launchInner()
        try sh("tmux -L outer send-keys -t outer -l " + shellQuoted(#"printf '\033[?1049h'; cat -v"#))
        try sh("tmux -L outer send-keys -t outer Enter")
        try waitUntil("full-screen cat -v") {
            try self.inner("#{alternate_on}#{pane_current_command}") == "1cat"
        }
        try send(.scrollUp, times: 3)
        Thread.sleep(forTimeInterval: 0.5)
        XCTAssertEqual(try inner("#{pane_in_mode}"), "0")
        XCTAssertFalse(try sh("tmux capture-pane -p -t " + appSession()).contains("[99"))
    }

    /// Scroll-down at the live bottom (not in copy mode) does nothing: no copy mode, no
    /// bytes in the program.
    func testScrollDownOutsideCopyModeDoesNothing() throws {
        try launchInner()
        try runCatInPane()
        try send(.scrollDown, times: 3)
        Thread.sleep(forTimeInterval: 0.5)
        XCTAssertEqual(try inner("#{pane_in_mode}"), "0")
        XCTAssertFalse(try sh("tmux capture-pane -p -t " + appSession()).contains("[99"))
    }

    /// Copy mode the user entered themselves (prefix `[`) keeps scrolling from where it
    /// is: re-running `copy-mode` on a pane already in copy mode does not reset it.
    func testScrollUpInsideExistingCopyModeScrolls() throws {
        try launchInner()
        try fillHistory()
        try sh("tmux copy-mode -t " + appSession())
        try waitUntil("copy mode") { try self.inner("#{pane_in_mode}") == "1" }
        try send(.scrollUp, times: 2)
        try waitUntil("10 lines up") { try self.inner("#{scroll_position}") == "10" }
    }

    /// tmux runs at most TWO bindings from keys that arrive together: from the third key
    /// within `assume-paste-time` (1ms) on, it treats them as a paste and skips bindings.
    /// This is why `plainTmuxScrollBytes` caps one write at two sequences.
    func testThirdSequenceInOneWriteIsTreatedAsPaste() throws {
        try launchInner()
        try fillHistory()
        try send(.scrollUp, times: 3)
        try waitUntil("copy mode") { try self.inner("#{pane_in_mode}") == "1" }
        Thread.sleep(forTimeInterval: 0.3)
        XCTAssertEqual(try inner("#{scroll_position}"), "10")
    }

    /// Reconnect re-runs the launch against the same server: still exactly 10 bindings,
    /// same slots, still working.
    func testRelaunchKeepsExactlyTenBindings() throws {
        try launchInner()
        try sh("tmux -L outer kill-server")   // client gone; inner server + bindings stay
        try waitUntil("inner client detached") {
            try self.sh("tmux list-clients 2>/dev/null") == ""
        }
        try launchInner()
        let bound = try sh("tmux list-keys -T root").split(separator: "\n").filter { $0.contains(" User9") }
        XCTAssertEqual(bound.count, 10)
        XCTAssertEqual(try sh("tmux show -sv 'user-keys[909]'"), #"\033[9909~"#)
        try send(.splitHorizontal)
        try waitUntil("split after relaunch") { try self.paneCount() == 2 }
    }

    // MARK: - Grouped app session

    /// The app attaches through its own session grouped with the base: switching windows
    /// there leaves the base session's (a desktop's) current window alone, and a window
    /// opened from the app shows in the base too.
    func testAppWindowSwitchLeavesBaseSessionWindow() throws {
        try sh(#"tmux -f /dev/null new-session -d -s semicolyn \; neww \; neww \; selectw -t :0"#)
        try launchInner()
        XCTAssertEqual(try inner("#{window_index}"), "0")
        try send(.nextWindow)
        try waitUntil("app moved to window 1") { try self.inner("#{window_index}") == "1" }
        XCTAssertEqual(try sh("tmux display -p -t semicolyn '#{window_index}'"), "0")
        try send(.newWindow)
        try waitUntil("window opened from the app") { try self.windowCount() == 4 }
        XCTAssertEqual(try sh("tmux display -p -t semicolyn '#{session_windows}'"), "4")
        XCTAssertEqual(try sh("tmux display -p -t semicolyn '#{window_index}'"), "0")
    }

    /// The app's session is named `<base>-mobile-<pid>`, is grouped with the base, and is
    /// destroyed when its client goes away; the base and its windows stay.
    func testAppSessionIsGroupedAndDestroyedWhenTheClientGoes() throws {
        try sh(#"tmux -f /dev/null new-session -d -s semicolyn \; neww"#)
        try launchInner()
        let app = try appSession()
        XCTAssertEqual(try sh("tmux display -p -t " + app + " '#{session_group}'"), "semicolyn")
        XCTAssertEqual(try sh("tmux show -t " + app + " -v destroy-unattached"), "on")
        XCTAssertEqual(try sh("tmux show -t semicolyn -v destroy-unattached"), "")
        try sh("tmux -L outer kill-server")   // the connection drops
        try waitUntil("app session destroyed") {
            try self.sh("tmux has-session -t =" + app + " 2>/dev/null && echo up") == ""
        }
        XCTAssertEqual(try sh("tmux display -p -t semicolyn '#{session_windows}'"), "2")
    }

    /// `restoreWindow` lands the app on that window, in the app's session only.
    func testRestoreWindowSelectsItInTheAppSessionOnly() throws {
        try sh(#"tmux -f /dev/null new-session -d -s semicolyn \; neww \; neww \; selectw -t :0"#)
        let target = try sh("tmux display -p -t semicolyn:2 '#{window_id}'")
        try launchInner(launch: plainTmuxLaunchCommand(sessionName: "semicolyn", restoreWindow: target))
        try waitUntil("app on the restored window") { try self.inner("#{window_id}") == target }
        XCTAssertEqual(try sh("tmux display -p -t semicolyn '#{window_index}'"), "0")
    }

    /// A new grouped session opens on its LOWEST window; the launch moves the app to the
    /// base session's current window instead, so the phone opens where the desktop is.
    func testAppOpensOnTheBaseSessionsCurrentWindow() throws {
        try sh(#"tmux -f /dev/null new-session -d -s semicolyn \; neww \; neww \; selectw -t :1"#)
        try launchInner()
        try assertAttachedThroughAppSession()
        try waitUntil("app on the base's current window") { try self.inner("#{window_index}") == "1" }
        XCTAssertEqual(try sh("tmux display -p -t semicolyn '#{window_index}'"), "1")
    }

    /// A remembered window that has since closed still attaches, with titles on (the
    /// failing `selectw` is last in the chain), on the base session's current window.
    func testRestoreWindowThatIsGoneStillAttachesWithTitles() throws {
        try sh(#"tmux -f /dev/null new-session -d -s semicolyn \; neww \; selectw -t :1"#)
        try launchInner(launch: plainTmuxLaunchCommand(sessionName: "semicolyn", restoreWindow: "@999", typed: false))
        let app = try appSession()
        try waitUntil("app on the base's current window") { try self.inner("#{window_index}") == "1" }
        XCTAssertEqual(try sh("tmux show -t " + app + " -v set-titles"), "on")
        XCTAssertEqual(try sh("tmux show -t " + app + " -v destroy-unattached"), "on")
    }

    /// The app session's status bar names the base session, for the default
    /// `status-left` and for a user's own one using the `#S` shorthand; the base session
    /// and the global option keep theirs.
    func testAppStatusBarShowsTheBaseSessionName() throws {
        for (userStatus, expected) in [(nil, "[semicolyn] "), ("<#S|#{session_name}> ", "<semicolyn|semicolyn> ")] {
            try sh(#"tmux -f /dev/null new-session -d -s semicolyn"#)
            if let userStatus { try sh("tmux set -g status-left " + shellQuoted(userStatus)) }
            let global = try sh("tmux show -gv status-left")
            try launchInner(launch: plainTmuxLaunchCommand(sessionName: "semicolyn", typed: false))
            let app = try appSession()
            XCTAssertTrue(app.hasPrefix("semicolyn-mobile-"), app)
            try waitUntil("app status-left set") {
                try self.sh("tmux display -p -t =" + app + ": '#{E:status-left}'") == expected.trimmingCharacters(in: .whitespaces)
            }
            // Set on the app session only: the base has no session value of its own,
            // and the global value is the user's.
            XCTAssertEqual(try sh("tmux show -v -t =semicolyn: status-left"), "")
            XCTAssertEqual(try sh("tmux show -gv status-left"), global)
            try sh("tmux -L outer kill-server; tmux kill-server; true")
        }
    }

    /// A remembered id that now belongs to ANOTHER session (ids are reused after a server
    /// restart) never moves that session: the select is scoped to the app's session, so
    /// it fails there and the app stays on the base's current window.
    func testRestoreWindowOfAnotherSessionMovesNothing() throws {
        try sh(#"tmux -f /dev/null new-session -d -s semicolyn \; neww \; selectw -t :1"#)
        try sh(#"tmux new-session -d -s other \; neww \; selectw -t :0"#)
        let foreign = try sh("tmux display -p -t other:1 '#{window_id}'")
        try launchInner(launch: plainTmuxLaunchCommand(sessionName: "semicolyn", restoreWindow: foreign, typed: false))
        try assertAttachedThroughAppSession()
        try waitUntil("app on the base's current window") { try self.inner("#{window_index}") == "1" }
        XCTAssertNotEqual(try inner("#{window_id}"), foreign)
        XCTAssertEqual(try sh("tmux display -p -t other '#{window_index}'"), "0")
        XCTAssertEqual(try sh("tmux display -p -t semicolyn '#{window_index}'"), "1")
    }

    /// The title tmux actually SENDS to the terminal (the outer pane's title) is in
    /// `tmuxTitlesFormat`: the app reads back the id of the window it is on and the
    /// command, and the full-screen mark when the pane is on its alternate screen.
    func testTitleCarriesTheCurrentWindowID() throws {
        try sh(#"tmux -f /dev/null new-session -d -s semicolyn \; neww \; set -as terminal-features "*:title""#)
        try launchInner()
        try send(.previousWindow)
        try waitUntil("app on window 0") { try self.inner("#{window_index}") == "0" }
        let id = try inner("#{window_id}")
        let command = try inner("#{pane_current_command}")
        try waitUntil("title for window 0 sent") { try self.outerTitle() == id + " " + command }
        let title = try outerTitle()
        XCTAssertEqual(tmuxWindowID(fromTitle: title), id)
        XCTAssertEqual(displayTitle(fromTmuxTitle: title), command)
        XCTAssertNil(learningPause(forTitle: title))

        try sh("tmux -L outer send-keys -t outer -l " + shellQuoted(#"printf '\033[?1049h'; cat -v"#))
        try sh("tmux -L outer send-keys -t outer Enter")
        try waitUntil("full-screen title sent") { try self.outerTitle().hasPrefix(id + "+") }
        XCTAssertEqual(learningPause(forTitle: try outerTitle()), .fullScreen(command: "cat"))
    }

    /// The title the inner tmux last set on the outer terminal.
    private func outerTitle() throws -> String {
        try sh("tmux -L outer display -p -t outer '#{pane_title}'")
    }

    // MARK: - Direct launch (mosh-server session command)

    /// The direct variant (run as mosh-server's command, no interactive shell) attaches
    /// with the private bindings installed, and the gestures work.
    func testDirectLaunchAttachesWithBindings() throws {
        try launchInner(launch: plainTmuxDirectLaunchCommand(sessionName: "semicolyn", nonce: "Xy7Qk2Ma"))
        try assertAttachedThroughAppSession(id: "Xy7Qk2Ma")
        XCTAssertEqual(try sh("tmux show -sv 'user-keys[900]'"), #"\033[9900~"#)
        XCTAssertTrue(try sh("tmux list-keys -T root User907 2>&1").contains("select-pane -t +"))
        try send(.splitHorizontal)
        try waitUntil("split via direct launch") { try self.paneCount() == 2 }
    }

    /// tmux absent from the (non-interactive) PATH: the sentinel, then the distinct
    /// marker, then the user's login shell runs as `$SHELL -l` (a fake shell here that
    /// reports its arguments). No `tmux: not found` line, so the probe stays inconclusive
    /// and the app's marker-driven in-band fallback is what reacts.
    func testDirectMissingTmuxPrintsMarkerThenRunsLoginShell() throws {
        try FileManager.default.createDirectory(atPath: dir + "/bin", withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: dir + "/bin/sh", withDestinationPath: "/bin/sh")
        let fake = try writeFakeShell(name: "fakeshell", body: #"printf 'FAKESHELL %s\n' "$*""#)
        let out = try sh("PATH=" + dir + "/bin SHELL=" + fake + " "
                         + plainTmuxDirectLaunchCommand(sessionName: "semicolyn", nonce: "Xy7Qk2Ma") + " </dev/null")
        XCTAssertEqual(out, "SEMICOLYN_LAUNCH\rSEMICOLYN_NOTMUX_Xy7Qk2Ma\nFAKESHELL -l")
        XCTAssertTrue(containsPlainTmuxNoTmuxMarker(out, nonce: "Xy7Qk2Ma"))
        XCTAssertFalse(containsPlainTmuxNoTmuxMarker(out, nonce: "Zz9Pp1Qq"))
        XCTAssertEqual(classifyTmuxLaunch(output: out), .inconclusive)
    }

    /// SHELL unset: the fallback is a login `sh` (it reads `$HOME/.profile`).
    func testDirectMissingTmuxWithoutShellFallsBackToLoginSh() throws {
        try FileManager.default.createDirectory(atPath: dir + "/bin", withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: dir + "/bin/sh", withDestinationPath: "/bin/sh")
        try "echo PROFILE_RAN\n".write(toFile: dir + "/.profile", atomically: true, encoding: .utf8)
        let out = try sh("unset SHELL;PATH=" + dir + "/bin "
                         + plainTmuxDirectLaunchCommand(sessionName: "semicolyn", nonce: "Xy7Qk2Ma") + " </dev/null")
        XCTAssertTrue(out.hasPrefix("SEMICOLYN_LAUNCH\rSEMICOLYN_NOTMUX_Xy7Qk2Ma\n"), out)
        XCTAssertTrue(out.hasSuffix("PROFILE_RAN"), out)
    }

    /// Detaching leaves the user at their login shell (the Mosh session would live on);
    /// the app's session goes away (`destroy-unattached`) and the base session survives. The in-band variant `exec`s attach, so its pane
    /// would end; here the outer pane stays alive running the fallback shell.
    func testDirectDetachRunsLoginShellAndKeepsSession() throws {
        try sh("tmux -f /dev/null new-session -d -s semicolyn")   // pane shell != fake shell
        let fake = try writeFakeShell(name: "fakeshell",
                                      body: #"printf '%s\n' "$*" > "\#(dir)/fallback-ran"; exec cat"#)
        try launchInner(envAssignments: "SHELL=" + fake + " ",
                        launch: plainTmuxDirectLaunchCommand(sessionName: "semicolyn", nonce: "Xy7Qk2Ma"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir + "/fallback-ran"))
        let app = try appSession()
        try sh("tmux detach-client -s " + app)
        try waitUntil("fallback shell ran after detach") {
            FileManager.default.fileExists(atPath: self.dir + "/fallback-ran")
        }
        XCTAssertEqual(try sh("cat " + dir + "/fallback-ran"), "-l")
        XCTAssertEqual(try sh("tmux -L outer display-message -p -t outer '#{pane_current_command}'"), "cat")
        XCTAssertEqual(try sh("tmux has-session -t =semicolyn 2>&1 && echo alive"), "alive")
        XCTAssertEqual(try sh("tmux has-session -t =" + app + " 2>/dev/null && echo alive"), "")
        // The end marker reached the terminal, before the login shell.
        XCTAssertTrue(try sh("tmux -L outer capture-pane -p -t outer").contains(plainTmuxEndedMarker))
    }

    /// Killing the app's session (its client exits) also lands in the login shell.
    func testDirectSessionKilledRunsLoginShell() throws {
        try sh("tmux -f /dev/null new-session -d -s semicolyn")
        let fake = try writeFakeShell(name: "fakeshell",
                                      body: #"printf '%s\n' "$*" > "\#(dir)/fallback-ran"; exec cat"#)
        try launchInner(envAssignments: "SHELL=" + fake + " ",
                        launch: plainTmuxDirectLaunchCommand(sessionName: "semicolyn", nonce: "Xy7Qk2Ma"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir + "/fallback-ran"))
        try sh("tmux kill-session -t =" + appSession())
        try waitUntil("fallback shell ran after kill-session") {
            FileManager.default.fileExists(atPath: self.dir + "/fallback-ran")
        }
        XCTAssertEqual(try sh("cat " + dir + "/fallback-ran"), "-l")
        XCTAssertEqual(try sh("tmux -L outer display-message -p -t outer '#{pane_current_command}'"), "cat")
    }

    /// The in-band variant ends with the launch: detaching ends the pane's process (in the
    /// app it returns to the shell the launch was typed into), the contrast that makes the
    /// direct variant's login-shell fallback necessary.
    func testInBandDetachEndsTheLaunchProcess() throws {
        try launchInner()
        try sh("tmux detach-client -s " + appSession())
        try waitUntil("outer pane exited with the in-band launch") {
            try self.sh("tmux -L outer has-session -t outer 2>/dev/null && echo up") == ""
        }
    }

    /// Under Mosh the client holds the alternate screen, so the end of tmux is visible to
    /// the app only through `plainTmuxEndedMarker`: printed once the app's client is gone,
    /// and never while it is attached (the launch text itself does not contain it).
    func testInBandPrintsTheEndMarkerOnlyAfterDetach() throws {
        try launchInner()
        try sh("tmux -L outer set -t outer remain-on-exit on")
        try assertAttachedThroughAppSession()
        XCTAssertFalse(try sh("tmux -L outer capture-pane -p -t outer").contains(plainTmuxEndedMarker))
        try sh("tmux detach-client -s " + appSession())
        try waitUntil("in-band launch finished") {
            try self.sh("tmux -L outer display -p -t outer '#{pane_dead}'") == "1"
        }
        XCTAssertTrue(try sh("tmux -L outer capture-pane -p -t outer").contains(plainTmuxEndedMarker))
    }

    // MARK: - Helpers

    /// Run `script` under /bin/sh with tmux isolated to `dir`. Output goes to a file, not a
    /// Pipe: a forked tmux server can inherit a pipe's write end and block a read forever.
    ///
    /// Spawns via raw `posix_spawn` + an exclusive `waitpid`, NOT `Foundation.Process`.
    /// Verified on this toolchain (swift:6.1 on Linux): both `Process.waitUntilExit()` and
    /// `Process.isRunning` hang forever once the spawned command leaves a live descendant
    /// behind (confirmed with an isolated repro, `sh -c "sleep 1000 & true"`, no tmux
    /// involved -- exactly what `tmux ... new-session -d` does on purpose, to keep the
    /// server running), while a raw `waitpid` on the same pid reaps it within
    /// milliseconds. So the bug is in Foundation's own termination bookkeeping, not specific
    /// to `waitUntilExit()`; routing this pid through `Process` at all -- even just to read
    /// `isRunning` -- means Foundation's internal reaper can also try to `waitpid` it,
    /// racing our own call (the loser gets ECHILD once the zombie is already reaped, an
    /// ambiguous "did it exit or did something else eat it" state). Posix-spawning directly
    /// means Foundation never tracks this pid at all, so our `waitpid` is the only reaper
    /// and there is no race to reason about.
    @discardableResult
    private func sh(_ script: String) throws -> String {
        let outPath = dir + "/out-" + UUID().uuidString
        _ = FileManager.default.createFile(atPath: outPath, contents: nil)
        let outFd = open(outPath, O_WRONLY)
        precondition(outFd >= 0, "open(\(outPath)) failed: \(String(cString: strerror(errno)))")
        defer {
            close(outFd)
            try? FileManager.default.removeItem(atPath: outPath)
        }

        var env = ProcessInfo.processInfo.environment
        env["TMUX_TMPDIR"] = dir
        env["HOME"] = dir
        env["LANG"] = "C.UTF-8"   // tmux refuses non-UTF-8 locales on some builds
        env.removeValue(forKey: "TMUX")
        var envp: [UnsafeMutablePointer<CChar>?] = env.map { strdup("\($0.key)=\($0.value)") }
        envp.append(nil)
        defer { envp.forEach { free($0) } }

        var fileActions = posix_spawn_file_actions_t()
        posix_spawn_file_actions_init(&fileActions)
        posix_spawn_file_actions_adddup2(&fileActions, outFd, 1)
        posix_spawn_file_actions_adddup2(&fileActions, outFd, 2)
        posix_spawn_file_actions_addclose(&fileActions, outFd)
        defer { posix_spawn_file_actions_destroy(&fileActions) }

        let argv: [UnsafeMutablePointer<CChar>?] = [strdup("/bin/sh"), strdup("-c"), strdup(script), nil]
        defer { argv.forEach { free($0) } }

        var pid: pid_t = 0
        let spawnResult = posix_spawn(&pid, "/bin/sh", &fileActions, nil, argv, envp)
        precondition(spawnResult == 0, "posix_spawn failed: \(String(cString: strerror(spawnResult)))")

        var status: Int32 = 0
        while true {
            let r = waitpid(pid, &status, 0)
            if r == pid { break }
            precondition(r == -1 && errno == EINTR, "waitpid(\(pid)) failed: r=\(r) errno=\(errno)")
        }
        return try String(contentsOfFile: outPath, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func shellQuoted(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "'", with: #"'\''"#) + "'"
    }

    /// Start the app's launch command as the INNER client inside an OUTER tmux pane and
    /// wait until it is attached (bindings are installed before `attach-session`).
    /// `envAssignments` (e.g. `PATH=...`) are applied to the launch command only.
    /// `launch` defaults to the in-band launch command.
    private func launchInner(envAssignments: String = "",
                             launch: String = plainTmuxLaunchCommand(sessionName: "semicolyn")) throws {
        try sh("tmux -L outer -f /dev/null new-session -d -s outer -x 120 -y 40 "
               + shellQuoted("env -u TMUX " + envAssignments + launch))
        try waitUntil("inner client attached") {
            try self.sh("tmux list-clients 2>/dev/null") != ""
        }
    }

    /// The session the inner client (the app) is attached to: its own, grouped with
    /// `semicolyn`.
    private func appSession() throws -> String {
        try sh("tmux list-clients -F '#{session_name}'")
    }

    /// The one client is on `semicolyn-mobile-<id>`, in `semicolyn`'s group: `id` is the
    /// direct launch's nonce when given, else the typed launch's shell PID (digits).
    private func assertAttachedThroughAppSession(id: String? = nil,
                                                 file: StaticString = #filePath, line: UInt = #line) throws {
        let app = try appSession()
        if let id {
            XCTAssertEqual(app, tmuxMobileSessionName(base: "semicolyn", nonce: id), file: file, line: line)
        } else {
            XCTAssertTrue(app.hasPrefix("semicolyn" + tmuxMobileSessionInfix), app, file: file, line: line)
            XCTAssertTrue(app.dropFirst(("semicolyn" + tmuxMobileSessionInfix).count).allSatisfy(\.isNumber),
                          app, file: file, line: line)
        }
        XCTAssertEqual(try sh("tmux display -p -t " + app + " '#{session_group}'"), "semicolyn",
                       file: file, line: line)
    }

    /// Write an executable `/bin/sh` script `dir/<name>` with `body`, standing in for the
    /// user's `$SHELL`. Returns its path.
    private func writeFakeShell(name: String, body: String) throws -> String {
        let path = dir + "/" + name
        try ("#!/bin/sh\n" + body + "\n").write(toFile: path, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path)
        return path
    }

    /// Type `cat -v` into the inner pane and wait until it is the foreground program, so
    /// any gesture bytes tmux does NOT consume show up in the pane as `^[[...~`.
    private func runCatInPane() throws {
        try sh("tmux -L outer send-keys -t outer -l 'cat -v'")
        try sh("tmux -L outer send-keys -t outer Enter")
        try waitUntil("cat -v is the foreground program") {
            try self.inner("#{pane_current_command}") == "cat"
        }
    }

    /// Write `action`'s exact gesture bytes, `times` copies back to back, to the inner
    /// client in ONE write (as the app sends a multi-line scroll run).
    private func send(_ action: TmuxAction, times: Int = 1) throws {
        let bytes = Array(repeating: action.gestureSequence, count: times).flatMap { $0 }
        let hex = bytes.map { String(format: "%02x", $0) }.joined(separator: " ")
        try sh("tmux -L outer send-keys -t outer -H " + hex)
    }

    /// Print 300 lines into the inner pane's shell so it has history to scroll.
    private func fillHistory() throws {
        try sh("tmux -L outer send-keys -t outer -l 'seq 1 300'")
        try sh("tmux -L outer send-keys -t outer Enter")
        try waitUntil("history filled") { try self.inner("#{history_size}") != "0" }
    }

    /// Expand a tmux format against the app session's active pane.
    private func inner(_ format: String) throws -> String {
        try sh("tmux display-message -p -t " + appSession() + " " + shellQuoted(format))
    }

    private func paneCount() throws -> Int { Int(try inner("#{window_panes}")) ?? -1 }
    private func windowCount() throws -> Int { Int(try inner("#{session_windows}")) ?? -1 }

    /// Poll `condition` every 50ms for up to 5s; record a failure naming `what` on timeout.
    private func waitUntil(_ what: String, _ condition: () throws -> Bool) throws {
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline {
            if try condition() { return }
            Thread.sleep(forTimeInterval: 0.05)
        }
        XCTFail("timed out waiting for: \(what)")
    }
}
