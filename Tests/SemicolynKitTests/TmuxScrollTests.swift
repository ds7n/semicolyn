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

    private let up = TmuxAction.scrollUp.controlCommand(session: "s-mobile-1")!
    private let down = TmuxAction.scrollDown.controlCommand(session: "s-mobile-1")!

    func testZeroLinesSendsNothing() {
        XCTAssertEqual(tmuxScrollCommands(lines: 0, session: "s-mobile-1"), [])
    }

    /// Positive = finger down = older history = scroll-up.
    func testOneLineOlderIsOneScrollUp() {
        XCTAssertEqual(tmuxScrollCommands(lines: 1, session: "s-mobile-1"), [up])
    }

    func testOneLineNewerIsOneScrollDown() {
        XCTAssertEqual(tmuxScrollCommands(lines: -1, session: "s-mobile-1"), [down])
    }

    func testTwoLinesAreTwoCommands() {
        XCTAssertEqual(tmuxScrollCommands(lines: 2, session: "s-mobile-1"), [up, up])
        XCTAssertEqual(tmuxScrollCommands(lines: -2, session: "s-mobile-1"), [down, down])
    }

    /// Same feel as the old binding path: at most two five-line steps per gesture step.
    func testThreeOrMoreLinesCapAtTwo() {
        XCTAssertEqual(tmuxScrollCommands(lines: 3, session: "s-mobile-1"), [up, up])
        XCTAssertEqual(tmuxScrollCommands(lines: -40, session: "s-mobile-1"), [down, down])
        XCTAssertEqual(tmuxScrollCommands(lines: .max, session: "s-mobile-1"), [up, up])
        XCTAssertEqual(tmuxScrollCommands(lines: .min, session: "s-mobile-1"), [down, down])
    }

    /// A session name `controlCommand` refuses sends nothing (it used to trap), in both
    /// directions; the longest app session name (29-character base + 16-character id)
    /// still scrolls.
    func testRefusedSessionSendsNothingAndLongestAppSessionScrolls() throws {
        let idTooLong = String(repeating: "b", count: 29) + "-mobile-" + String(repeating: "9", count: 17)
        for bad in ["", "s mobile", "s;kill-server", " s-mobile-1", idTooLong] {
            XCTAssertEqual(tmuxScrollCommands(lines: 1, session: bad), [], bad)
            XCTAssertEqual(tmuxScrollCommands(lines: -1, session: bad), [], bad)
        }
        let longest = String(repeating: "b", count: 29) + "-mobile-" + String(repeating: "9", count: 16)
        let command = try XCTUnwrap(TmuxAction.scrollDown.controlCommand(session: longest))
        XCTAssertEqual(command, ##"if-shell -F -t =\##(longest): "#{pane_in_mode}" "send-keys -X -N 5 -t =\##(longest): scroll-down""##)
        XCTAssertEqual(tmuxScrollCommands(lines: -2, session: longest), [command, command])
    }
}
