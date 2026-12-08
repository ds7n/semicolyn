// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import SemicolynKit

final class TabLongPressTests: XCTestCase {
    func testInTmuxOpensThePaneMenu() {
        XCTAssertEqual(tabLongPressAction(inTmux: true), .paneMenu)
    }

    func testOutsideTmuxSendsTab() {
        XCTAssertEqual(tabLongPressAction(inTmux: false), .tab)
    }
}
