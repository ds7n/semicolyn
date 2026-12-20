// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import SemicolynKit

final class TmuxSessionNameTests: XCTestCase {
    // normalizedTmuxSessionName, trim + empty→nil
    func testNormalizeTrims() { XCTAssertEqual(normalizedTmuxSessionName("  x  "), "x") }
    func testNormalizeEmptyIsNil() { XCTAssertNil(normalizedTmuxSessionName("")) }
    func testNormalizeWhitespaceOnlyIsNil() { XCTAssertNil(normalizedTmuxSessionName("   ")) }
    func testNormalizeKeepsValidName() { XCTAssertEqual(normalizedTmuxSessionName("semicolyn"), "semicolyn") }

    // isValidTmuxSessionName, Critical tier (command-injection surface): EP + adversarial
    func testValidNames() {
        for n in ["semicolyn", "work", "my-session", "dev_2", "A1"] {
            XCTAssertTrue(isValidTmuxSessionName(n), "\(n) should be valid")
        }
    }
    func testRejectsDot() { XCTAssertFalse(isValidTmuxSessionName("a.b")) }        // tmux-forbidden
    func testRejectsColon() { XCTAssertFalse(isValidTmuxSessionName("a:b")) }      // tmux-forbidden
    func testRejectsSpace() { XCTAssertFalse(isValidTmuxSessionName("a b")) }
    func testRejectsShellMetachar() { XCTAssertFalse(isValidTmuxSessionName("a;rm -rf")) } // injection
    func testRejectsEmpty() { XCTAssertFalse(isValidTmuxSessionName("")) }
    func testRejectsWhitespaceOnly() { XCTAssertFalse(isValidTmuxSessionName("   ")) }
    func testRejectsControlChar() { XCTAssertFalse(isValidTmuxSessionName("a\u{0007}b")) }
    func testRejectsSlash() { XCTAssertFalse(isValidTmuxSessionName("a/b")) }
    func testRejectsLeadingTrailingSpaceButValidCore() {
        // The validator no longer trims: what passes is exactly what a builder
        // interpolates (`S= reboot;...` must be impossible). The editor and resolution
        // trim before validating (see the override and normalize tests below).
        XCTAssertFalse(isValidTmuxSessionName("  work  "))
        XCTAssertFalse(isValidTmuxSessionName(" reboot"))    // leading only
        XCTAssertFalse(isValidTmuxSessionName("work "))      // trailing only
        XCTAssertFalse(isValidTmuxSessionName("\twork"))     // a tab
        XCTAssertTrue(isValidTmuxSessionName("work"))        // the same core, untrimmed
    }

    // Length cap (BVA around maxTmuxSessionNameLength = 29)
    func testAcceptsOneCharacter() { XCTAssertTrue(isValidTmuxSessionName("a")) }
    func testAcceptsTwentyEightCharacters() { XCTAssertTrue(isValidTmuxSessionName(String(repeating: "a", count: 28))) }
    func testAcceptsTwentyNineCharacters() { XCTAssertTrue(isValidTmuxSessionName(String(repeating: "a", count: 29))) }
    func testRejectsThirtyCharacters() { XCTAssertFalse(isValidTmuxSessionName(String(repeating: "a", count: 30))) }
    func testRejectsVeryLongName() { XCTAssertFalse(isValidTmuxSessionName(String(repeating: "a", count: 500))) }
    func testPaddedNameIsRejectedButItsTrimmedFormCountsForTheCap() {
        // No trimming in the validator: padded is invalid even when the core fits; the
        // normalized (trimmed) form is what the cap is checked against.
        let padded = "  " + String(repeating: "a", count: 29) + "  "
        XCTAssertFalse(isValidTmuxSessionName(padded))
        XCTAssertEqual(normalizedTmuxSessionName(padded).map(isValidTmuxSessionName), true)
        XCTAssertEqual(normalizedTmuxSessionName("  " + String(repeating: "a", count: 30) + "  ").map(isValidTmuxSessionName), false)
    }

    // Editor override check: unset/blank inherits (no error); set-but-invalid is an error.
    func testOverrideNilIsNotInvalid() { XCTAssertFalse(isInvalidTmuxSessionNameOverride(nil)) }
    func testOverrideEmptyIsNotInvalid() { XCTAssertFalse(isInvalidTmuxSessionNameOverride("")) }
    func testOverrideWhitespaceOnlyIsNotInvalid() { XCTAssertFalse(isInvalidTmuxSessionNameOverride("   ")) }
    func testOverrideValidNameIsNotInvalid() { XCTAssertFalse(isInvalidTmuxSessionNameOverride("work")) }
    func testOverrideTwentyNineCharactersIsNotInvalid() {
        XCTAssertFalse(isInvalidTmuxSessionNameOverride(String(repeating: "a", count: 29)))
    }
    func testOverrideThirtyCharactersIsInvalid() {
        XCTAssertTrue(isInvalidTmuxSessionNameOverride(String(repeating: "a", count: 30)))
    }
    func testOverrideForbiddenCharacterIsInvalid() {
        XCTAssertTrue(isInvalidTmuxSessionNameOverride("a.b"))
        XCTAssertTrue(isInvalidTmuxSessionNameOverride("a b"))
        XCTAssertTrue(isInvalidTmuxSessionNameOverride("a;rm -rf"))
    }

    // The editor trims what the user typed before judging it (resolution trims too), so
    // surrounding spaces stay harmless there even though the validator rejects them.
    func testOverrideWithSurroundingSpacesIsNotInvalid() {
        XCTAssertFalse(isInvalidTmuxSessionNameOverride("  work  "))
        XCTAssertFalse(isInvalidTmuxSessionNameOverride(" reboot"))
        XCTAssertFalse(isInvalidTmuxSessionNameOverride("  " + String(repeating: "a", count: 29) + "  "))  // core at max
        XCTAssertTrue(isInvalidTmuxSessionNameOverride("  " + String(repeating: "a", count: 30) + "  "))   // core max + 1
        XCTAssertTrue(isInvalidTmuxSessionNameOverride("  a.b  "))                                         // bad core
    }

    func testResolvedNameFromAPaddedOverrideIsTrimmedAndValid() {
        // Qualified: Foundation's `Host` is in scope transitively on Linux.
        var h = SemicolynKit.Host(id: UUID(), label: "l", hostName: "h")
        h.semicolyn = .explicit(SemicolynConfig(tmux: TmuxConfig(sessionName: "  work  ")))
        let resolved = resolveTmuxSessionName(host: h, defaults: Defaults())
        XCTAssertEqual(resolved, "work")
        XCTAssertTrue(isValidTmuxSessionName(resolved))
    }

    func testBuiltinDefaultIsSemicolyn() { XCTAssertEqual(builtInTmuxSessionName, "semicolyn") }
    func testBuiltinDefaultIsItselfValid() { XCTAssertTrue(isValidTmuxSessionName(builtInTmuxSessionName)) }
}
