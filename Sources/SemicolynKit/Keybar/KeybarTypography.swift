// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only

/// The keybar's geometry: how tall a key is, how far its touch area reaches past the
/// drawn key, and the resulting bar height. One definition for the standard bar and the
/// opt-in "Larger keys" bar (Settings > Keyboard & Shortcuts).
///
/// The drawn gap between neighbouring keys stays `keyGap`, but each key's touch area
/// reaches half a gap into it on both sides, and up/down to the bar's edge, so a thumb
/// landing between two keys still hits one of them and no touch falls into a dead strip.
public struct KeybarMetrics: Equatable, Sendable {
    /// The visible space between two neighbouring keys (pt).
    public static let keyGap: Double = 3
    /// The bar's own padding above and below the keys (pt); a key's touch area reaches
    /// through it to the bar's edge.
    public static let barVerticalPadding: Double = 2
    /// Minimum key height on the standard bar (pt).
    public static let standardKeyHeight: Double = 31
    /// Minimum key height with "Larger keys" (pt): the bar then measures 44 pt, the iOS
    /// minimum touch-target height.
    public static let largerKeyHeight: Double = 40

    /// The minimum drawn height of a key (pt).
    public let keyMinHeight: Double

    public init(largerKeys: Bool) {
        keyMinHeight = largerKeys ? Self.largerKeyHeight : Self.standardKeyHeight
    }

    /// How far a key's touch area reaches past the drawn key to each side (pt):
    /// half the gap to the neighbour.
    public var hitOutsetX: Double { Self.keyGap / 2 }

    /// How far a key's touch area reaches above and below the drawn key (pt): through the
    /// bar's padding to its edge.
    public var hitOutsetY: Double { Self.barVerticalPadding }
}

/// The font sizes the keybar and the suggestion strip share, by role, so every key and
/// suggestion follows "Larger keys" and the system text size together.
///
/// Three text roles: a symbol key's glyph (monospaced, `keyLabelSize`), a key caption
/// (Esc, Fn, F-keys, the arrow pad's icon, macro and gesture-key names: the proportional
/// system font at `keyCaptionSize`) and a suggestion (proportional, `suggestionSize`).
/// A symbol needs the larger size to stand as tall as a word; a caption is smaller than a
/// suggestion because it shares a narrow key with the corner long-press mark.
public struct KeybarTypography: Equatable, Sendable {
    /// Key label size on the standard bar (pt), the iOS body size.
    public static let standardKeySize: Double = 17
    /// Key label size with "Larger keys" (pt).
    public static let largerKeySize: Double = 19
    /// The smallest and largest multipliers applied for the system text size: the bar and
    /// strip keep their fixed heights, so the text may grow by at most this much.
    public static let minContentScale: Double = 0.85
    public static let maxContentScale: Double = 1.3

    /// The multiplier actually applied: the system text size ratio clamped to
    /// `minContentScale...maxContentScale`. A non-finite or non-positive input counts as 1.
    public let contentScale: Double
    /// The base sizes for the chosen bar, before `contentScale`.
    private let keyBase: Double

    /// - Parameters:
    ///   - largerKeys: the "Larger keys" option.
    ///   - contentScale: the system text size as a ratio of the default (1 = default).
    public init(largerKeys: Bool, contentScale: Double = 1) {
        keyBase = largerKeys ? Self.largerKeySize : Self.standardKeySize
        guard contentScale.isFinite, contentScale > 0 else {
            self.contentScale = 1
            return
        }
        self.contentScale = min(max(contentScale, Self.minContentScale), Self.maxContentScale)
    }

    /// A key caption on the standard bar (pt): small enough that "Esc" leaves the corner
    /// long-press mark clear on a narrow key. The one constant to tune key captions.
    public static let standardCaptionSize: Double = 14
    /// A suggestion on the standard bar (pt): two steps below the iOS body size, so the
    /// strip reads quieter than the terminal. The one constant to tune suggestions.
    public static let standardSuggestionSize: Double = 15

    /// A symbol key's glyph (monospaced).
    public var keyLabelSize: Double { keyBase * contentScale }

    /// A key caption: Esc, Fn, F-keys, the arrow pad's icon, macro and gesture-key names
    /// (proportional).
    public var keyCaptionSize: Double { (keyBase * Self.standardCaptionSize / Self.standardKeySize) * contentScale }

    /// A suggestion in the strip (proportional).
    public var suggestionSize: Double { (keyBase * Self.standardSuggestionSize / Self.standardKeySize) * contentScale }

    /// The corner ≡ that marks a key with a long press.
    public var longPressMarkSize: Double { (keyBase * 11 / 17) * contentScale }

    /// The swipe hints (the small glyphs beside a key showing what a swipe sends).
    public var hintSize: Double { (keyBase * 9 / 17) * contentScale }

    /// The swipe, long-press and gesture-key marks drawn on a key's edge.
    public var edgeGlyphSize: Double { (keyBase * 8 / 17) * contentScale }
}

/// The input accessory's height (pt): the measured strip plus the measured bar. With
/// both children intentionally absent (suggestions off and the bar hidden for a hardware
/// keyboard) there is nothing to show, so the height is 0, not a blank band. The `seed` is
/// only for a measurement that has not happened yet (both children present, sum 0).
public func accessoryContentHeight(stripHeight: Double, barHeight: Double,
                                   stripShown: Bool, barShown: Bool, seed: Double) -> Double {
    guard stripShown || barShown else { return 0 }
    let sum = stripHeight + barHeight
    return sum > 0 ? sum : seed
}
