// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import SemicolynKit

/// The keybar's shared geometry and typography: the hit-area math, the
/// one font definition the keys and the suggestion strip share, and its scaling for
/// "Larger keys" and the system text size.
final class KeybarTypographyTests: XCTestCase {
    // MARK: - Metrics

    /// The bar is the key height plus the touch margin the keys carry above and below
    /// (what the app lays out): 35 pt standard, and 44 pt with Larger keys.
    func testBarHeightIsKeyPlusVerticalMargin() {
        for (larger, expected) in [(false, 35.0), (true, 44.0)] {
            let m = KeybarMetrics(largerKeys: larger)
            XCTAssertEqual(m.keyMinHeight + 2 * m.hitOutsetY, expected, "larger=\(larger)")
        }
    }

    func testKeyHeightsAndTouchMargins() {
        XCTAssertEqual(KeybarMetrics(largerKeys: false).keyMinHeight, 31)
        XCTAssertEqual(KeybarMetrics(largerKeys: true).keyMinHeight, 40)
        XCTAssertEqual(KeybarMetrics(largerKeys: false).hitOutsetX, 1.5)
        XCTAssertEqual(KeybarMetrics(largerKeys: false).hitOutsetY, 2)
    }

    // MARK: - Typography

    func testStandardSizesAtDefaultTextSize() {
        let t = KeybarTypography(largerKeys: false)
        XCTAssertEqual(t.keyLabelSize, 17, accuracy: 1e-9)
        XCTAssertEqual(t.keyCaptionSize, 14, accuracy: 1e-9)
        XCTAssertEqual(t.suggestionSize, 15, accuracy: 1e-9)
        XCTAssertEqual(t.longPressMarkSize, 11, accuracy: 1e-9)
        XCTAssertEqual(t.hintSize, 9, accuracy: 1e-9)
        XCTAssertEqual(t.edgeGlyphSize, 8, accuracy: 1e-9)
    }

    /// The three roles keep their ratios in every configuration: a caption is 14/17 and a
    /// suggestion 15/17 of a symbol key, so a caption is always the smallest text.
    func testCaptionAndSuggestionKeepTheirRatiosToSymbolKeys() {
        for larger in [false, true] {
            for scale in [0.5, 0.85, 1, 1.15, 1.3, 2.4] {
                let t = KeybarTypography(largerKeys: larger, contentScale: scale)
                XCTAssertEqual(t.keyCaptionSize, t.keyLabelSize * 14 / 17, accuracy: 1e-9,
                               "larger=\(larger) scale=\(scale)")
                XCTAssertEqual(t.suggestionSize, t.keyLabelSize * 15 / 17, accuracy: 1e-9,
                               "larger=\(larger) scale=\(scale)")
                XCTAssertLessThan(t.keyCaptionSize, t.suggestionSize, "larger=\(larger) scale=\(scale)")
            }
        }
    }

    func testLargerKeysEnlargeEverySize() {
        let std = KeybarTypography(largerKeys: false)
        let big = KeybarTypography(largerKeys: true)
        XCTAssertEqual(big.keyLabelSize, 19, accuracy: 1e-9)
        XCTAssertEqual(big.keyCaptionSize, 19.0 * 14 / 17, accuracy: 1e-9)
        XCTAssertEqual(big.suggestionSize, 19.0 * 15 / 17, accuracy: 1e-9)
        XCTAssertGreaterThan(big.keyCaptionSize, std.keyCaptionSize)
        XCTAssertGreaterThan(big.suggestionSize, std.suggestionSize)
        XCTAssertGreaterThan(big.longPressMarkSize, std.longPressMarkSize)
        XCTAssertGreaterThan(big.hintSize, std.hintSize)
        XCTAssertGreaterThan(big.edgeGlyphSize, std.edgeGlyphSize)
    }

    func testTextSizeScalesInsideTheCap() {
        let t = KeybarTypography(largerKeys: false, contentScale: 1.2)
        XCTAssertEqual(t.contentScale, 1.2, accuracy: 1e-9)
        XCTAssertEqual(t.keyLabelSize, 20.4, accuracy: 1e-9)
        XCTAssertEqual(t.hintSize, 10.8, accuracy: 1e-9)
        XCTAssertEqual(t.keyCaptionSize, 16.8, accuracy: 1e-9)
        XCTAssertEqual(t.suggestionSize, 18, accuracy: 1e-9)
    }

    func testScaleIsCappedAtTheMaximum() {
        let at = KeybarTypography(largerKeys: false, contentScale: KeybarTypography.maxContentScale)
        let above = KeybarTypography(largerKeys: false, contentScale: 3.1)
        XCTAssertEqual(at.contentScale, 1.3, accuracy: 1e-9)
        XCTAssertEqual(above.contentScale, 1.3, accuracy: 1e-9)
        XCTAssertEqual(above.keyLabelSize, 22.1, accuracy: 1e-9)
    }

    func testScaleIsFlooredAtTheMinimum() {
        let below = KeybarTypography(largerKeys: false, contentScale: 0.4)
        XCTAssertEqual(below.contentScale, 0.85, accuracy: 1e-9)
        XCTAssertEqual(below.keyLabelSize, 14.45, accuracy: 1e-9)
    }

    func testGarbageScaleCountsAsDefault() {
        for bad in [0.0, -1.0, Double.nan, Double.infinity] {
            let t = KeybarTypography(largerKeys: false, contentScale: bad)
            XCTAssertEqual(t.contentScale, 1, "scale \(bad)")
            XCTAssertEqual(t.keyLabelSize, 17, accuracy: 1e-9, "scale \(bad)")
        }
    }

    // MARK: - Accessory height

    func testBothChildrenAbsentMeansZeroHeightNotASeedBand() {
        XCTAssertEqual(accessoryContentHeight(stripHeight: 0, barHeight: 0,
                                              stripShown: false, barShown: false, seed: 51), 0)
    }

    func testMeasuredHeightsSum() {
        XCTAssertEqual(accessoryContentHeight(stripHeight: 34, barHeight: 35,
                                              stripShown: true, barShown: true, seed: 51), 69)
        // Suggestions off: only the bar counts.
        XCTAssertEqual(accessoryContentHeight(stripHeight: 0, barHeight: 35,
                                              stripShown: false, barShown: true, seed: 51), 35)
        // Bar hidden for a hardware keyboard: only the strip counts.
        XCTAssertEqual(accessoryContentHeight(stripHeight: 34, barHeight: 0,
                                              stripShown: true, barShown: false, seed: 51), 34)
    }

    /// Children present but not measured yet (sum 0): the seed, never a zero-height bar.
    func testUnmeasuredPresentChildrenUseTheSeed() {
        XCTAssertEqual(accessoryContentHeight(stripHeight: 0, barHeight: 0,
                                              stripShown: true, barShown: true, seed: 51), 51)
        XCTAssertEqual(accessoryContentHeight(stripHeight: 0, barHeight: 0,
                                              stripShown: false, barShown: true, seed: 51), 51)
    }
}
