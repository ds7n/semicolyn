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

/// Real-tmux integration for the plain-tmux launch and the control commands: the app's
/// launch attaches straight to the session (`semicolyn`, the one a desktop uses), and
/// each action's exact `controlCommand`, sent through a real `tmux -C` client attached to
/// that session (as the app's control connection is), acts on it.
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

    /// The app need not start the server: a session created elsewhere is reused as-is and
    /// the control commands work on it.
    func testReusesExistingSession() throws {
        try sh("tmux -f /dev/null new-session -d -s semicolyn -n mine")
        try launchInner()
        XCTAssertEqual(try windowCount(), 1)
        XCTAssertEqual(try inner("#{window_name}"), "mine")
        try send(.splitHorizontal)
        try waitUntil("split in reused session") { try self.paneCount() == 2 }
    }

    /// Learning pause (privacy P-M6): the launch turns titles on for the session it
    /// attaches to only, with the exact `tmuxTitlesFormat`. The global values and another
    /// session stay untouched (no session-local value, `show` prints nothing).
    func testLaunchSetsSessionScopedTitleOptions() throws {
        try sh("tmux -f /dev/null new-session -d -s other")
        let globalFormat = try sh("tmux show -g -v set-titles-string")
        try launchInner()
        try assertAttached(to: "semicolyn")
        XCTAssertEqual(try sh("tmux show -t =semicolyn: -v set-titles"), "on")
        XCTAssertEqual(try sh("tmux show -t =semicolyn: -v set-titles-string"), tmuxTitlesFormat)
        XCTAssertEqual(try sh("tmux show -t other -v set-titles"), "")
        XCTAssertEqual(try sh("tmux show -t other -v set-titles-string"), "")
        XCTAssertEqual(try sh("tmux show -g -v set-titles"), "off")
        XCTAssertEqual(try sh("tmux show -g -v set-titles-string"), globalFormat)
        XCTAssertNotEqual(globalFormat, tmuxTitlesFormat)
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

    // MARK: - Inline pictures

    /// The focus nudge reaches a program exactly as a terminal would send it.
    func testResendPicturesReachesAProgram() throws {
        try launchInner()
        let log = dir + "/program.log"
        try sh("tmux new-window -t =semicolyn: \"stty raw -echo; exec cat > \(log)\"")
        try waitUntil("cat runs") { try self.inner("#{pane_current_command}") == "cat" }
        try control([try XCTUnwrap(tmuxResendPicturesCommand(paneID: try inner("#{pane_id}")))])
        try waitUntil("focus out and in") {
            FileManager.default.contents(atPath: log) == Data("\u{1B}[O\u{1B}[I".utf8)
        }
    }

    /// A shell gets nothing: what is typed next is all it reads.
    func testResendPicturesSparesAShell() throws {
        try launchInner()
        let log = dir + "/shell.log"
        try sh("tmux new-window -t =semicolyn: \"stty raw -echo; : > \(log).up; read -r x; echo \\\"\\$x\\\" > \(log); sleep 60\"")
        try waitUntil("shell waits") { FileManager.default.fileExists(atPath: log + ".up") }
        let pane = try inner("#{pane_id}")
        XCTAssertTrue(["sh", "bash", "dash"].contains(try inner("#{pane_current_command}")))
        try control([try XCTUnwrap(tmuxResendPicturesCommand(paneID: pane))])
        try sh("tmux send-keys -t \(pane) -H 41 0a")
        try waitUntil("the shell read its line") { (FileManager.default.contents(atPath: log)?.isEmpty ?? true) == false }
        XCTAssertEqual(FileManager.default.contents(atPath: log), Data("A\n".utf8))
    }

    // MARK: - Tap-to-pane and the control client's footprint

    /// The layout query, run through a real control client, parses, and the hit test
    /// picks each pane from a cell inside it; selecting that pane makes it active.
    func testLayoutQueryHitTestsTheRealPanes() throws {
        try launchInner()
        try send(.splitHorizontal)
        try waitUntil("two panes") { try self.paneCount() == 2 }
        let out = try control([try XCTUnwrap(tmuxPaneLayoutQuery(session: session))])
        let lines = out.split(separator: "\n").map(String.init).filter { isValidTmuxPaneID(String($0.prefix { $0 != " " })) }
        let layout = try XCTUnwrap(parseTmuxPaneLayout(lines), out)
        XCTAssertEqual(layout.panes.count, 2)
        XCTAssertFalse(layout.zoomed)
        XCTAssertEqual(layout.rowsAbove, 0)
        let left = try XCTUnwrap(layout.pane(atCol: 1, row: 1))
        let right = try XCTUnwrap(layout.pane(atCol: layout.panes.map { $0.left + $0.width }.max()!, row: 1))
        XCTAssertNotEqual(left.id, right.id)
        XCTAssertTrue(right.active)   // the split's new pane
        try control([try XCTUnwrap(tmuxSelectPaneCommand(paneID: left.id))])
        try waitUntil("left pane active") { try self.inner("#{pane_id}") == left.id }
    }

    /// Real tmux output through the app's reply matching (`TmuxControlClient`): the attach
    /// command's block, the scroll's `if-shell` children and a user's `after-*` hook all
    /// add blocks that answer no line of the app's, and each command still gets its own
    /// reply. Plain in-order matching would hand the query a hook's or child's block.
    func testRealRepliesMatchTheirCommandsPastIfShellChildrenAndHooks() throws {
        try launchInner()
        let app = session
        try sh("tmux set-hook -g after-split-window 'display-message -p hooked'")
        var client = TmuxControlClient()
        _ = client.channelOpened()
        _ = client.feed(Array("%begin 1 1 1\n\(TmuxControlClient.readyToken)\n%end 1 1 1\n".utf8))
        let scroll = try XCTUnwrap(TmuxAction.scrollUp.controlCommand(session: app))
        let split = try XCTUnwrap(TmuxAction.splitHorizontal.controlCommand(session: app))
        let query = "display-message -p -t =\(app): \"#{session_name}\""
        var lines: [String] = []
        for command in [scroll, split, query] {
            lines += try client.send(command).get().line.split(separator: "\n").map(String.init)
        }
        XCTAssertEqual(lines.count, 4)   // the scroll's line, its fence, the split, the query

        let out = try control(lines)
        let begins = out.split(separator: "\n").filter { $0.hasPrefix("%begin ") }.count
        XCTAssertGreaterThan(begins, lines.count + 1, "extra blocks expected:\n\(out)")
        let done = client.feed(Array((out + "\n").utf8)).completions
        XCTAssertEqual(done.map(\.command), [scroll, split, query], out)
        XCTAssertEqual(done.map(\.reply.isError), [false, false, false], out)
        XCTAssertEqual(done.last?.reply.lines, [app], out)
    }

    /// The control client never resizes the app's window (`ignore-size`), and its own
    /// attach never moves the session's current window.
    func testControlClientLeavesSizesAndWindowAlone() throws {
        try sh(#"tmux -f /dev/null new-session -d -s semicolyn \; neww \; selectw -t :0"#)
        try launchInner()
        let size = try inner("#{window_width}x#{window_height}")
        try control(["display-message -p ok"])
        XCTAssertEqual(try inner("#{window_index}"), "0")
        try send(.nextWindow)
        try waitUntil("app on window 1") { try self.inner("#{window_index}") == "1" }
        XCTAssertEqual(try inner("#{window_width}x#{window_height}"), size)
    }

    // MARK: - Scroll over control (tmux `mouse` off, the default)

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
        XCTAssertFalse(try sh("tmux capture-pane -p -t =semicolyn:").contains("[99"))
    }

    /// A full-screen program (alternate screen) keeps the swipe to itself: no copy mode,
    /// and nothing is typed into the program.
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
        XCTAssertFalse(try sh("tmux capture-pane -p -t =semicolyn:").contains("[99"))
    }

    /// Scroll-down at the live bottom (not in copy mode) does nothing: no copy mode, no
    /// bytes in the program.
    func testScrollDownOutsideCopyModeDoesNothing() throws {
        try launchInner()
        try runCatInPane()
        try send(.scrollDown, times: 3)
        Thread.sleep(forTimeInterval: 0.5)
        XCTAssertEqual(try inner("#{pane_in_mode}"), "0")
        XCTAssertFalse(try sh("tmux capture-pane -p -t =semicolyn:").contains("[99"))
    }

    /// Copy mode the user entered themselves (prefix `[`) keeps scrolling from where it
    /// is: re-running `copy-mode` on a pane already in copy mode does not reset it.
    func testScrollUpInsideExistingCopyModeScrolls() throws {
        try launchInner()
        try fillHistory()
        try sh("tmux copy-mode -t =semicolyn:")
        try waitUntil("copy mode") { try self.inner("#{pane_in_mode}") == "1" }
        try send(.scrollUp, times: 2)
        try waitUntil("10 lines up") { try self.inner("#{scroll_position}") == "10" }
    }

    // MARK: - One shared session

    /// The app attaches to the session a desktop uses: a desktop client attached to it
    /// stays on the same session, and a window switch or a new window from the app moves
    /// the one current window both of them show. No other session is created.
    func testAppAndDesktopShareTheSessionAndItsCurrentWindow() throws {
        try sh(#"tmux -f /dev/null new-session -d -s semicolyn \; neww \; neww \; selectw -t :1"#)
        try launchInner()
        try assertAttached(to: "semicolyn")
        try sh("tmux -L outer new-session -d -s desk -x 100 -y 30 " + shellQuoted("env -u TMUX tmux attach -t =semicolyn"))
        try waitUntil("desktop client attached") {
            try self.sh("tmux list-clients -F '#{session_name}'") == "semicolyn\nsemicolyn"
        }
        XCTAssertEqual(try inner("#{window_index}"), "1")   // opens where the desktop is
        try send(.nextWindow)
        try waitUntil("the shared current window moved") { try self.inner("#{window_index}") == "2" }
        try send(.newWindow)
        try waitUntil("window opened from the app") { try self.windowCount() == 4 }
        XCTAssertEqual(try inner("#{window_index}"), "3")
        XCTAssertEqual(try sh("tmux list-clients -F '#{session_name}'"), "semicolyn\nsemicolyn")
        XCTAssertEqual(try sh("tmux list-sessions -F '#{session_name}'"), "semicolyn")
    }

    /// `new -A` looks the name up exactly: with only `semicolyn` (a longer name starting
    /// with it) on the server, launching `semi` creates and attaches `semi`, never
    /// `semicolyn`. Titles go on `semi` only, and `semicolyn` keeps its window.
    func testLaunchNeverAttachesToASessionThatOnlyStartsWithTheName() throws {
        try sh(#"tmux -f /dev/null new-session -d -s semicolyn -n theirs \; neww \; selectw -t :0"#)
        try launchInner(launch: plainTmuxLaunchCommand(sessionName: "semi"))
        try assertAttached(to: "semi")
        XCTAssertEqual(try sh("tmux list-sessions -F '#{session_name} #{session_attached}'"), "semi 1\nsemicolyn 0")
        XCTAssertEqual(try sh("tmux show -t =semi: -v set-titles"), "on")
        XCTAssertEqual(try sh("tmux show -t =semicolyn: -v set-titles"), "")
        XCTAssertEqual(try sh("tmux display -p -t =semicolyn: '#{window_index} #{window_name}'"), "0 theirs")
    }

    /// Nothing the launch does outlives its client but the titles: no session of its own,
    /// no `destroy-unattached`, and the session and its windows survive the connection
    /// dropping.
    func testSessionSurvivesTheConnectionDropping() throws {
        try sh(#"tmux -f /dev/null new-session -d -s semicolyn \; neww"#)
        try launchInner()
        try assertAttached(to: "semicolyn")
        XCTAssertEqual(try sh("tmux show -t =semicolyn: -v destroy-unattached"), "")
        try sh("tmux -L outer kill-server")   // the connection drops
        try waitUntil("app client gone") { try self.sh("tmux list-clients 2>/dev/null") == "" }
        XCTAssertEqual(try sh("tmux list-sessions -F '#{session_name} #{session_windows}'"), "semicolyn 2")
    }

    /// The launch leaves the status bar alone: no session value of `status-left`, and the
    /// user's global one (using `#S`) still names the session.
    func testLaunchLeavesTheStatusBarAlone() throws {
        try sh("tmux -f /dev/null new-session -d -s semicolyn")
        try sh("tmux set -g status-left " + shellQuoted("<#S|#{session_name}> "))
        try launchInner()
        XCTAssertEqual(try sh("tmux show -v -t =semicolyn: status-left"), "")
        XCTAssertEqual(try sh("tmux show -gv status-left"), "<#S|#{session_name}>")   // `sh` trims
        XCTAssertEqual(try inner("#{E:status-left}"), "<semicolyn|semicolyn>")
    }

    /// The title tmux actually SENDS to the terminal (the outer pane's title) is in
    /// `tmuxTitlesFormat`: the command alone, then the full-screen suffix when the pane
    /// is on its alternate screen.
    func testTitleCarriesTheCurrentCommand() throws {
        try sh(#"tmux -f /dev/null new-session -d -s semicolyn \; neww \; set -as terminal-features "*:title""#)
        try launchInner()
        try send(.previousWindow)
        try waitUntil("app on window 0") { try self.inner("#{window_index}") == "0" }
        let command = try inner("#{pane_current_command}")
        try waitUntil("title for window 0 sent") { try self.outerTitle() == command }
        let title = try outerTitle()
        XCTAssertEqual(displayTitle(fromTmuxTitle: title), command)
        XCTAssertNil(learningPause(forTitle: title))

        try sh("tmux -L outer send-keys -t outer -l " + shellQuoted(#"printf '\033[?1049h'; cat -v"#))
        try sh("tmux -L outer send-keys -t outer Enter")
        try waitUntil("full-screen title sent") { try self.outerTitle() == "cat (full screen)" }
        XCTAssertEqual(learningPause(forTitle: try outerTitle()), .fullScreen(command: "cat"))
    }

    /// The title the inner tmux last set on the outer terminal.
    private func outerTitle() throws -> String {
        try sh("tmux -L outer display -p -t outer '#{pane_title}'")
    }

    // MARK: - Light mode per client

    /// Two clients on one session, the app's and a desktop's, and a status line that is
    /// light for clients in `@semicolyn_light`: the app's launch records its own client, its
    /// update turns only its own status line light, and back, with no reconnect.
    func testLightModeChangesOnlyTheAppsStatusLine() throws {
        let token = "ab12cd34"
        try sh("tmux -f /dev/null new-session -d -s semicolyn")
        try sh("tmux set -g status-left " + shellQuoted(
            "#{?#{m:*|#{client_pid}|*,#{@semicolyn_light}},LIGHTBAR,DARKBAR}"))
        try launchInner(launch: plainTmuxLaunchCommand(sessionName: "semicolyn", clientToken: token))
        try sh("tmux -L outer new-session -d -s desk -x 100 -y 30 " + shellQuoted("env -u TMUX tmux attach -t =semicolyn"))
        try waitUntil("desktop client attached") {
            try self.sh("tmux list-clients -F '#{session_name}'") == "semicolyn\nsemicolyn"
        }
        try waitUntil("both start dark") { try self.bars() == ["DARKBAR", "DARKBAR"] }

        XCTAssertEqual(tmuxLightModeUpdate(try clients(token), isLight: false), .unchanged)
        try control([try lightModeCommand(token, isLight: true)])
        try waitUntil("only the app is light") { try self.bars() == ["LIGHTBAR", "DARKBAR"] }
        XCTAssertEqual(tmuxLightModeUpdate(try clients(token), isLight: true), .unchanged)

        try control([try lightModeCommand(token, isLight: false)])
        try waitUntil("the app is dark again") { try self.bars() == ["DARKBAR", "DARKBAR"] }
        XCTAssertEqual(try sh("tmux show -gv @semicolyn_light"), "")
    }

    /// Two devices that both read the clients before either one writes: neither loses the
    /// other's change, turning light or dark.
    func testUpdatesFromTwoDevicesAtOnceKeepBoth() throws {
        let (phone, pad) = ("ab12cd34", "zz99yy88")
        try launchInner(launch: plainTmuxLaunchCommand(sessionName: "semicolyn", clientToken: phone))
        try launchSecond(token: pad)
        try waitUntil("both recorded") {
            try self.clients(phone).own.count == 1 && self.clients(pad).own.count == 1
        }
        let phonePID = try XCTUnwrap(try clients(phone).own.first).pid
        let padPID = try XCTUnwrap(try clients(pad).own.first).pid
        XCTAssertNotEqual(phonePID, padPID)

        let light = try [phone, pad].map { try self.lightModeCommand($0, isLight: true) }
        for command in light { try control([command]) }
        XCTAssertEqual(try sh("tmux show -gv @semicolyn_light"), "|\(phonePID)||\(padPID)|")

        let dark = try [phone, pad].map { try self.lightModeCommand($0, isLight: false) }
        try control([dark[0]])
        XCTAssertEqual(try sh("tmux show -gv @semicolyn_light"), "|\(padPID)|")
        try control([dark[1]])
        XCTAssertEqual(try sh("tmux show -gv @semicolyn_light"), "")
    }

    /// The app has the same session open twice: both clients follow the theme, and once the
    /// second is gone the first is still known and its leftover entry is dropped.
    func testFirstClientIsStillKnownAfterASecondFromTheSameDeviceEnds() throws {
        let token = "ab12cd34"
        try launchInner(launch: plainTmuxLaunchCommand(sessionName: "semicolyn", clientToken: token))
        try waitUntil("first recorded") { try self.clients(token).own.count == 1 }
        let first = try clients(token).own
        try launchSecond(token: token)
        try waitUntil("second recorded") { try self.clients(token).own.count == 2 }
        try control([try lightModeCommand(token, isLight: true)])
        XCTAssertEqual(tmuxLightModeUpdate(try clients(token), isLight: true), .unchanged)

        try sh("tmux -L outer kill-session -t second")
        try waitUntil("only the first is left") { try self.clients(token).own == first }
        try control([try lightModeCommand(token, isLight: true)])
        XCTAssertEqual(try sh("tmux show -gv @semicolyn_light"), "|\(first[0].pid)|")
    }

    /// A second client attaches after the light list was already right for the first. The app
    /// syncs again on a tmux title, so by then the new client must be recorded, and the
    /// update must add it.
    func testTmuxTitleComesAfterANewClientIsRecorded() throws {
        let token = "ab12cd34"
        try launchInner(launch: plainTmuxLaunchCommand(sessionName: "semicolyn", clientToken: token))
        try waitUntil("first recorded") { try self.clients(token).own.count == 1 }
        try control([try lightModeCommand(token, isLight: true)])
        XCTAssertEqual(tmuxLightModeUpdate(try clients(token), isLight: true), .unchanged)

        try launchSecond(token: token)
        let title = try inner("#{pane_current_command}")
        try waitUntil("tmux title on the second terminal") {
            try self.sh("tmux -L outer display -p -t second '#{pane_title}'") == title
        }
        let both = try clients(token)
        XCTAssertEqual(both.own.count, 2)
        try control([try lightModeCommand(token, isLight: true)])
        let light = try sh("tmux show -gv @semicolyn_light")
        XCTAssertEqual(light, both.own.map(\.pid).sorted().map { "|\($0)|" }.joined())
    }

    /// Another app client on the session, in its own outer terminal.
    private func launchSecond(token: String) throws {
        let launch = plainTmuxLaunchCommand(sessionName: session, clientToken: token)
        try sh("tmux -L outer new-session -d -s second -x 100 -y 30 " + shellQuoted("env -u TMUX " + launch))
    }

    /// The direct launch creates the session and records its client too, and the redraw
    /// command built from that client's name is one tmux accepts.
    func testDirectLaunchRecordsTheClientAndItCanBeRedrawn() throws {
        let token = "zz99yy88"
        try launchInner(launch: plainTmuxDirectLaunchCommand(sessionName: "semicolyn", nonce: "Xy7Qk2Ma", clientToken: token))
        try waitUntil("client recorded") { try self.clients(token).own.count == 1 }
        let own = try XCTUnwrap(try clients(token).own.first)
        XCTAssertEqual(try sh("tmux list-clients -F '#{client_pid} #{client_name}'"), "\(own.pid) \(own.name)")
        let out = try control([try XCTUnwrap(tmuxRedrawCommand(clientName: own.name))])
        XCTAssertFalse(out.contains("%error"), out)
    }

    /// The server's clients, asked through a real control client as the app does.
    private func clients(_ token: String) throws -> TmuxClients {
        let out = try control([try XCTUnwrap(tmuxClientListQuery(token: token))])
        return parseTmuxClients(out.split(separator: "\n").map(String.init), session: session)
    }

    private func lightModeCommand(_ token: String, isLight: Bool) throws -> String {
        guard case .send(let command) = tmuxLightModeUpdate(try clients(token), isLight: isLight) else {
            XCTFail("no update for isLight=\(isLight)")
            return "display-message -p none"
        }
        return command
    }

    /// What the app's and the desktop's status lines show.
    private func bars() throws -> [String] {
        try ["outer", "desk"].map { name in
            let screen = try self.sh("tmux -L outer capture-pane -p -t " + name)
            return ["LIGHTBAR", "DARKBAR"].filter(screen.contains).joined(separator: "+")
        }
    }

    // MARK: - Direct launch (mosh-server session command)

    /// The direct variant (run as mosh-server's command, no interactive shell) attaches
    /// straight to the session too, installs nothing on the server, and the control
    /// commands work.
    func testDirectLaunchAttachesAndInstallsNothing() throws {
        try launchInner(launch: plainTmuxDirectLaunchCommand(sessionName: "semicolyn", nonce: "Xy7Qk2Ma"))
        try assertAttached(to: "semicolyn")
        XCTAssertEqual(try sh("tmux show -t =semicolyn: -v set-titles"), "on")
        XCTAssertFalse(try sh("tmux show -s user-keys").contains("~"))
        XCTAssertFalse(try sh("tmux list-keys -T root").contains("User9"))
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

    /// Detaching leaves the user at their login shell (the Mosh session would live on)
    /// and the session, the only one, survives with its windows. The in-band variant
    /// ends with its tmux client, so its pane would end; here the outer pane stays alive
    /// running the fallback shell.
    func testDirectDetachRunsLoginShellAndKeepsSession() throws {
        try sh(#"tmux -f /dev/null new-session -d -s semicolyn \; neww"#)   // pane shell != fake shell
        let fake = try writeFakeShell(name: "fakeshell",
                                      body: #"printf '%s\n' "$*" > "\#(dir)/fallback-ran"; exec cat"#)
        try launchInner(envAssignments: "SHELL=" + fake + " ",
                        launch: plainTmuxDirectLaunchCommand(sessionName: "semicolyn", nonce: "Xy7Qk2Ma"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir + "/fallback-ran"))
        try sh("tmux detach-client -s =semicolyn")
        try waitUntil("fallback shell ran after detach") {
            FileManager.default.fileExists(atPath: self.dir + "/fallback-ran")
        }
        XCTAssertEqual(try sh("cat " + dir + "/fallback-ran"), "-l")
        XCTAssertEqual(try sh("tmux -L outer display-message -p -t outer '#{pane_current_command}'"), "cat")
        XCTAssertEqual(try sh("tmux list-sessions -F '#{session_name} #{session_windows}'"), "semicolyn 2")
        // The end marker reached the terminal, before the login shell.
        XCTAssertTrue(try sh("tmux -L outer capture-pane -p -t outer").contains(plainTmuxEndedMarker))
    }

    /// Killing the session (its client exits) also lands in the login shell.
    func testDirectSessionKilledRunsLoginShell() throws {
        try sh("tmux -f /dev/null new-session -d -s semicolyn")
        let fake = try writeFakeShell(name: "fakeshell",
                                      body: #"printf '%s\n' "$*" > "\#(dir)/fallback-ran"; exec cat"#)
        try launchInner(envAssignments: "SHELL=" + fake + " ",
                        launch: plainTmuxDirectLaunchCommand(sessionName: "semicolyn", nonce: "Xy7Qk2Ma"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir + "/fallback-ran"))
        try sh("tmux kill-session -t =semicolyn")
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
        try sh("tmux detach-client -s =semicolyn")
        try waitUntil("outer pane exited with the in-band launch") {
            try self.sh("tmux -L outer has-session -t outer 2>/dev/null && echo up") == ""
        }
    }

    /// Under Mosh the client holds the alternate screen, so the end of tmux is visible to
    /// the app only through `plainTmuxEndedMarker`: printed once the app's client is gone,
    /// and never while it is attached (the launch text itself does not contain it). The
    /// session outlives the client.
    func testInBandPrintsTheEndMarkerOnlyAfterDetach() throws {
        try launchInner()
        try sh("tmux -L outer set -t outer remain-on-exit on")
        try assertAttached(to: "semicolyn")
        XCTAssertFalse(try sh("tmux -L outer capture-pane -p -t outer").contains(plainTmuxEndedMarker))
        try sh("tmux detach-client -s =semicolyn")
        try waitUntil("in-band launch finished") {
            try self.sh("tmux -L outer display -p -t outer '#{pane_dead}'") == "1"
        }
        XCTAssertTrue(try sh("tmux -L outer capture-pane -p -t outer").contains(plainTmuxEndedMarker))
        XCTAssertEqual(try sh("tmux has-session -t =semicolyn 2>&1 && echo alive"), "alive")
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
    /// wait until it is attached.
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

    /// The session the app's launch attaches to and every control command targets.
    private let session = "semicolyn"

    /// The one client (the app) is attached to `name` itself: no session of its own, no
    /// session group, and `name` is the only session unless the test made others.
    private func assertAttached(to name: String,
                                file: StaticString = #filePath, line: UInt = #line) throws {
        XCTAssertEqual(try sh("tmux list-clients -F '#{session_name}'"), name, file: file, line: line)
        XCTAssertEqual(try sh("tmux display -p -t =" + name + ": '#{session_grouped}'"), "0", file: file, line: line)
        XCTAssertFalse(try sh("tmux list-sessions -F '#{session_name}'").contains("-mobile-"), file: file, line: line)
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

    /// Send `action`'s exact control command, `times` times, through a real `tmux -C`
    /// client attached to the session with the app's flags (as the app's control
    /// connection is), aimed at that session.
    private func send(_ action: TmuxAction, times: Int = 1) throws {
        let command = try XCTUnwrap(action.controlCommand(session: session))
        try control(Array(repeating: command, count: times))
    }

    /// Run `commands` through a one-shot control client on the session (it exits at end
    /// of input, after running them) and return its raw output.
    @discardableResult
    private func control(_ commands: [String]) throws -> String {
        let input = commands.map(shellQuoted).joined(separator: " ")
        return try sh("printf '%s\\n' " + input + " | tmux -C attach -f no-output,ignore-size -t =semicolyn")
    }

    /// Print 300 lines into the inner pane's shell so it has history to scroll.
    private func fillHistory() throws {
        try sh("tmux -L outer send-keys -t outer -l 'seq 1 300'")
        try sh("tmux -L outer send-keys -t outer Enter")
        try waitUntil("history filled") { try self.inner("#{history_size}") != "0" }
    }

    /// Expand a tmux format against the session's current window and active pane.
    private func inner(_ format: String) throws -> String {
        try sh("tmux display-message -p -t =" + session + ": " + shellQuoted(format))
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
