// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import SemicolynKit

/// Pure checks for the light-client options. The real-tmux behavior is covered by
/// `TmuxGestureBindingsIntegrationTests`.
final class TmuxLightModeTests: XCTestCase {
    private let token = "ab12cd34"

    private func clients(own: [Int] = [20], live: Set<Int> = [10, 20], light: String) -> TmuxClients {
        TmuxClients(own: own.map { .init(pid: $0, name: "/dev/pts/2") }, live: live, lightOption: light)
    }

    // MARK: token

    func testTokenValidation() {
        XCTAssertTrue(isValidTmuxClientToken("ab12cd34"))
        for bad in ["", "ab12cd3", "ab12cd345", "AB12cd34", "ab12 d34", "ab12'd34", "ab12cd3é", "ab;2cd34"] {
            XCTAssertFalse(isValidTmuxClientToken(bad), bad)
            XCTAssertNil(tmuxClientOption(token: bad), bad)
            XCTAssertNil(tmuxClientListQuery(token: bad), bad)
        }
        XCTAssertEqual(tmuxClientOption(token: token), "@semicolyn_client_ab12cd34")
    }
    func testMadeTokensAreValidAndDiffer() {
        let made = (0..<20).map { _ in makeTmuxClientToken() }
        XCTAssertTrue(made.allSatisfy(isValidTmuxClientToken))
        XCTAssertEqual(Set(made).count, 20)
    }

    // MARK: launch

    func testLaunchRecordsTheClientOnTheSessionOnlyWithAValidToken() {
        let set = ##" \; set -F -t =$S: @semicolyn_client_ab12cd34 "#{=-40:@semicolyn_client_ab12cd34}|#{client_pid}|";printf $F END"##
        for (plain, marked, bad) in [
            (plainTmuxLaunchCommand(sessionName: "work"),
             plainTmuxLaunchCommand(sessionName: "work", clientToken: token),
             plainTmuxLaunchCommand(sessionName: "work", clientToken: "x'; rm")),
            (plainTmuxDirectLaunchCommand(sessionName: "work", nonce: "Xy7"),
             plainTmuxDirectLaunchCommand(sessionName: "work", nonce: "Xy7", clientToken: token),
             plainTmuxDirectLaunchCommand(sessionName: "work", nonce: "Xy7", clientToken: "x'; rm")),
        ] {
            XCTAssertEqual(marked, plain.replacingOccurrences(of: ";printf $F END", with: set))
            XCTAssertNotEqual(marked, plain)
            XCTAssertEqual(bad, plain)
            XCTAssertEqual(marked.filter { $0 == "'" }.count, 2)
        }
        let longest = String(repeating: "n", count: maxTmuxSessionNameLength)
        XCTAssertLessThanOrEqual(plainTmuxLaunchCommand(sessionName: longest, clientToken: token).utf8.count,
                                 maxTypedTmuxLaunchBytes)
    }

    // MARK: parse

    func testQueryExact() {
        XCTAssertEqual(tmuxClientListQuery(token: token),
                       ##"list-clients -F "#{client_pid};#{client_name};#{@semicolyn_client_ab12cd34};#{@semicolyn_light};#{session_name}""##)
    }
    func testParseFindsOwnClientsOnTheSessionOnly() {
        let c = parseTmuxClients(["10;/dev/pts/1;|20||99||50|;|10|;work",
                                  "20;/dev/pts/2;|20||99||50|;|10|;work",
                                  "50;/dev/pts/5;|20||99||50|;|10|;work",
                                  "30;/dev/pts/3;|30|;|10|;other",
                                  "40;/dev/pts/4;;|10|;odd;name"], session: "work")
        XCTAssertEqual(c, TmuxClients(own: [.init(pid: 20, name: "/dev/pts/2"), .init(pid: 50, name: "/dev/pts/5")],
                                      live: [10, 20, 30, 40, 50], lightOption: "|10|"))
    }
    func testParseOwnClientGoneOrUnrecorded() {
        for (line, why) in [("10;/dev/pts/1;|99|;;work", "recorded pid is gone"),
                            ("10;/dev/pts/1;;;work", "never recorded"),
                            ("10;/dev/pts/1;|10|;;work2", "exact session name only"),
                            ("10;/dev/pts/1;|110||101|;;work", "whole pid only"),
                            ("10;/dev/pts/1;10||99|;;work", "first entry cut in half")] {
            let c = parseTmuxClients([line], session: "work")
            XCTAssertEqual(c.own, [], why)
            XCTAssertEqual(c.live, [10], why)
        }
    }
    func testParseSkipsMalformedLines() {
        let c = parseTmuxClients(["", "x", "0;/a;;;work", "-1;/a;;;work", "12345678901;/a;;;work", "7;/a;;work"],
                                 session: "work")
        XCTAssertEqual(c, TmuxClients(own: [], live: [], lightOption: ""))
    }

    // MARK: update

    /// The update that takes `removed` out of the list and then adds `added`.
    private func edit(_ removed: String, _ added: String) -> TmuxLightModeUpdate {
        .send(command: "set-option -gF @semicolyn_light \"#{s/[|](\(removed))[|]//:@semicolyn_light}\(added)\"")
    }

    func testTurningLightAndDark() {
        XCTAssertEqual(tmuxLightModeUpdate(clients(light: ""), isLight: true), edit("20", "|20|"))
        XCTAssertEqual(tmuxLightModeUpdate(clients(light: "|20|"), isLight: false), edit("20", ""))
    }
    func testAlreadyRightSendsNothing() {
        XCTAssertEqual(tmuxLightModeUpdate(clients(light: "|10|"), isLight: false), .unchanged)
        XCTAssertEqual(tmuxLightModeUpdate(clients(light: "|10||20|"), isLight: true), .unchanged)
    }
    /// Another device's entry (10) is never named, so the command cannot undo its changes.
    func testNamesOnlyOwnAndGoneClients() {
        XCTAssertEqual(tmuxLightModeUpdate(clients(light: "|10||99|"), isLight: true), edit("20|99", "|20|"))
        XCTAssertEqual(tmuxLightModeUpdate(clients(light: "|10||20|"), isLight: false), edit("20", ""))
        XCTAssertEqual(tmuxLightModeUpdate(clients(light: "|99|"), isLight: false), edit("20|99", ""))
    }
    func testBothClientsOfOneDeviceChangeTogether() {
        let two = { (light: String) in self.clients(own: [30, 20], live: [10, 20, 30], light: light) }
        XCTAssertEqual(tmuxLightModeUpdate(two("|10||20|"), isLight: true), edit("20|30", "|20||30|"))
        XCTAssertEqual(tmuxLightModeUpdate(two("|10||20|"), isLight: false), edit("20|30", ""))
        XCTAssertEqual(tmuxLightModeUpdate(two("|30||20|"), isLight: true), .unchanged)
    }
    func testUnknownClientAsksAgain() {
        XCTAssertEqual(tmuxLightModeUpdate(clients(own: [], light: "|99|"), isLight: true), .clientUnknown)
    }
    /// The option is server text: nothing but digits from it reaches a command.
    func testHostileOptionValueIsNotEchoed() {
        XCTAssertEqual(tmuxLightModeUpdate(clients(light: "|10\" ; kill-server|10|99|"), isLight: true),
                       edit("20|99", "|20|"))
    }

    // MARK: redraw

    func testRedrawCommandRefusesUnsafeNames() {
        XCTAssertEqual(tmuxRedrawCommand(clientName: "/dev/pts/12"), "refresh-client -t /dev/pts/12")
        for bad in ["", "client-123", "/dev/pts/1 ; kill-server", "/dev/\"x", "/dev/#{x}"] {
            XCTAssertNil(tmuxRedrawCommand(clientName: bad), bad)
        }
    }

    // MARK: theme

    func testEveryThemeKnowsWhetherItIsLight() {
        for descriptor in Theme.catalog {
            XCTAssertTrue(descriptor.light.terminalIsLight, descriptor.displayName)
            XCTAssertFalse(descriptor.dark.terminalIsLight, descriptor.displayName)
        }
    }
}
