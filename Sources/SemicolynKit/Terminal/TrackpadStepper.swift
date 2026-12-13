// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// The space-bar trackpad speed setting (Settings > Keyboard & Shortcuts > Trackpad speed): a
/// multiplier on the stepper's gain. Stored as a `Double` under `defaultsKey`.
public enum TrackpadSpeed {
    /// The UserDefaults key the App stores the multiplier under.
    public static let defaultsKey = "trackpadSpeed"
    /// Slowest allowed multiplier.
    public static let minimum: Double = 0.5
    /// Fastest allowed multiplier.
    public static let maximum: Double = 2.0
    /// The shipped multiplier.
    public static let `default`: Double = 1.0

    /// `value` clamped to `minimum...maximum`; a non-finite value (NaN, infinity,
    /// a corrupt stored setting) yields `default`.
    public static func clamped(_ value: Double) -> Double {
        guard value.isFinite else { return `default` }
        return min(maximum, max(minimum, value))
    }

    /// The multiplier to use for a stored setting: `default` when nothing is stored
    /// (UserDefaults reads a missing Double as 0, which must not mean "slowest"),
    /// otherwise the stored value clamped.
    public static func resolve(stored: Double?) -> Double {
        guard let stored else { return `default` }
        return clamped(stored)
    }

    /// Shortest gap (seconds) between two per-cell feedback ticks, so a fast slide
    /// that moves many cells per frame does not turn into a continuous buzz.
    public static let minimumTickInterval: Double = 0.03

    /// Whether a per-cell feedback tick may play at `now`, given the time of the last
    /// tick (`nil` = none yet this gesture).
    public static func shouldTick(now: Double, lastTick: Double?) -> Bool {
        guard let lastTick else { return true }
        return now - lastTick >= minimumTickInterval
    }
}

/// Whole cursor steps to send for one trackpad update: +cols = Right, -cols = Left,
/// +rows = Down, -rows = Up. At most one of the two is non-zero (axis lock).
public struct TrackpadSteps: Equatable, Sendable {
    public let cols: Int
    public let rows: Int
    public init(cols: Int, rows: Int) {
        self.cols = cols
        self.rows = rows
    }
    /// No movement.
    public static let none = TrackpadSteps(cols: 0, rows: 0)
}

/// Turns iOS floating-cursor (long-press space bar) positions into arrow-key steps.
///
/// Replaces SwiftTerm's fixed one-cell-per-5pt mapping with:
/// - **velocity-based gain**: slow slides move one cell per `slowPointsPerCell`
///   (precise); faster slides ramp the gain up to `maxGain` times that (reach);
/// - **speed setting**: the whole gain is multiplied by `speed` (``TrackpadSpeed``);
/// - **dead zone**: nothing moves until the finger is `deadZone` points from where
///   the trackpad began, so starting the long-press never nudges the cursor;
/// - **remainder carry**: fractional cells accumulate across updates instead of
///   being dropped, and reversing direction discards the fraction left over from
///   the old direction;
/// - **axis lock**: horizontal only unless `allowsVertical` (full-screen apps); when
///   vertical is allowed, the axis is picked when leaving the dead zone and switches
///   only after `axisSwitchDistance` points of clearly perpendicular travel.
///
/// Pure value type with no UIKit; the App feeds it points and timestamps.
public struct TrackpadStepper: Sendable {
    /// Points of finger travel per cell at the slowest gain and `speed` 1.
    public static let slowPointsPerCell: Double = 14
    /// Points of finger travel per row at the slowest gain and `speed` 1 (rows are
    /// taller than cells, so a row needs more travel).
    public static let slowPointsPerRow: Double = 24
    /// Gain at or above `fastVelocity` (multiplies the slow rate).
    public static let maxGain: Double = 4
    /// Velocity (points/second) at or below which the gain is 1.
    public static let slowVelocity: Double = 80
    /// Velocity (points/second) at or above which the gain is `maxGain`.
    public static let fastVelocity: Double = 700
    /// Distance (points) from the start point before any step fires.
    public static let deadZone: Double = 10
    /// Perpendicular travel (points) needed to switch the locked axis.
    public static let axisSwitchDistance: Double = 24
    /// Weight of the newest sample in the smoothed velocity (exponential average).
    public static let velocitySmoothing: Double = 0.5

    private enum Axis: Equatable, Sendable { case horizontal, vertical }

    private let speed: Double
    private var origin: (x: Double, y: Double)?
    private var last: (x: Double, y: Double, t: Double)?
    private var leftDeadZone = false
    private var axis: Axis = .horizontal
    private var velocity: Double = 0
    private var accCols: Double = 0
    private var accRows: Double = 0
    /// Perpendicular and on-axis travel since the last axis decision or step.
    private var perpendicularTravel: Double = 0
    private var onAxisTravel: Double = 0

    /// A stepper using `speed` (clamped by ``TrackpadSpeed/clamped(_:)``).
    public init(speed: Double = TrackpadSpeed.default) {
        self.speed = TrackpadSpeed.clamped(speed)
    }

    /// The gain for a smoothed velocity in points/second: 1 at or below
    /// `slowVelocity`, `maxGain` at or above `fastVelocity`, linear between.
    public static func gain(forVelocity v: Double) -> Double {
        guard v > slowVelocity else { return 1 }
        guard v < fastVelocity else { return maxGain }
        let progress = (v - slowVelocity) / (fastVelocity - slowVelocity)
        return 1 + (maxGain - 1) * progress
    }

    /// Start a trackpad gesture at `(x, y)` at time `t` (seconds). Resets all state.
    public mutating func begin(x: Double, y: Double, t: Double) {
        origin = (x, y)
        last = (x, y, t)
        leftDeadZone = false
        axis = .horizontal
        velocity = 0
        accCols = 0
        accRows = 0
        perpendicularTravel = 0
        onAxisTravel = 0
    }

    /// The steps to send for the finger now at `(x, y)` at time `t`. Returns
    /// ``TrackpadSteps/none`` before ``begin(x:y:t:)``, inside the dead zone, or while
    /// the accumulated travel is under one whole step. Vertical steps are only ever
    /// produced when `allowsVertical` is true.
    public mutating func move(x: Double, y: Double, t: Double, allowsVertical: Bool) -> TrackpadSteps {
        guard let origin, let prev = last else { return .none }
        let dx = x - prev.x
        let dy = y - prev.y
        let dt = t - prev.t
        last = (x, y, t)

        let distance = (dx * dx + dy * dy).squareRoot()
        if dt > 0 {
            let sample = distance / dt
            velocity = Self.velocitySmoothing * sample + (1 - Self.velocitySmoothing) * velocity
        }

        if !leftDeadZone {
            let ox = x - origin.x, oy = y - origin.y
            guard (ox * ox + oy * oy).squareRoot() >= Self.deadZone else { return .none }
            leftDeadZone = true
            axis = (allowsVertical && abs(oy) > abs(ox)) ? .vertical : .horizontal
            // The dead-zone travel itself never counts toward steps.
            return .none
        }

        if !allowsVertical { axis = .horizontal }
        updateAxis(dx: dx, dy: dy, allowsVertical: allowsVertical)

        let gain = Self.gain(forVelocity: velocity) * speed
        switch axis {
        case .horizontal:
            accCols = Self.accumulate(accCols, delta: dx * gain / Self.slowPointsPerCell)
            let whole = Int(accCols.rounded(.towardZero))
            accCols -= Double(whole)
            if whole != 0 { perpendicularTravel = 0; onAxisTravel = 0 }
            return TrackpadSteps(cols: whole, rows: 0)
        case .vertical:
            accRows = Self.accumulate(accRows, delta: dy * gain / Self.slowPointsPerRow)
            let whole = Int(accRows.rounded(.towardZero))
            accRows -= Double(whole)
            if whole != 0 { perpendicularTravel = 0; onAxisTravel = 0 }
            return TrackpadSteps(cols: 0, rows: whole)
        }
    }

    /// End the gesture; later ``move(x:y:t:allowsVertical:)`` calls return none.
    public mutating func end() {
        origin = nil
        last = nil
    }

    /// Adds `delta` to `acc`, first discarding a fraction left over from the
    /// opposite direction so a reversal starts from zero.
    private static func accumulate(_ acc: Double, delta: Double) -> Double {
        if (acc > 0 && delta < 0) || (acc < 0 && delta > 0) { return delta }
        return acc + delta
    }

    /// Switches the locked axis after `axisSwitchDistance` of perpendicular travel
    /// that outweighs the on-axis travel over the same stretch.
    private mutating func updateAxis(dx: Double, dy: Double, allowsVertical: Bool) {
        guard allowsVertical else { return }
        let (along, across) = axis == .horizontal ? (abs(dx), abs(dy)) : (abs(dy), abs(dx))
        onAxisTravel += along
        perpendicularTravel += across
        guard perpendicularTravel >= Self.axisSwitchDistance,
              perpendicularTravel > onAxisTravel else { return }
        axis = axis == .horizontal ? .vertical : .horizontal
        accCols = 0
        accRows = 0
        perpendicularTravel = 0
        onAxisTravel = 0
    }
}
