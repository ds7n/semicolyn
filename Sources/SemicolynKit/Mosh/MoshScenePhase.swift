// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// The app's scene phase as far as a Mosh suspend cares (SwiftUI's `ScenePhase`,
/// without SwiftUI).
public enum AppScenePhase: String, Equatable, Sendable {
    case active, inactive, background
}

/// Counts the system prompts the app itself raised (Face ID / Touch ID / passcode)
/// that are on screen now. iOS makes the app `.inactive` while one is up; that is the
/// app asking the user something, not the user leaving, so `moshPhaseAction` does not
/// suspend the session for it.
public struct AppRaisedPromptCounter: Equatable, Sendable {
    /// Prompts raised and not yet answered.
    public private(set) var open = 0

    public init() {}

    /// A prompt is about to be shown.
    public mutating func begin() { open += 1 }

    /// A prompt was answered, cancelled or failed. Never goes below zero.
    public mutating func end() { open = max(0, open - 1) }

    /// True while at least one app-raised prompt is up.
    public var isActive: Bool { open > 0 }
}

/// Why a live Mosh session is kept running on a move away from the foreground.
public enum MoshKeepRunningReason: String, Equatable, Sendable {
    /// The `.inactive` came from a prompt the app raised itself (Face ID for a key):
    /// suspending would tear down the session the prompt is signing in for.
    case appRaisedPrompt
    /// The session has no resume record yet (a first connect saves it at its first
    /// frame): a suspend could only abandon the connect (the re-home would find
    /// nothing). The connect keeps going and its watchdog or end decides, visibly.
    case noResumeRecord
}

/// What a scene-phase change does to a live Mosh session.
public enum MoshPhaseAction: Equatable, Sendable {
    /// Not a move away from the foreground: nothing to do.
    case none
    /// Suspend it (SUSPEND, never QUIT), save its state, and re-home on return.
    case suspend
    /// Leave it running, for `reason`.
    case keepRunning(MoshKeepRunningReason)
}

extension MoshPhaseAction: CustomStringConvertible {
    /// For the decision log: `none`, `suspend`, `keepRunning(<reason>)`.
    public var description: String {
        switch self {
        case .none: return "none"
        case .suspend: return "suspend"
        case .keepRunning(let reason): return "keepRunning(\(reason.rawValue))"
        }
    }
}

/// Decide what the scene moving from `old` to `new` does to a live Mosh session.
///
/// Leaving the foreground is `.background`, or `.inactive` straight from `.active`
/// (the app switcher shows the app `.inactive` first, and a force-quit from there
/// gives no time to save at `.background`). Control Center, Notification Center and a
/// call also pass through `.inactive` and are suspended; they re-home on return.
/// - Parameters:
///   - appRaisedPromptActive: a prompt the app raised is on screen
///     (`AppRaisedPromptCounter.isActive`); it keeps an `.inactive` from suspending.
///     `.background` still suspends: the user really left.
///   - resumeRecordSaved: the session has a resume record to come back to: saved at
///     its first frame, or there all along for a re-home of a saved session (cold or
///     foreground), whose own first frame may not have come yet. Without one (a first
///     connect before its first frame) the session keeps running.
public func moshPhaseAction(from old: AppScenePhase, to new: AppScenePhase,
                            appRaisedPromptActive: Bool, resumeRecordSaved: Bool) -> MoshPhaseAction {
    let leaving = new == .background || (new == .inactive && old == .active)
    guard leaving else { return .none }
    guard resumeRecordSaved else { return .keepRunning(.noResumeRecord) }
    if new == .inactive, appRaisedPromptActive { return .keepRunning(.appRaisedPrompt) }
    return .suspend
}
