// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import SemicolynKit

/// The scroll gesture in plain tmux with tmux's `mouse` option off: which route, and the
/// exact commands per step.
final class TmuxScrollTests: XCTestCase {

    // MARK: usesTmuxScrollBinding

    /// The only partition that takes the binding: tmux on screen, no mouse reporting
    /// (tmux `mouse off`), wheel scrolling.
    func testBindingOnlyForTmuxWithMouseOffAndWheel() {
        XCTAssertTrue(usesTmuxScrollBinding(tmuxOnScreen: true, mouseReporting: false, keys: .wheel))
    }

    /// tmux `mouse on` reports the mouse to the terminal: wheel bytes work, keep them.
    func testMouseOnKeepsWheelBytes() {
        XCTAssertFalse(usesTmuxScrollBinding(tmuxOnScreen: true, mouseReporting: true, keys: .wheel))
    }

    /// The user's arrow-key fallback setting is honored as-is.
    func testArrowFallbackKeepsArrows() {
        XCTAssertFalse(usesTmuxScrollBinding(tmuxOnScreen: true, mouseReporting: false, keys: .arrows))
    }

    /// No tmux on screen (raw shell app, detached tmux): never the tmux binding.
    func testNoTmuxNeverUsesBinding() {
        XCTAssertFalse(usesTmuxScrollBinding(tmuxOnScreen: false, mouseReporting: false, keys: .wheel))
        XCTAssertFalse(usesTmuxScrollBinding(tmuxOnScreen: false, mouseReporting: true, keys: .wheel))
    }

    // MARK: tmuxScrollCommands

    private let up = TmuxAction.scrollUp.controlCommand(session: "work")!
    private let down = TmuxAction.scrollDown.controlCommand(session: "work")!

    /// The two step commands, pinned: both aimed at `work`'s current pane.
    func testStepCommandsAreExact() {
        XCTAssertEqual(up, ##"if-shell -F -t =work: "#{?alternate_on,#{pane_in_mode},1}" "copy-mode -e -t =work: ; send-keys -X -N 5 -t =work: scroll-up""##)
        XCTAssertEqual(down, ##"if-shell -F -t =work: "#{pane_in_mode}" "send-keys -X -N 5 -t =work: scroll-down""##)
    }

    func testZeroLinesSendsNothing() {
        XCTAssertEqual(tmuxScrollCommands(lines: 0, session: "work"), [])
    }

    /// Positive = finger down = older history = scroll-up.
    func testOneLineOlderIsOneScrollUp() {
        XCTAssertEqual(tmuxScrollCommands(lines: 1, session: "work"), [up])
    }

    func testOneLineNewerIsOneScrollDown() {
        XCTAssertEqual(tmuxScrollCommands(lines: -1, session: "work"), [down])
    }

    func testTwoLinesAreTwoCommands() {
        XCTAssertEqual(tmuxScrollCommands(lines: 2, session: "work"), [up, up])
        XCTAssertEqual(tmuxScrollCommands(lines: -2, session: "work"), [down, down])
    }

    /// Same feel as the old binding path: at most two five-line steps per gesture step.
    func testThreeOrMoreLinesCapAtTwo() {
        XCTAssertEqual(tmuxScrollCommands(lines: 3, session: "work"), [up, up])
        XCTAssertEqual(tmuxScrollCommands(lines: -40, session: "work"), [down, down])
        XCTAssertEqual(tmuxScrollCommands(lines: .max, session: "work"), [up, up])
        XCTAssertEqual(tmuxScrollCommands(lines: .min, session: "work"), [down, down])
    }

    /// A session name `controlCommand` refuses sends nothing (it used to trap), in both
    /// directions, including one past the 29-character cap; the longest valid name still
    /// scrolls.
    func testRefusedSessionSendsNothingAndLongestSessionScrolls() throws {
        let longest = String(repeating: "b", count: maxTmuxSessionNameLength)
        for bad in ["", "s mobile", "s;kill-server", " work", longest + "b"] {
            XCTAssertEqual(tmuxScrollCommands(lines: 1, session: bad), [], bad)
            XCTAssertEqual(tmuxScrollCommands(lines: -1, session: bad), [], bad)
        }
        let command = try XCTUnwrap(TmuxAction.scrollDown.controlCommand(session: longest))
        XCTAssertEqual(command, ##"if-shell -F -t =\##(longest): "#{pane_in_mode}" "send-keys -X -N 5 -t =\##(longest): scroll-down""##)
        XCTAssertEqual(tmuxScrollCommands(lines: -2, session: longest), [command, command])
    }
}
