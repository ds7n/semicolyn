// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import SemicolynKit

final class BannerColorsTests: XCTestCase {
    private let severities: [BannerSeverity] = [.neutral, .warning, .error]

    func testReadableForegroundKeepsAPreferredColorThatReads() {
        let bg = ThemeColor("#101010")
        let preferred = ThemeColor("#EEEEEE")
        XCTAssertEqual(readableForeground(on: bg, preferred: preferred), preferred)
    }

    func testReadableForegroundReplacesAPreferredColorThatDoesNot() {
        let bg = ThemeColor("#808080")
        let preferred = ThemeColor("#8A8A8A")
        let chosen = readableForeground(on: bg, preferred: preferred)
        XCTAssertNotEqual(chosen, preferred)
        XCTAssertGreaterThanOrEqual(contrastRatio(chosen, bg), bannerMinimumContrast)
    }

    func testBlackOrWhiteWinsByContrast() {
        XCTAssertEqual(readableForeground(on: ThemeColor("#FFFFFF")), ThemeColor("#000000"))
        XCTAssertEqual(readableForeground(on: ThemeColor("#000000")), ThemeColor("#FFFFFF"))
    }

    func testAnyBackgroundGetsAnAAForeground() {
        // Mid grays are the hardest case: the black/white crossover sits near them.
        for v in stride(from: 0, through: 255, by: 5) {
            let bg = ThemeColor(String(format: "#%02X%02X%02X", v, v, v))
            XCTAssertGreaterThanOrEqual(contrastRatio(readableForeground(on: bg), bg), bannerMinimumContrast,
                                        "gray \(v)")
        }
    }

    func testTheOldFixedForegroundsWouldHaveFailedOnGlacierDark() {
        // The pair the shipped banners used: white on the broken color.
        let broken = Theme.glacier.state.broken
        XCTAssertLessThan(contrastRatio(ThemeColor("#FFFFFF"), broken), bannerMinimumContrast)
        let colors = bannerColors(severity: .error, theme: Theme.glacier)
        XCTAssertGreaterThanOrEqual(contrastRatio(colors.foreground, colors.background), bannerMinimumContrast)
    }

    func testFillsAreTheThemesOwnColorsAndOpaque() {
        let t = Theme.glacier
        XCTAssertEqual(bannerColors(severity: .error, theme: t).background, ThemeColor(t.state.broken.hex))
        XCTAssertEqual(bannerColors(severity: .warning, theme: t).background, ThemeColor(t.state.degraded.hex))
        XCTAssertEqual(bannerColors(severity: .neutral, theme: t).background, ThemeColor(t.surface.panelHigh.hex))
        for s in severities { XCTAssertEqual(bannerColors(severity: s, theme: t).background.opacity, 1) }
    }

    func testEveryShippedThemeVariantMeetsAAForEverySeverity() {
        for d in Theme.catalog {
            for (name, theme) in [("dark", d.dark), ("light", d.light)] {
                for s in severities {
                    let c = bannerColors(severity: s, theme: theme)
                    XCTAssertGreaterThanOrEqual(contrastRatio(c.foreground, c.background), bannerMinimumContrast,
                                                "\(d.id.raw) \(name) \(s)")
                }
            }
        }
    }
}
