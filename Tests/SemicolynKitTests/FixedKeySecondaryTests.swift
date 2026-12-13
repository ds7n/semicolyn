// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import SemicolynKit

final class FixedKeySecondaryTests: XCTestCase {
    // Codable round-trip for each SecondaryValue case.
    func testSecondaryValueLiteralRoundTrip() throws {
        let v = SecondaryValue.literal("_")
        XCTAssertEqual(try JSONDecoder().decode(SecondaryValue.self, from: JSONEncoder().encode(v)), v)
    }
    func testSecondaryValueKeyRoundTrip() throws {
        let v = SecondaryValue.key(.tab, KeyModifiers(shift: true))
        XCTAssertEqual(try JSONDecoder().decode(SecondaryValue.self, from: JSONEncoder().encode(v)), v)
    }
    func testSwipeSecondariesRoundTrip() throws {
        let s = SwipeSecondaries(up: .literal("_"), down: .key(.function(5), KeyModifiers()))
        XCTAssertEqual(try JSONDecoder().decode(SwipeSecondaries.self, from: JSONEncoder().encode(s)), s)
    }
    func testFixedKeyIDRoundTrip() throws {
        for id in [FixedKeyID.symbol("-"), .tab, .fkey(3)] {
            XCTAssertEqual(try JSONDecoder().decode(FixedKeyID.self, from: JSONEncoder().encode(id)), id)
        }
    }
    // Built-in defaults: representative exact values.
    func testDefaultDashToUnderscore() {
        XCTAssertEqual(FixedKeyDefaults.defaults(for: .symbol("-")).up, .literal("_"))
    }
    func testDefaultSlashToBackslash() {
        XCTAssertEqual(FixedKeyDefaults.defaults(for: .symbol("/")).up, .literal("\\"))
    }
    func testDefaultTabToShiftTab() {
        XCTAssertEqual(FixedKeyDefaults.defaults(for: .tab).up, .key(.tab, KeyModifiers(shift: true)))
    }
    func testDefaultFKeyEmpty() {
        XCTAssertEqual(FixedKeyDefaults.defaults(for: .fkey(1)), SwipeSecondaries())
    }
    func testDefaultUnknownSymbolEmpty() {
        XCTAssertEqual(FixedKeyDefaults.defaults(for: .symbol("Z")), SwipeSecondaries())
    }
    // Resolution: override wins; absent → default.
    func testResolveOverrideWins() {
        let ov: [FixedKeyID: SwipeSecondaries] = [.symbol("-"): SwipeSecondaries(up: .literal("X"))]
        XCTAssertEqual(resolveSecondaries(for: .symbol("-"), overrides: ov).up, .literal("X"))
    }
    func testResolveFallsBackToDefault() {
        XCTAssertEqual(resolveSecondaries(for: .symbol("-"), overrides: [:]).up, .literal("_"))
    }
    func testResolveNoDefaultNoOverrideIsEmpty() {
        XCTAssertEqual(resolveSecondaries(for: .fkey(2), overrides: [:]), SwipeSecondaries())
    }
    // KeybarSettings persists the override map.
    func testKeybarSettingsCarriesOverrides() throws {
        var s = KeybarSettings()
        s.fixedKeySecondaries = [.symbol("-"): SwipeSecondaries(up: .literal("X"))]
        let back = try JSONDecoder().decode(KeybarSettings.self, from: JSONEncoder().encode(s))
        XCTAssertEqual(back.fixedKeySecondaries[.symbol("-")]?.up, .literal("X"))
    }
    // Router emits the right bytes for each SecondaryValue kind.
    func testEmitSecondaryLiteral() {
        var sent: [UInt8] = []
        let r = KeybarInputRouter(applicationCursorKeys: { false }, send: { sent += $0 })
        r.emitSecondary(.literal("_"))
        XCTAssertEqual(sent, Array("_".utf8))
    }
    func testEmitSecondaryShiftTab() {
        var sent: [UInt8] = []
        let r = KeybarInputRouter(applicationCursorKeys: { false }, send: { sent += $0 })
        r.emitSecondary(.key(.tab, KeyModifiers(shift: true)))
        XCTAssertEqual(sent, Array("\u{1b}[Z".utf8))   // back-tab
    }

    // MARK: - empty text is no swipe (KEYBAR-14)

    func testEmptyTextNormalizesToNoValue() {
        XCTAssertNil(SecondaryValue.literal("").normalized)
    }

    func testNonEmptyValuesNormalizeToThemselves() {
        XCTAssertEqual(SecondaryValue.literal(" ").normalized, .literal(" "))   // a space is text
        XCTAssertEqual(SecondaryValue.literal("x").normalized, .literal("x"))
        let key = SecondaryValue.key(.tab, KeyModifiers(shift: true))
        XCTAssertEqual(key.normalized, key)
    }

    /// A saved empty-text override (written before this fix) resolves to unbound: no
    /// hint glyph, no bubble, nothing sent.
    func testResolveTreatsASavedEmptyTextOverrideAsUnbound() {
        let ov: [FixedKeyID: SwipeSecondaries] =
            [.symbol("-"): SwipeSecondaries(up: .literal(""), down: .literal("="))]
        let resolved = resolveSecondaries(for: .symbol("-"), overrides: ov)
        XCTAssertNil(resolved.up)
        XCTAssertEqual(resolved.down, .literal("="))
        XCTAssertNil(hintGlyphs(for: resolved).up)
        XCTAssertEqual(hintGlyphs(for: resolved).down, "=")
    }
}
