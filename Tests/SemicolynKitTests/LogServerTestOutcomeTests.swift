// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only

import XCTest
@testable import SemicolynKit

final class LogServerTestOutcomeTests: XCTestCase {
    func testOnlyConnectedIsSuccess() {
        XCTAssertTrue(LogServerTestOutcome.connected.isSuccess)
        for failure in [LogServerTestOutcome.timedOut, .hostNotFound, .refused,
                        .unreachable, .tlsFailed, .failed] {
            XCTAssertFalse(failure.isSuccess, "\(failure)")
        }
    }

    func testEachFailureNamesItsOwnReason() {
        XCTAssertEqual(LogServerTestOutcome.connected.text, "Connected")
        XCTAssertEqual(LogServerTestOutcome.refused.text,
                       "Failed: the server refused the connection. Check the port.")
        XCTAssertEqual(LogServerTestOutcome.hostNotFound.text,
                       "Failed: couldn't find that host. Check the spelling, or for a .local name that Local Network is allowed.")
        XCTAssertEqual(LogServerTestOutcome.tlsFailed.text,
                       "Failed: secure connection didn't start. Check the server uses TLS, or whether its certificate changed (Forget Certificate).")
        let failures: [LogServerTestOutcome] = [.timedOut, .hostNotFound, .refused,
                                                .unreachable, .tlsFailed, .failed]
        XCTAssertEqual(Set(failures.map(\.text)).count, failures.count)
        XCTAssertTrue(failures.allSatisfy { $0.text.hasPrefix("Failed: ") })
    }
}
