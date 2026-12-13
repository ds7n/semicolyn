// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only

/// The rows of the unified Settings screen. Every row is enabled in every context:
/// Keybar and Macros edit the same global store before connecting and in a session,
/// so changes made from the host list apply to the next session.
public enum SettingsSection: String, CaseIterable, Sendable {
    case appearance, terminal, keybar, macros, keyboard, defaults, sshKeys, knownHosts, privacy
    case tips, diagnostics, about, eraseAllData

    /// The row title (also the pushed screen's title).
    public var title: String {
        switch self {
        case .appearance:  return "Appearance"
        case .terminal:    return "Terminal"
        case .keybar:      return "Keybar"
        case .macros:      return "Macros"
        case .keyboard:    return "Keyboard & Shortcuts"
        case .defaults:    return "Connection Defaults"
        case .sshKeys:     return "SSH Keys"
        case .knownHosts:  return "Known Hosts"
        case .privacy:     return "Suggestions & Privacy"
        case .tips:        return "Tips & Gestures"
        case .diagnostics: return "Diagnostics"
        case .about:       return "About"
        case .eraseAllData: return "Erase All Data"
        }
    }

    /// The SF Symbol shown beside the title.
    public var symbol: String {
        switch self {
        case .appearance:  return "paintpalette"
        case .terminal:    return "terminal"
        case .keybar:      return "rectangle.bottomthird.inset.filled"
        case .macros:      return "command"
        case .keyboard:    return "keyboard.badge.ellipsis"
        case .defaults:    return "slider.horizontal.3"
        case .sshKeys:     return "key"
        case .knownHosts:  return "checkmark.shield"
        case .privacy:     return "hand.raised"
        case .tips:        return "questionmark.circle"
        case .diagnostics: return "ladybug"
        case .about:       return "info.circle"
        case .eraseAllData: return "trash"
        }
    }
}

/// One headed group of Settings rows. `header == nil` is the un-headed first group.
public struct SettingsGroup: Equatable, Sendable {
    public let header: String?
    public let sections: [SettingsSection]
    public init(header: String?, sections: [SettingsSection]) {
        self.header = header
        self.sections = sections
    }
}

/// The Settings screen layout, top to bottom (below the in-session Session section).
/// Each `SettingsSection` appears exactly once.
public enum SettingsLayout {
    public static let groups: [SettingsGroup] = [
        SettingsGroup(header: nil, sections: [.appearance, .terminal]),
        SettingsGroup(header: "Input", sections: [.keybar, .macros, .keyboard]),
        SettingsGroup(header: "Connections", sections: [.defaults, .sshKeys, .knownHosts]),
        SettingsGroup(header: "Privacy", sections: [.privacy]),
        SettingsGroup(header: "Help", sections: [.tips, .about]),
        // Last, under its own heading: logging and streaming are troubleshooting tools.
        SettingsGroup(header: "Developer", sections: [.diagnostics]),
        // The bottom of the root, where a reset is expected; the screen it pushes
        // is disabled while a session is open.
        SettingsGroup(header: nil, sections: [.eraseAllData]),
    ]
}
