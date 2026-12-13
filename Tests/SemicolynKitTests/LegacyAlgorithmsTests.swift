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

    func testBannerOutranksMoshFallbackButNotLinkStatusWhenRoomIsShort() {
        var stack = BannerStack()   // two visible
        stack.post(moshFallbackBanner(text: "Mosh fell back"))
        stack.post(tier3Banner(inUse: ["ssh-rsa"]))
        stack.post(SessionBanner(id: BannerSlot.connectionStatus, priority: BannerSlot.connectionStatusPriority,
                                 severity: .warning, text: "Reconnecting"))
        XCTAssertEqual(stack.visible.map(\.id), [BannerSlot.connectionStatus, BannerSlot.deprecatedAlgorithms])
        XCTAssertEqual(stack.queuedCount, 1)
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

// MARK: - Parsed no-common-algorithm ladder, duplicate/endpoint reset, gates

final class AlgorithmLadderTests: XCTestCase {
    private func fail(_ kind: String, theirs: [String], _ policy: AlgorithmPolicy = .modern) -> ConnectFailure {
        let list = theirs.map { "\"\($0)\"" }.joined(separator: ", ")
        return describeConnectFailure(
            kind: .transport,
            rawMessage: "No common \(kind) algorithm - ours: [\"curve25519-sha256\"], theirs: [\(list)]",
            host: "h", algorithms: policy)
    }

    func testParseReadsKindAndTheirsQuotedOrBare() {
        XCTAssertEqual(parseNoCommonAlgorithm(
            #"No common Kex algorithm - ours: ["a"], theirs: ["x-sha1", "y"]"#),
            NoCommonAlgorithm(kind: .kex, theirs: ["x-sha1", "y"]))
        XCTAssertEqual(parseNoCommonAlgorithm("No common Cipher algorithm - ours: [a], theirs: [aes128-cbc]"),
                       NoCommonAlgorithm(kind: .cipher, theirs: ["aes128-cbc"]))
    }

    func testParseRejectsGarbage() {
        XCTAssertNil(parseNoCommonAlgorithm("connection refused"))
        XCTAssertNil(parseNoCommonAlgorithm("No common Frob algorithm - ours: [], theirs: [x]"))
        XCTAssertNil(parseNoCommonAlgorithm("No common Kex algorithm - ours: [a]"))
    }

    func testTier2SufficesOffersTier2OnlyEvenIfTier3AlsoListed() {
        let f = fail("Kex", theirs: ["diffie-hellman-group14-sha256", "diffie-hellman-group14-sha1"])
        XCTAssertEqual(f.nextAction, .allowOlderAlgorithms)
    }

    func testOnlyTier3HelpsGoesToEditorNotTier2() {
        let f = fail("Kex", theirs: ["diffie-hellman-group14-sha1"])
        XCTAssertEqual(f.nextAction, .openAlgorithmSettings)
        XCTAssertTrue(f.message.contains("SHA-1"), f.message)
    }

    func testHostKeyAndMacKindsAreTier3() {
        XCTAssertEqual(fail("Key", theirs: ["ssh-rsa"]).nextAction, .openAlgorithmSettings)
        XCTAssertEqual(fail("Mac", theirs: ["hmac-sha1"]).nextAction, .openAlgorithmSettings)
    }

    func testCipherCbcIsTier2() {
        XCTAssertEqual(fail("Cipher", theirs: ["aes256-cbc"]).nextAction, .allowOlderAlgorithms)
    }

    func testNeitherHelpsOffersNoToggleAndSaysSo() {
        let f = fail("Kex", theirs: ["diffie-hellman-group1-sha1"])
        XCTAssertNil(f.nextAction)
        XCTAssertEqual(f.cause, .noCommonAlgorithm)
        XCTAssertTrue(f.message.contains("only offers algorithms semicolyn doesn't support"), f.message)
    }

    func testAKindWithNoTierEntryHasNoHelp() {
        // Tier 2 and Tier 3 add no host-key (Tier 2) or MAC (Tier 2) names.
        XCTAssertNil(fail("Mac", theirs: ["hmac-sha2-1024"]).nextAction)
    }

    func testTierAlreadyAllowedIsNotOfferedAgain() {
        let both = fail("Kex", theirs: ["diffie-hellman-group14-sha256"],
                        AlgorithmPolicy(allowLegacy: true, allowDeprecated: false))
        XCTAssertNil(both.nextAction)
        let t3on = fail("Kex", theirs: ["diffie-hellman-group14-sha1"],
                        AlgorithmPolicy(allowLegacy: false, allowDeprecated: true))
        XCTAssertNil(t3on.nextAction)
    }

    func testTierListsMatchSpecNames() {
        XCTAssertEqual(AlgorithmTiers.tier2[.kex], ["diffie-hellman-group14-sha256", "diffie-hellman-group-exchange-sha256"])
        XCTAssertEqual(AlgorithmTiers.tier3[.mac], ["hmac-sha1"])
        XCTAssertNil(AlgorithmTiers.tier2[.key])
    }

    func testTier3NotAcceptedKindHasOwnCopy() {
        let f = describeConnectFailure(kind: .tier3NotAccepted, rawMessage: "outdated algorithm ssh-rsa not accepted", host: "h")
        XCTAssertEqual(f.cause, .outdatedAlgorithmRefused)
        XCTAssertTrue(f.message.contains("choose Continue"), f.message)
    }

    func testFailureAfterWarningMapsDroppedConnectionOnly() {
        let closed = ConnectFailure(cause: .connectionClosed, title: "t", message: "m")
        XCTAssertEqual(connectFailureAfterWarning(closed).message,
                       "The server closed the connection while waiting. Try again.")
        let refused = ConnectFailure(cause: .connectionRefused, title: "t", message: "m")
        XCTAssertEqual(connectFailureAfterWarning(refused), refused)
        let rejected = ConnectFailure(cause: .passwordRejected, title: "t", message: "m")
        XCTAssertEqual(connectFailureAfterWarning(rejected), rejected)
    }

    func testRekeyEndedSessionBannerSaysWhy() {
        let b = sessionEndedBanner(.connectionLost(detail: "outdated algorithm hmac-sha1 not accepted"))
        XCTAssertEqual(b.text, "Disconnected: the server switched to outdated encryption")
        XCTAssertEqual(sessionEndedBanner(.connectionLost(detail: "reset")).text, "Connection lost")
    }

    // MARK: duplicate + endpoint change

    private func host(_ cfg: SemicolynConfig, name: String = "a.example", port: Int? = nil) -> SemicolynKit.Host {
        SemicolynKit.Host(id: UUID(), label: "box", hostName: name,
                          port: port.map { .explicit($0) } ?? .inherit, semicolyn: .explicit(cfg))
    }

    func testDuplicateResetsTogglesAndAcceptancesButKeepsOtherSettings() {
        let cfg = SemicolynConfig(tmux: TmuxConfig(useTmux: false), allowLegacyAlgorithms: true,
                                  allowDeprecatedAlgorithms: true, acknowledgedDeprecatedAlgorithms: ["ssh-rsa"])
        let copy = duplicateHost(host(cfg), id: UUID(), existingLabels: [])
        XCTAssertEqual(copy.semicolyn, .explicit(SemicolynConfig(tmux: TmuxConfig(useTmux: false))))
        XCTAssertEqual(resolveAlgorithmPolicy(host: copy), .modern)
    }

    func testDuplicateOfAnUnsetSemicolynStaysUnset() {
        let h = SemicolynKit.Host(id: UUID(), label: "x", hostName: "h")
        XCTAssertEqual(duplicateHost(h, id: UUID(), existingLabels: []).semicolyn, .inherit)
    }

    func testChangingHostNameOrPortForgetsAcceptancesKeepsToggles() {
        let cfg = SemicolynConfig(allowDeprecatedAlgorithms: true, acknowledgedDeprecatedAlgorithms: ["ssh-rsa"])
        let old = host(cfg)
        for edited in [host(cfg, name: "b.example"), host(cfg, port: 2222)] {
            var e = edited; e = SemicolynKit.Host(id: old.id, label: e.label, hostName: e.hostName, port: e.port, semicolyn: e.semicolyn)
            let out = forgettingAcceptedAlgorithmsIfEndpointChanged(old: old, new: e)
            XCTAssertNil(out.semicolyn.value?.acknowledgedDeprecatedAlgorithms)
            XCTAssertEqual(out.semicolyn.value?.allowDeprecatedAlgorithms, true)
        }
    }

    func testUnchangedEndpointKeepsAcceptances() {
        let cfg = SemicolynConfig(allowDeprecatedAlgorithms: true, acknowledgedDeprecatedAlgorithms: ["ssh-rsa"])
        let old = host(cfg)
        XCTAssertEqual(forgettingAcceptedAlgorithmsIfEndpointChanged(old: old, new: old), old)
    }

    // MARK: prompt gate + sign-in gate

    func testPromptGateMatchingIdResolvesOnceOnly() {
        var g = PromptGate()
        XCTAssertFalse(g.begin(id: "a"))
        XCTAssertTrue(g.claim(id: "a"))
        XCTAssertFalse(g.claim(id: "a"), "a double tap must not answer again")
        XCTAssertNil(g.current)
    }

    func testPromptGateStaleIdDoesNotAnswerTheNewPrompt() {
        var g = PromptGate()
        g.begin(id: "hostkey")
        XCTAssertTrue(g.claim(id: "hostkey"))
        g.begin(id: "outdated")
        XCTAssertFalse(g.claim(id: "hostkey"), "the first sheet's dismissal must not decline the second prompt")
        XCTAssertEqual(g.current, "outdated")
        XCTAssertTrue(g.claim(id: "outdated"))
    }

    func testPromptGateReplacementReportsAndAttemptEndClaimsCurrent() {
        var g = PromptGate()
        g.begin(id: "a")
        XCTAssertTrue(g.begin(id: "b"))
        XCTAssertFalse(g.claim(id: "a"))
        XCTAssertTrue(g.claimCurrent())
        XCTAssertFalse(g.claimCurrent())
    }

    func testSignInGateThreeOutcomes() {
        XCTAssertEqual(signInGate(decision: ["ssh-rsa"], isCurrent: true), .authenticate(inUse: ["ssh-rsa"]))
        XCTAssertEqual(signInGate(decision: [], isCurrent: true), .authenticate(inUse: []))
        XCTAssertEqual(signInGate(decision: nil, isCurrent: true), .cancel)
        XCTAssertEqual(signInGate(decision: ["ssh-rsa"], isCurrent: false), .abort)
        XCTAssertEqual(signInGate(decision: nil, isCurrent: false), .abort)
    }
}
