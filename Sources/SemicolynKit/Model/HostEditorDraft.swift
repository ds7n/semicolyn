// Sources/SemicolynKit/Model/HostEditorDraft.swift
// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// Everything the host editor lets the user change, captured when the form opens so
/// Cancel and swipe-down can tell whether anything was touched.
public struct HostEditorSnapshot: Equatable, Sendable {
    public var host: Host
    /// Whether "Save a password" is on.
    public var usePassword: Bool
    /// A newly typed password not yet saved ("" when none).
    public var passwordText: String

    public init(host: Host, usePassword: Bool, passwordText: String = "") {
        self.host = host
        self.usePassword = usePassword
        self.passwordText = passwordText
    }
}

extension HostEditorSnapshot {
    /// The starting state of the New Host form, optionally pre-filled from `template`
    /// (Duplicate). The form's working host and this snapshot are the same value, so an
    /// untouched form compares clean.
    public static func forNewHost(template: Host? = nil, id: UUID = UUID()) -> HostEditorSnapshot {
        HostEditorSnapshot(host: template ?? Host(id: id, label: "", hostName: ""), usePassword: false)
    }

    /// The starting state of the editor for an existing host: "Save a password" is on
    /// when the host has a saved password.
    public static func forEditing(_ host: Host) -> HostEditorSnapshot {
        HostEditorSnapshot(host: host, usePassword: host.passwordRef.value != nil)
    }
}

/// True when `current` differs from the `initial` snapshot taken when the editor
/// opened. An untouched form (new or existing) has no changes, so Cancel closes it
/// without a prompt; a typed password counts.
public func hostEditorHasChanges(initial: HostEditorSnapshot, current: HostEditorSnapshot) -> Bool {
    initial != current
}

/// What the Auth section's password row shows.
public enum PasswordRowState: Equatable, Sendable {
    /// "Save a password" is off.
    case off
    /// A password is already saved and nothing new was typed: show "Password saved"
    /// with Change and Remove.
    case saved
    /// A field to type the password into.
    case entering
    /// The toggle is on but the field is empty, so nothing would be saved.
    case enteringEmpty
}

/// The password row state for a host. `hasSavedPassword` is a stored password
/// reference, `changing` is set after tapping Change.
public func passwordRowState(usePassword: Bool, hasSavedPassword: Bool, changing: Bool,
                             text: String) -> PasswordRowState {
    guard usePassword else { return .off }
    if hasSavedPassword && !changing && text.isEmpty { return .saved }
    return text.isEmpty ? .enteringEmpty : .entering
}
