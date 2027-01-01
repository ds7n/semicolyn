// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import SemicolynKit

/// Pure checks for the light-client options. The real-tmux behavior is covered by
/// `TmuxGestureBindingsIntegrationTests`.
final class TmuxLightModeTests: XCTestCase {
    private let token = "ab12cd34"

    private func clients(own: Int? = 20, live: Set<Int> = [10, 20], light: String) -> TmuxClients {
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
        let set = ##" \; set -F -t =$S: @semicolyn_client_ab12cd34 "#{client_pid}";printf $F END"##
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
    func testParseFindsOwnClientOnTheSessionOnly() {
        let c = parseTmuxClients(["10;/dev/pts/1;20;|10|;work",
                                  "20;/dev/pts/2;20;|10|;work",
                                  "30;/dev/pts/3;30;|10|;other",
                                  "40;/dev/pts/4;;|10|;odd;name"], session: "work")
        XCTAssertEqual(c, TmuxClients(own: .init(pid: 20, name: "/dev/pts/2"), live: [10, 20, 30, 40], lightOption: "|10|"))
    }
    func testParseOwnClientGoneOrUnrecorded() {
        XCTAssertNil(parseTmuxClients(["10;/dev/pts/1;99;;work"], session: "work").own)   // recorded pid is gone
        XCTAssertNil(parseTmuxClients(["10;/dev/pts/1;;;work"], session: "work").own)     // never recorded
        XCTAssertNil(parseTmuxClients(["10;/dev/pts/1;10;;work2"], session: "work").own)  // exact name only
    }
    func testParseSkipsMalformedLines() {
        let c = parseTmuxClients(["", "x", "0;/a;;;work", "-1;/a;;;work", "12345678901;/a;;;work", "7;/a;;work"],
                                 session: "work")
        XCTAssertEqual(c, TmuxClients(own: nil, live: [], lightOption: ""))
    }

    // MARK: update

    func testTurningLightAndDark() {
        XCTAssertEqual(tmuxLightModeUpdate(clients(light: ""), isLight: true),
                       .send(command: #"set-option -g @semicolyn_light "|20|""#))
        XCTAssertEqual(tmuxLightModeUpdate(clients(light: "|20|"), isLight: false),
                       .send(command: #"set-option -g @semicolyn_light """#))
    }
    func testAlreadyRightSendsNothing() {
        XCTAssertEqual(tmuxLightModeUpdate(clients(light: ""), isLight: false), .unchanged)
        XCTAssertEqual(tmuxLightModeUpdate(clients(light: "|20|"), isLight: true), .unchanged)
    }
    func testKeepsOtherLiveDevicesAndDropsGoneOnes() {
        XCTAssertEqual(tmuxLightModeUpdate(clients(light: "|10|99|"), isLight: true),
                       .send(command: #"set-option -g @semicolyn_light "|10|20|""#))
        XCTAssertEqual(tmuxLightModeUpdate(clients(light: "|10|20|"), isLight: false),
                       .send(command: #"set-option -g @semicolyn_light "|10|""#))
        XCTAssertEqual(tmuxLightModeUpdate(clients(light: "|99|"), isLight: false),
                       .send(command: #"set-option -g @semicolyn_light """#))
    }
    func testUnknownClientAsksAgain() {
        XCTAssertEqual(tmuxLightModeUpdate(clients(own: nil, light: "|99|"), isLight: true), .clientUnknown)
    }
    /// The option is server text: nothing but digits from it reaches a command.
    func testHostileOptionValueIsNotEchoed() {
        XCTAssertEqual(tmuxLightModeUpdate(clients(light: "|10\" ; kill-server|10|"), isLight: true),
                       .send(command: #"set-option -g @semicolyn_light "|10|20|""#))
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
