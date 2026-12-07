// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import QuartzCore
import SemicolynKit
import SwiftTerm
import UIKit

/// The space-bar trackpad (long-press the keyboard's space bar) for one terminal:
/// adapts SwiftTerm's floating-cursor callbacks to the pure `TrackpadStepper`, reads
/// the Settings speed at the start of each gesture, and plays a throttled keyboard
/// click per step (honoring the iOS Keyboard Feedback setting). Thin wiring only:
/// the mapping and throttle decisions live in SemicolynKit.
@MainActor
final class TrackpadCursorController: TerminalFloatingCursorStepper {
    private var stepper = TrackpadStepper()
    private var lastTick: Double?

    func floatingCursorBegan(at point: CGPoint) {
        let stored = UserDefaults.standard.object(forKey: TrackpadSpeed.defaultsKey) as? Double
        let speed = TrackpadSpeed.resolve(stored: stored)
        stepper = TrackpadStepper(speed: speed)
        stepper.begin(x: Double(point.x), y: Double(point.y), t: CACurrentMediaTime())
        lastTick = nil
        DebugLog.shared.log(.input, "trackpad:begin speed=\(speed)")
    }

    func floatingCursorMoved(to point: CGPoint, allowsVertical: Bool) -> (cols: Int, rows: Int) {
        let steps = stepper.move(x: Double(point.x), y: Double(point.y),
                                 t: CACurrentMediaTime(), allowsVertical: allowsVertical)
        return (steps.cols, steps.rows)
    }

    func floatingCursorDidStep() {
        let now = CACurrentMediaTime()
        guard TrackpadSpeed.shouldTick(now: now, lastTick: lastTick) else { return }
        lastTick = now
        InputClickFeedback.play()
    }

    func floatingCursorEnded() {
        stepper.end()
        DebugLog.shared.log(.input, "trackpad:end")
    }
}
