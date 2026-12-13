// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import SemicolynKit

final class ResumeCopyTests: XCTestCase {
    func testEveryFailureCauseGivesItsOwnReasonAndNamesTheHost() {
        let causes: [ResumeFailureCause] = [.noStoredSecret, .keyAccessRefused, .cannotResolveHost,
                                            .serverSessionEnded(reason: nil)]
        var messages = Set<String>()
        for cause in causes {
            let card = resumeFailureCard(hostLabel: "prod", cause: cause, hadTmux: false)
            XCTAssertEqual(card.title, "Couldn't resume prod")
            XCTAssertFalse(card.message.isEmpty)
            messages.insert(card.message)
        }
        XCTAssertEqual(messages.count, causes.count, "each cause explains itself differently")
    }

    func testExactReasonText() {
        XCTAssertEqual(resumeFailureCard(hostLabel: "h", cause: .keyAccessRefused, hadTmux: false).message,
                       "Your key wasn't unlocked, so semicolyn didn't reconnect.")
        XCTAssertEqual(resumeFailureCard(hostLabel: "h", cause: .serverSessionEnded(reason: "Network error"),
                                         hadTmux: false).message,
                       "The session on the server is no longer running (Network error).")
        XCTAssertEqual(resumeFailureCard(hostLabel: "h", cause: .serverSessionEnded(reason: "  "),
                                         hadTmux: false).message,
                       "The session on the server is no longer running.")
    }

    func testStartFreshButtonIsHonestAboutTmux() {
        XCTAssertEqual(resumeFailureCard(hostLabel: "h", cause: .noStoredSecret, hadTmux: true).startFreshLabel,
                       "Reconnect to tmux")
        XCTAssertEqual(resumeFailureCard(hostLabel: "h", cause: .noStoredSecret, hadTmux: false).startFreshLabel,
                       "Start New Session")
    }

    func testButtonsUseTitleCase() {
        let card = resumeFailureCard(hostLabel: "h", cause: .noStoredSecret, hadTmux: false)
        XCTAssertEqual([card.retryLabel, card.backLabel], ["Try Again", "Back to Hosts"])
        let prompt = resumePromptCard(hostLabel: "h", hadTmux: false)
        XCTAssertEqual([prompt.reconnectLabel, prompt.notNowLabel], ["Reconnect", "Not Now"])
    }

    func testPromptSaysWhatReconnectingDoes() {
        let plain = resumePromptCard(hostLabel: "dev", hadTmux: false)
        XCTAssertEqual(plain.title, "Reconnect to dev?")
        XCTAssertTrue(plain.message.contains("whatever was running in the old one is gone"))
        let tmux = resumePromptCard(hostLabel: "dev", hadTmux: true)
        XCTAssertEqual(tmux.message, "Your connection closed when the app did. Reconnecting reattaches your tmux session.")
    }
}
