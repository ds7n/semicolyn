// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import SemicolynKit

/// TmuxAction's command is what its private binding runs (no -t = active pane).
final class TmuxActionTests: XCTestCase {
    func testEachActionCommand() {
        XCTAssertEqual(TmuxAction.splitHorizontal.command, "splitw -h")
        XCTAssertEqual(TmuxAction.splitVertical.command, "splitw -v")
        XCTAssertEqual(TmuxAction.closePane.command, "killp")
        XCTAssertEqual(TmuxAction.newWindow.command, "neww")
        XCTAssertEqual(TmuxAction.zoom.command, "resizep -Z")
        XCTAssertEqual(TmuxAction.nextWindow.command, "next")
        XCTAssertEqual(TmuxAction.previousWindow.command, "prev")
        XCTAssertEqual(TmuxAction.cyclePane.command, "selectp -t +")
        XCTAssertEqual(TmuxAction.scrollUp.command,
                       ##"if -F "#{?alternate_on,#{pane_in_mode},1}" "copy-mode -e ; send -X -N 5 scroll-up""##)
        XCTAssertEqual(TmuxAction.scrollDown.command,
                       ##"if -F "#{pane_in_mode}" "send -X -N 5 scroll-down""##)
    }

    /// The argv the launch passes to `bind`: plain commands split on spaces; the scroll
    /// commands keep their format and inner command string as ONE argument each.
    func testArguments() {
        XCTAssertEqual(TmuxAction.splitHorizontal.arguments, ["splitw", "-h"])
        XCTAssertEqual(TmuxAction.closePane.arguments, ["killp"])
        XCTAssertEqual(TmuxAction.cyclePane.arguments, ["selectp", "-t", "+"])
        XCTAssertEqual(TmuxAction.scrollUp.arguments,
                       ["if", "-F", "#{?alternate_on,#{pane_in_mode},1}", "copy-mode -e ; send -X -N 5 scroll-up"])
        XCTAssertEqual(TmuxAction.scrollDown.arguments,
                       ["if", "-F", "#{pane_in_mode}", "send -X -N 5 scroll-down"])
    }

    func testTenActions() {
        XCTAssertEqual(TmuxAction.allCases.count, 10)
    }
}
