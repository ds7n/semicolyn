// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// Caret rendering style, independent of blink (mirrors DECSCUSR families).
public enum CursorStyle: Equatable, Sendable, Codable, CaseIterable {
    case block, underline, bar

    /// The Appearance > Cursor > Style picker label.
    public var displayName: String {
        switch self {
        case .block:     return "Block"
        case .underline: return "Underline"
        case .bar:       return "Bar"
        }
    }
}

/// A selectable terminal typeface. `.system` = SF Mono (no icons); `.bundled`
/// = a Nerd Font shipped in the app bundle; `.imported` = a user-registered
/// `.ttf`/`.otf`. The associated `String` is the font's PostScript name.
public struct TerminalFont: Equatable, Hashable, Sendable, Codable {
    public enum Kind: Equatable, Hashable, Sendable, Codable {
        case system
        case bundled(String)
        case imported(String)
    }
    public var kind: Kind
    public var displayName: String
    public init(kind: Kind, displayName: String) {
        self.kind = kind
        self.displayName = displayName
    }
}

/// A font shipped inside the app bundle. `fileName` is the resource file
/// (without extension assumptions handled by the App tier); `postScriptName`
/// is what `UIFont(name:)` needs; `license` is the SPDX / upstream id.
public struct BundledFont: Equatable, Sendable {
    public let displayName: String
    public let postScriptName: String
    public let fileName: String
    public let license: String
    public var face: TerminalFont {
        TerminalFont(kind: .bundled(postScriptName), displayName: displayName)
    }
}

/// The curated font set + the resolve-with-fallback that keeps an unresolvable
/// face from tofu-ing the whole terminal.
public enum FontCatalog {
    public static let bundled: [BundledFont] = [
        // postScriptName values are the fonts' REAL PostScript names (nameID 6),
        // read from the shipped Nerd Fonts v3.4.0 .ttf files, NOT the file names.
        // `UIFont(name:)` needs the PostScript name; a mismatch silently tofu-falls
        // back to the system font. Reconciled in Task 5 (see the plan).
        BundledFont(displayName: "Hack Nerd Font",
                    postScriptName: "HackNF-Regular",
                    fileName: "HackNerdFont-Regular",
                    license: "MIT"),
        BundledFont(displayName: "JetBrainsMono Nerd Font",
                    postScriptName: "JetBrainsMonoNF-Regular",
                    fileName: "JetBrainsMonoNerdFont-Regular",
                    license: "OFL-1.1"),
    ]
    public static let `default`: BundledFont = bundled[0]   // Hack, mobile-legible

    /// Resolve a face to the PostScript name to render with.
    /// - Returns: `nil` for `.system` (caller uses `monospacedSystemFont`);
    ///   the exact name for bundled or a registered imported face; the default
    ///   bundled font's name for an imported face not in `registeredImported`.
    public static func resolvePostScriptName(
        _ face: TerminalFont, registeredImported: Set<String>) -> String? {
        switch face.kind {
        case .system:
            return nil
        case .bundled(let name):
            return name
        case .imported(let name):
            return registeredImported.contains(name) ? name : `default`.postScriptName
        }
    }
}

/// Terminal rendering preferences. Pure value type; defaults baked in per the
/// Plan C spec, edited in Settings > Appearance (font, cursor) and Terminal (scrollback).
public struct TerminalSettings: Equatable, Sendable, Codable {
    public var fontSize: Double
    public var cursorStyle: CursorStyle
    public var cursorBlink: Bool
    public var scrollbackLines: Int
    public var fontFace: TerminalFont
    public var altScrollMode: AltScrollMode
    /// Flash the halo when the server rings the bell (default on).
    public var bellHalo: Bool
    /// Tap the phone when the server rings the bell (default on).
    public var bellHaptic: Bool
    /// Announce the bell to VoiceOver (default off).
    public var bellAnnounce: Bool

    /// Allowed font-point range (touch-legible floor, sane ceiling).
    public static let fontRange: ClosedRange<Double> = 7...24
    /// Scrollback presets offered in Settings > Terminal. There is no "Unlimited":
    /// SwiftTerm sizes its line buffer as `scrollback + rows`, so a huge value
    /// (`Int.max`) overflows and traps, and `nil` means NO scrollback there.
    public static let scrollbackPresets: [Int] = [1000, 2000, 5000, 10000]
    /// The largest scrollback ever handed to the terminal (see `effectiveScrollback`).
    public static let maxScrollback = 100_000

    /// The scrollback actually applied: the stored value clamped to
    /// `0...maxScrollback`, so an out-of-range stored value (e.g. a legacy
    /// `Int.max` "unlimited") can never overflow the terminal's buffer sizing.
    public var effectiveScrollback: Int {
        min(max(scrollbackLines, 0), Self.maxScrollback)
    }

    /// The Scrollback picker's choices: the presets plus the stored value when it is
    /// not one of them (so the picker never shows a blank selection), ascending.
    public static func scrollbackChoices(current: Int) -> [Int] {
        scrollbackPresets.contains(current) ? scrollbackPresets
            : (scrollbackPresets + [current]).sorted()
    }

    /// The Scrollback picker label: "5,000 lines" (comma-grouped, locale-independent).
    public static func scrollbackLabel(_ lines: Int) -> String {
        let digits = String(lines.magnitude)
        var grouped = ""
        for (i, ch) in digits.enumerated() {
            if i > 0 && (digits.count - i) % 3 == 0 { grouped.append(",") }
            grouped.append(ch)
        }
        return "\(lines < 0 ? "-" : "")\(grouped) \(lines == 1 ? "line" : "lines")"
    }

    public init(fontSize: Double = 13,
                cursorStyle: CursorStyle = .block,
                cursorBlink: Bool = false,
                scrollbackLines: Int = 5000,
                fontFace: TerminalFont = FontCatalog.default.face,
                altScrollMode: AltScrollMode = .wheel,
                bellHalo: Bool = true,
                bellHaptic: Bool = true,
                bellAnnounce: Bool = false) {
        self.fontSize = TerminalSettings.roundedFont(fontSize)
        self.cursorStyle = cursorStyle
        self.cursorBlink = cursorBlink
        self.scrollbackLines = scrollbackLines
        self.fontFace = fontFace
        self.altScrollMode = altScrollMode
        self.bellHalo = bellHalo
        self.bellHaptic = bellHaptic
        self.bellAnnounce = bellAnnounce
    }

    private enum CodingKeys: String, CodingKey {
        case fontSize, cursorStyle, cursorBlink, scrollbackLines, fontFace, altScrollMode
        case bellHalo, bellHaptic, bellAnnounce
    }

    // Backward-compatible decode: older persisted settings predate altScrollMode
    // (and any other future field). Each existing field falls back to the same
    // default the memberwise init uses, so a missing key never throws and the
    // store's `try?` decode never silently wipes a user's saved settings.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let fontSize = try c.decodeIfPresent(Double.self, forKey: .fontSize) ?? 13
        self.fontSize = TerminalSettings.roundedFont(fontSize)
        self.cursorStyle = try c.decodeIfPresent(CursorStyle.self, forKey: .cursorStyle) ?? .block
        self.cursorBlink = try c.decodeIfPresent(Bool.self, forKey: .cursorBlink) ?? false
        self.scrollbackLines = try c.decodeIfPresent(Int.self, forKey: .scrollbackLines) ?? 5000
        self.fontFace = try c.decodeIfPresent(TerminalFont.self, forKey: .fontFace) ?? FontCatalog.default.face
        self.bellHalo = try c.decodeIfPresent(Bool.self, forKey: .bellHalo) ?? true
        self.bellHaptic = try c.decodeIfPresent(Bool.self, forKey: .bellHaptic) ?? true
        self.bellAnnounce = try c.decodeIfPresent(Bool.self, forKey: .bellAnnounce) ?? false
        // altScrollMode migrated to a 2-case enum (wheel/pageKeysArrows). A blob persisted with a
        // legacy 4-case value (off/auto/alwaysPageKeys/autoPlusTitle) would throw on the new enum,
        // so decode the raw string and map anything not in the new set to .wheel (the new default).
        // Pre-release migration: no back-compat burden, a clean remap to the default is correct.
        if let raw = try c.decodeIfPresent(String.self, forKey: .altScrollMode),
           let mode = AltScrollMode(rawValue: raw) {
            self.altScrollMode = mode
        } else {
            self.altScrollMode = .wheel
        }
    }

    /// Clamp a requested font size into the legible range. Used for the LIVE pinch
    /// scale (`.changed`), where a fractional value keeps the zoom smooth mid-gesture.
    public static func clampFont(_ pt: Double) -> Double {
        min(max(pt, fontRange.lowerBound), fontRange.upperBound)
    }

    /// The persisted/canonical font size: clamped AND rounded to the nearest whole pt.
    /// Font sizes are always integers (the slider steps by 1; pinch-zoom scales smoothly
    /// while dragging but commits an integer on release). Applied on decode too, so a
    /// pre-existing fractional value (e.g. a persisted `8.043` from an earlier pinch)
    /// normalizes to `8` on the next load.
    public static func roundedFont(_ pt: Double) -> Double {
        clampFont(pt).rounded()
    }

    /// Map a DECSCUSR parameter (`ESC [ <n> q`) to caret style + blink.
    public static func cursorStyle(fromDECSCUSR n: Int) -> (style: CursorStyle, blink: Bool) {
        switch n {
        case 0, 1: return (.block, true)
        case 2:    return (.block, false)
        case 3:    return (.underline, true)
        case 4:    return (.underline, false)
        case 5:    return (.bar, true)
        case 6:    return (.bar, false)
        default:   return (.block, false)
        }
    }
}
