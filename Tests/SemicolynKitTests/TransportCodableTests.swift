// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import SemicolynKit

final class TransportCodableTests: XCTestCase {
    func testRawValues() {
        XCTAssertEqual(Transport.ssh.rawValue, "ssh")
        XCTAssertEqual(Transport.mosh.rawValue, "mosh")
    }

    func testAllCases() {
        XCTAssertEqual(Transport.allCases, [.ssh, .mosh])
    }

    func testRoundTrips() throws {
        for t in Transport.allCases {
            let data = try JSONEncoder().encode(t)
            XCTAssertEqual(try JSONDecoder().decode(Transport.self, from: data), t)
        }
    }

    func testDisplayNames() {
        XCTAssertEqual(Transport.ssh.displayName, "SSH")
        XCTAssertEqual(Transport.mosh.displayName, "Mosh")
    }

    // M-20: exact summaries. Gesture tmux runs on every transport, so none of them
    // may claim (or deny) "panes" any more.
    func testSummariesExactText() {
        XCTAssertEqual(Transport.ssh.summary, "Works with any server. Drops when your network changes.")
        XCTAssertEqual(Transport.mosh.summary,
                       "Stays connected when your network changes or the phone sleeps. Needs mosh-server and open UDP ports.")
        for t in Transport.allCases {
            XCTAssertFalse(t.summary.contains("panes"), "\(t) summary still mentions panes")
        }
    }

    // A Host encoded BEFORE the transport field existed (no "transport" key) must
    // decode with transport == .inherit, not throw keyNotFound.
    func testHostWithoutTransportKeyDecodesAsInherit() throws {
        // Encode a current Host, then strip the transport key to simulate a legacy blob.
        let h = Host(id: UUID(), label: "legacy", hostName: "h.example")
        var dict = try JSONSerialization.jsonObject(
            with: try JSONEncoder().encode(h)) as! [String: Any]
        dict.removeValue(forKey: "transport")
        let legacyData = try JSONSerialization.data(withJSONObject: dict)
        let back = try JSONDecoder().decode(Host.self, from: legacyData)
        XCTAssertEqual(back.transport, .inherit)
        XCTAssertEqual(back.hostName, "h.example")
    }

    func testDefaultsWithoutTransportKeyDecodesAsInherit() throws {
        let d = Defaults()
        var dict = try JSONSerialization.jsonObject(
            with: try JSONEncoder().encode(d)) as! [String: Any]
        dict.removeValue(forKey: "transport")
        let legacyData = try JSONSerialization.data(withJSONObject: dict)
        let back = try JSONDecoder().decode(Defaults.self, from: legacyData)
        XCTAssertEqual(back.transport, .inherit)
    }

    // A Host with an explicit transport round-trips.
    func testHostTransportRoundTrips() throws {
        var h = Host(id: UUID(), label: "mosh-host", hostName: "h")
        h.transport = .explicit(.mosh)
        let back = try JSONDecoder().decode(Host.self, from: JSONEncoder().encode(h))
        XCTAssertEqual(back.transport, .explicit(.mosh))
    }

    // Eternal Terminal was removed (2026-12). A stored "et" (every ET host also ran
    // sshd, since ET bootstrapped over SSH) and any other unknown value decode as SSH
    // instead of throwing, so saved hosts and Defaults keep loading.
    func testLegacyETDecodesAsSSH() throws {
        XCTAssertEqual(try JSONDecoder().decode(Transport.self, from: Data(#""et""#.utf8)), .ssh)
    }

    func testUnknownValueDecodesAsSSH() throws {
        XCTAssertEqual(try JSONDecoder().decode(Transport.self, from: Data(#""telnet""#.utf8)), .ssh)
        XCTAssertEqual(try JSONDecoder().decode(Transport.self, from: Data(#""""#.utf8)), .ssh)
    }

    func testKnownValuesDecodeExactly() throws {
        XCTAssertEqual(try JSONDecoder().decode(Transport.self, from: Data(#""mosh""#.utf8)), .mosh)
        XCTAssertEqual(try JSONDecoder().decode(Transport.self, from: Data(#""ssh""#.utf8)), .ssh)
    }

    func testNonStringStillThrows() {
        XCTAssertThrowsError(try JSONDecoder().decode(Transport.self, from: Data("7".utf8))) { error in
            guard case DecodingError.typeMismatch = error else {
                return XCTFail("expected typeMismatch, got \(error)")
            }
        }
    }

    func testHostSavedAsETLoadsAsExplicitSSH() throws {
        // Encode a Mosh host, then swap the stored value for the legacy "et".
        var h = Host(id: UUID(), label: "et-host", hostName: "h.example")
        h.transport = .explicit(.mosh)
        let json = String(decoding: try JSONEncoder().encode(h), as: UTF8.self)
        let stored = #"{"_0":"mosh"}"#
        XCTAssertTrue(json.contains(stored))
        let legacy = Data(json.replacingOccurrences(of: stored, with: #"{"_0":"et"}"#).utf8)
        let back = try JSONDecoder().decode(Host.self, from: legacy)
        XCTAssertEqual(back.transport, .explicit(.ssh))
        XCTAssertEqual(back.hostName, "h.example")
    }
}
