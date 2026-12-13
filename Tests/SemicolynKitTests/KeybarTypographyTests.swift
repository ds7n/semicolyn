// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import SemicolynKit

/// The keybar's shared geometry and typography: the hit-area math (KEYBAR-5), the
/// one font definition the keys and the suggestion strip share, and its scaling for
/// "Larger keys" and the system text size (KEYBAR-10).
final class KeybarTypographyTests: XCTestCase {
    // MARK: - Metrics

    func testStandardBarMeasures35AndLargerBarMeasures44() {
        XCTAssertEqual(KeybarMetrics(largerKeys: false).keyMinHeight, 31)
        XCTAssertEqual(KeybarMetrics(largerKeys: false).barHeight, 35)
        XCTAssertEqual(KeybarMetrics(largerKeys: true).keyMinHeight, 40)
        XCTAssertEqual(KeybarMetrics(largerKeys: true).barHeight, 44)
    }

    func testLargerKeysCostNineLayoutPoints() {
        XCTAssertEqual(KeybarMetrics(largerKeys: true).barHeight - KeybarMetrics(largerKeys: false).barHeight, 9)
    }

    /// Each key reaches half the gap to each side, so two neighbours' touch areas meet
    /// exactly: no dead strip between keys.
    func testNeighbouringTouchAreasTileWithNoDeadGap() {
        let m = KeybarMetrics(largerKeys: false)
        XCTAssertEqual(m.hitOutsetX, 1.5)
        XCTAssertEqual(m.hitOutsetX * 2, KeybarMetrics.keyGap)
    }

    /// The touch area reaches the bar's edge above and below, so it fills the bar.
    func testTouchAreaFillsTheBarHeight() {
        for larger in [false, true] {
            let m = KeybarMetrics(largerKeys: larger)
            let hit = m.hitSize(drawnWidth: 32, drawnHeight: m.keyMinHeight)
            XCTAssertEqual(hit.height, m.barHeight, "larger=\(larger)")
            XCTAssertEqual(hit.width, 35)
        }
    }

    // MARK: - Typography

    func testStandardSizesAtDefaultTextSize() {
        let t = KeybarTypography(largerKeys: false)
        XCTAssertEqual(t.keyLabelSize, 17, accuracy: 1e-9)
        XCTAssertEqual(t.suggestionSize, 17, accuracy: 1e-9)
        XCTAssertEqual(t.smallLabelSize, 12, accuracy: 1e-9)
        XCTAssertEqual(t.hintSize, 9, accuracy: 1e-9)
        XCTAssertEqual(t.edgeGlyphSize, 8, accuracy: 1e-9)
    }

    func testSuggestionsAlwaysMatchKeyLabels() {
        for larger in [false, true] {
            for scale in [0.5, 0.85, 1, 1.15, 1.3, 2.4] {
                let t = KeybarTypography(largerKeys: larger, contentScale: scale)
                XCTAssertEqual(t.suggestionSize, t.keyLabelSize, "larger=\(larger) scale=\(scale)")
            }
        }
    }

    func testLargerKeysEnlargeEverySize() {
        let std = KeybarTypography(largerKeys: false)
        let big = KeybarTypography(largerKeys: true)
        XCTAssertEqual(big.keyLabelSize, 19, accuracy: 1e-9)
        XCTAssertGreaterThan(big.smallLabelSize, std.smallLabelSize)
        XCTAssertGreaterThan(big.hintSize, std.hintSize)
        XCTAssertGreaterThan(big.edgeGlyphSize, std.edgeGlyphSize)
    }

    func testTextSizeScalesInsideTheCap() {
        let t = KeybarTypography(largerKeys: false, contentScale: 1.2)
        XCTAssertEqual(t.contentScale, 1.2, accuracy: 1e-9)
        XCTAssertEqual(t.keyLabelSize, 20.4, accuracy: 1e-9)
        XCTAssertEqual(t.hintSize, 10.8, accuracy: 1e-9)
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
}
