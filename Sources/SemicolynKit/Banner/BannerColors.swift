// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// Colors for one banner: an opaque fill and the text/icon/button color drawn on it.
public struct BannerColors: Equatable, Sendable {
    public let background: ThemeColor
    public let foreground: ThemeColor
}

/// WCAG AA for normal text.
public let bannerMinimumContrast = 4.5

/// `preferred` when it reads on `background` (at least AA), otherwise whichever of
/// black and white reads better. One of the two always reaches 4.58:1 or more on any
/// color, so the result is always legible.
public func readableForeground(on background: ThemeColor, preferred: ThemeColor? = nil) -> ThemeColor {
    if let preferred, contrastRatio(preferred, background) >= bannerMinimumContrast { return preferred }
    let black = ThemeColor("#000000"), white = ThemeColor("#FFFFFF")
    return contrastRatio(black, background) >= contrastRatio(white, background) ? black : white
}

/// The banner palette for `severity` in `theme`. The fill is the theme's own state
/// color (panel color for a neutral banner) drawn opaque, so what is behind the banner
/// cannot change the contrast; the foreground is derived from the fill, never fixed.
public func bannerColors(severity: BannerSeverity, theme: Theme) -> BannerColors {
    switch severity {
    case .neutral:
        let bg = ThemeColor(theme.surface.panelHigh.hex)
        return BannerColors(background: bg, foreground: readableForeground(on: bg, preferred: theme.text.primary))
    case .warning:
        let bg = ThemeColor(theme.state.degraded.hex)
        return BannerColors(background: bg, foreground: readableForeground(on: bg))
    case .error:
        let bg = ThemeColor(theme.state.broken.hex)
        return BannerColors(background: bg, foreground: readableForeground(on: bg))
    }
}
