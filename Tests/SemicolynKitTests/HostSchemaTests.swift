// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import SemicolynKit

final class HostSchemaTests: XCTestCase {
    func testFullyPopulatedHostRoundTripsThroughJSON() throws {
        let id = UUID()
        let host = Host(
            id: id, label: "prod", hostName: "db.internal",
            user: .explicit("deploy"), port: .explicit(2222),
            identities: .explicit([UUID()]),
            proxyJump: .explicit([.inline(hostName: "jump", port: 22, user: "j", identities: nil)]),
            passwordRef: .explicit(UUID()),
            localForwards: .explicit([LocalForward(bindAddress: nil, bindPort: 8080, hostAddress: "x", hostPort: 5432)]),
            remoteForwards: .inherit,
            dynamicForwards: .explicit([DynamicForward(bindAddress: nil, bindPort: 1080)]),
            serverAliveInterval: .explicit(15), serverAliveCountMax: .explicit(2),
            compression: .explicit(true),
            strictHostKeyChecking: .explicit(.acceptNew),
            preferredAuthentications: .explicit([.publicKey, .password]),
            mosh: .explicit(MoshConfig(enabled: true, serverPath: "/usr/bin/mosh-server",
                                       udpPortRange: [60000, 61000], predictionMode: .adaptive)),
            semicolyn: .explicit(SemicolynConfig(predictor: PredictorConfig(incognito: true),
                                         tmux: TmuxConfig(useTmux: false))))
        let data = try JSONEncoder().encode(host)
        let back = try JSONDecoder().decode(Host.self, from: data)
        XCTAssertEqual(back, host)
    }

    func testInheritExplicitNoneAndExplicitValueAreDistinctAfterRoundTrip() throws {
        // .inherit vs .explicit(nil) vs .explicit(value) must survive encoding.
        let h = Host(id: UUID(), label: "l", hostName: "h",
                     user: .inherit, port: .explicit(nil), compression: .explicit(true))
        let back = try JSONDecoder().decode(Host.self, from: JSONEncoder().encode(h))
        XCTAssertEqual(back.user, .inherit)
        XCTAssertEqual(back.port, .explicit(nil))
        XCTAssertEqual(back.compression, .explicit(true))
        XCTAssertNil(back.port.value)        // explicit-none reads as no value
    }

    func testDefaultsCarriesSameOptionalFields() throws {
        let d = Defaults(user: .explicit("root"), compression: .explicit(false),
                         strictHostKeyChecking: .explicit(.yes))
        let back = try JSONDecoder().decode(Defaults.self, from: JSONEncoder().encode(d))
        XCTAssertEqual(back, d)
    }

    func testTmuxConfigSessionNameRoundTrips() {
        let cfg = TmuxConfig(useTmux: true, sessionName: "work")
        let data = try! JSONEncoder().encode(cfg)
        let back = try! JSONDecoder().decode(TmuxConfig.self, from: data)
        XCTAssertEqual(back.sessionName, "work")
        XCTAssertEqual(back.useTmux, true)
    }

    func testTmuxConfigDecodesLegacyRecordWithoutSessionName() {
        // A record written before this field existed must decode with sessionName nil.
        let json = Data(#"{"attemptControlMode":true}"#.utf8)
        let back = try! JSONDecoder().decode(TmuxConfig.self, from: json)
        XCTAssertNil(back.sessionName)
        XCTAssertEqual(back.useTmux, true)
    }

    // MARK: - Removed options (Tailscale, agent forwarding), removed before 1.0

    /// The shape `TailscaleConfig` encoded as before it was removed.
    private struct LegacyTailscaleConfig: Codable, Equatable {
        var required: Bool
        var tailnet: String?
    }

    /// Re-encodes `value` with the removed `tailscale` and `forwardAgent` keys added,
    /// exactly as a pre-removal build wrote them.
    private func withLegacyKeys<T: Encodable>(_ value: T) throws -> Data {
        func fragment<U: Encodable>(_ u: U) throws -> Any {
            try JSONSerialization.jsonObject(with: JSONEncoder().encode(u), options: [.fragmentsAllowed])
        }
        var dict = try XCTUnwrap(fragment(value) as? [String: Any])
        dict["tailscale"] = try fragment(
            Inherited<LegacyTailscaleConfig>.explicit(LegacyTailscaleConfig(required: true, tailnet: "corp.ts.net")))
        dict["forwardAgent"] = try fragment(Inherited<Bool>.explicit(true))
        return try JSONSerialization.data(withJSONObject: dict)
    }

    func testHostSavedWithRemovedOptionsStillDecodes() throws {
        let host = Host(id: UUID(), label: "prod", hostName: "db.internal",
                        user: .explicit("deploy"), port: .explicit(2222),
                        mosh: .explicit(MoshConfig(enabled: true)))
        let legacy = try withLegacyKeys(host)
        XCTAssertTrue(String(decoding: legacy, as: UTF8.self).contains("corp.ts.net"))  // keys really present
        let back = try JSONDecoder().decode(Host.self, from: legacy)
        XCTAssertEqual(back, host)
    }

    func testDefaultsSavedWithRemovedOptionsStillDecodes() throws {
        let d = Defaults(user: .explicit("root"), compression: .explicit(false))
        let back = try JSONDecoder().decode(Defaults.self, from: withLegacyKeys(d))
        XCTAssertEqual(back, d)
    }

    func testRemovedOptionsAreNotWrittenAnyMore() throws {
        let json = String(decoding: try JSONEncoder().encode(Host(id: UUID(), label: "l", hostName: "h")),
                          as: UTF8.self)
        XCTAssertFalse(json.contains("tailscale"))
        XCTAssertFalse(json.contains("forwardAgent"))
    }
}
