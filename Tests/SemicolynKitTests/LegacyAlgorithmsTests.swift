// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import SemicolynKit

/// Per-host older-algorithm toggles: model, policy, the Tier 3 notice decision and its
/// words, and the "no common algorithm" next step.
final class LegacyAlgorithmsTests: XCTestCase {
    private func host(_ cfg: SemicolynConfig?) -> SemicolynKit.Host {
        SemicolynKit.Host(id: UUID(), label: "box", hostName: "box.example",
             semicolyn: cfg.map { .explicit($0) } ?? .inherit)
    }

    // MARK: Model

    func testConfigSavedBeforeTheTogglesExistedDecodesWithBothOff() throws {
        let old = #"{"tmux":{"useTmux":false},"osc52":{"allow":true}}"#
        let cfg = try JSONDecoder().decode(SemicolynConfig.self, from: Data(old.utf8))
        XCTAssertNil(cfg.allowLegacyAlgorithms)
        XCTAssertNil(cfg.allowDeprecatedAlgorithms)
        XCTAssertNil(cfg.acknowledgedDeprecatedAlgorithms)
        XCTAssertEqual(cfg.tmux?.useTmux, false)
        XCTAssertEqual(cfg.osc52?.allow, true)
        XCTAssertEqual(resolveAlgorithmPolicy(host: host(cfg)), .modern)
    }

    func testTogglesAndAcknowledgementRoundTrip() throws {
        var cfg = SemicolynConfig()
        cfg.setAllowLegacyAlgorithms(true)
        cfg.setAllowDeprecatedAlgorithms(true)
        cfg.acknowledgeDeprecatedAlgorithms(["ssh-rsa"])
        let back = try JSONDecoder().decode(SemicolynConfig.self, from: JSONEncoder().encode(cfg))
        XCTAssertEqual(back, cfg)
        XCTAssertEqual(back.allowLegacyAlgorithms, true)
        XCTAssertEqual(back.allowDeprecatedAlgorithms, true)
        XCTAssertEqual(back.acknowledgedDeprecatedAlgorithms, ["ssh-rsa"])
    }

    // MARK: Policy (tiers are independent)

    func testPolicyPartitions() {
        XCTAssertEqual(resolveAlgorithmPolicy(host: host(nil)), .modern)
        XCTAssertEqual(resolveAlgorithmPolicy(host: host(SemicolynConfig())), .modern)
        XCTAssertEqual(resolveAlgorithmPolicy(host: host(SemicolynConfig(allowLegacyAlgorithms: true))),
                       AlgorithmPolicy(allowLegacy: true, allowDeprecated: false))
        // Tier 3 does not imply Tier 2.
        XCTAssertEqual(resolveAlgorithmPolicy(host: host(SemicolynConfig(allowDeprecatedAlgorithms: true))),
                       AlgorithmPolicy(allowLegacy: false, allowDeprecated: true))
        XCTAssertEqual(resolveAlgorithmPolicy(host: host(SemicolynConfig(allowLegacyAlgorithms: true,
                                                                        allowDeprecatedAlgorithms: true))),
                       AlgorithmPolicy(allowLegacy: true, allowDeprecated: true))
        XCTAssertEqual(resolveAlgorithmPolicy(host: host(SemicolynConfig(allowLegacyAlgorithms: false,
                                                                        allowDeprecatedAlgorithms: false))),
                       .modern)
    }

    func testPolicyIgnoresConnectionDefaults() {
        // The resolver takes a host only: a shared default can never switch these on.
        let h = host(SemicolynConfig(tmux: TmuxConfig(useTmux: true)))
        XCTAssertEqual(resolveAlgorithmPolicy(host: h), .modern)
    }

    func testTurningTier3OffForgetsTheAcceptedWarning() {
        var cfg = SemicolynConfig()
        cfg.setAllowDeprecatedAlgorithms(true)
        cfg.acknowledgeDeprecatedAlgorithms(["hmac-sha1", "ssh-rsa"])
        cfg.setAllowDeprecatedAlgorithms(false)
        XCTAssertNil(cfg.allowDeprecatedAlgorithms)
        XCTAssertNil(cfg.acknowledgedDeprecatedAlgorithms)
    }

    func testTurningTier2OffKeepsTier3AndItsAcknowledgement() {
        var cfg = SemicolynConfig(allowLegacyAlgorithms: true, allowDeprecatedAlgorithms: true,
                                  acknowledgedDeprecatedAlgorithms: ["ssh-rsa"])
        cfg.setAllowLegacyAlgorithms(false)
        XCTAssertNil(cfg.allowLegacyAlgorithms)
        XCTAssertEqual(cfg.allowDeprecatedAlgorithms, true)
        XCTAssertEqual(cfg.acknowledgedDeprecatedAlgorithms, ["ssh-rsa"])
    }

    func testAcknowledgeMergesSortsAndDedupes() {
        var cfg = SemicolynConfig()
        cfg.acknowledgeDeprecatedAlgorithms(["ssh-rsa", "hmac-sha1"])
        cfg.acknowledgeDeprecatedAlgorithms(["ssh-rsa", "diffie-hellman-group14-sha1"])
        XCTAssertEqual(cfg.acknowledgedDeprecatedAlgorithms,
                       ["diffie-hellman-group14-sha1", "hmac-sha1", "ssh-rsa"])
        var empty = SemicolynConfig()
        empty.acknowledgeDeprecatedAlgorithms([])
        XCTAssertNil(empty.acknowledgedDeprecatedAlgorithms)
    }

    // MARK: Tier 3 notice

    func testNothingNegotiatedMeansNoNotice() {
        XCTAssertEqual(tier3Notice(inUse: [], acknowledged: nil), .none)
        XCTAssertEqual(tier3Notice(inUse: [], acknowledged: ["ssh-rsa"]), .none)
    }

    func testFirstConnectAsksThenShowsBanner() {
        XCTAssertEqual(tier3Notice(inUse: ["ssh-rsa"], acknowledged: nil), .askThenBanner)
        XCTAssertEqual(tier3Notice(inUse: ["ssh-rsa"], acknowledged: []), .askThenBanner)
    }

    func testAcceptedWarningLeavesOnlyTheBanner() {
        XCTAssertEqual(tier3Notice(inUse: ["ssh-rsa", "hmac-sha1"], acknowledged: ["hmac-sha1", "ssh-rsa"]),
                       .banner)
        XCTAssertEqual(tier3Notice(inUse: ["ssh-rsa"], acknowledged: ["hmac-sha1", "ssh-rsa"]), .banner)
    }

    func testAServerNowPickingANewWeakAlgorithmAsksAgain() {
        XCTAssertEqual(tier3Notice(inUse: ["ssh-rsa", "hmac-sha1"], acknowledged: ["ssh-rsa"]),
                       .askThenBanner)
    }

    // MARK: Words

    func testWarningNamesTheHostAndDedupesAlgorithms() {
        let w = tier3Warning(hostLabel: "legacy-box",
                             inUse: ["diffie-hellman-group14-sha1", "diffie-hellman-group-exchange-sha1", "ssh-rsa"])
        XCTAssertEqual(w.title, "Outdated encryption")
        XCTAssertEqual(w.continueLabel, "Continue")
        XCTAssertEqual(w.cancelLabel, "Cancel")
        XCTAssertTrue(w.message.hasPrefix("legacy-box is using outdated, weak algorithms: "), w.message)
        XCTAssertTrue(w.message.contains("SHA-1 key exchange, SHA-1 server key (ssh-rsa)."), w.message)
    }

    func testUnknownWireNameIsShownAsIs() {
        XCTAssertEqual(tier3DisplayName("future-alg"), "future-alg")
        XCTAssertEqual(tier3DisplayName("hmac-sha1"), "SHA-1 integrity check")
    }

    func testBannerIsAmberPersistentAndUndismissable() {
        let b = tier3Banner(inUse: ["hmac-sha1"])
        XCTAssertEqual(b.id, BannerSlot.deprecatedAlgorithms)
        XCTAssertEqual(b.severity, .warning)
        XCTAssertEqual(b.priority, BannerSlot.deprecatedAlgorithmsPriority)
        XCTAssertEqual(b.text, "Outdated encryption in use: SHA-1 integrity check")
        XCTAssertFalse(b.isDismissible)
        XCTAssertNil(b.autoDismissAfter)
        XCTAssertTrue(b.actions.isEmpty)
    }

    func testBannerStaysInTheStackUntilRemovedAndRefusesDismissal() {
        var stack = BannerStack()
        stack.post(tier3Banner(inUse: ["ssh-rsa"]))
        stack.advance(now: 0)
        stack.advance(now: 100_000)
        XCTAssertTrue(stack.contains(id: BannerSlot.deprecatedAlgorithms))
        XCTAssertFalse(stack.dismiss(id: BannerSlot.deprecatedAlgorithms))
        XCTAssertTrue(stack.remove(id: BannerSlot.deprecatedAlgorithms))
    }

    func testBannerPriorityBetweenLinkStatusAndMoshFallback() {
        XCTAssertLessThan(BannerSlot.deprecatedAlgorithmsPriority, BannerSlot.connectionStatusPriority)
        XCTAssertGreaterThan(BannerSlot.deprecatedAlgorithmsPriority, BannerSlot.moshFallbackPriority)
    }

    // MARK: No-common-algorithm next step

    private func noCommon(_ policy: AlgorithmPolicy) -> ConnectFailure {
        describeConnectFailure(kind: .transport, rawMessage: "No common Kex algorithm", host: "h",
                               algorithms: policy)
    }

    func testNothingAllowedOffersTier2InOneTap() {
        let f = noCommon(.modern)
        XCTAssertEqual(f.cause, .noCommonAlgorithm)
        XCTAssertEqual(f.nextAction, .allowOlderAlgorithms)
        XCTAssertTrue(f.message.contains("allow them for this host only"), f.message)
    }

    func testOnlyTier3AllowedStillOffersTier2() {
        let f = noCommon(AlgorithmPolicy(allowLegacy: false, allowDeprecated: true))
        XCTAssertEqual(f.nextAction, .allowOlderAlgorithms)
    }

    func testTier2AllowedSendsTier3ToTheEditorNeverOneTap() {
        let f = noCommon(AlgorithmPolicy(allowLegacy: true, allowDeprecated: false))
        XCTAssertEqual(f.nextAction, .openAlgorithmSettings)
        XCTAssertTrue(f.message.contains("SHA-1"), f.message)
    }

    func testBothAllowedHasNoFurtherAction() {
        let f = noCommon(AlgorithmPolicy(allowLegacy: true, allowDeprecated: true))
        XCTAssertEqual(f.cause, .noCommonAlgorithm)
        XCTAssertNil(f.nextAction)
        XCTAssertTrue(f.message.contains("even with older and outdated ones allowed"), f.message)
    }
}
