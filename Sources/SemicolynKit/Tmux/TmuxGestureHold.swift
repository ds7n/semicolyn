// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only

/// Gestures made while the tmux control connection is not ready (the moment after a
/// resume or a network change, while SSH signs in again) are held, not lost: they run
/// in order once it is ready, or are dropped after `holdSeconds` so a late connection
/// never replays a stale swipe. Pure: the caller passes the clock.
public struct TmuxGestureHold<Item> {
    /// How long a gesture may wait for the control connection.
    public static var holdSeconds: Double { 2 }
    /// The most gestures held at once; past it the oldest is dropped.
    public static var capacity: Int { 8 }

    private var held: [(at: Double, item: Item)] = []

    public init() {}

    /// How many gestures are waiting.
    public var count: Int { held.count }

    /// Holds `item`, made at `now`. Returns how many older gestures were dropped to
    /// make room (0 or 1).
    @discardableResult
    public mutating func hold(_ item: Item, at now: Double) -> Int {
        held.append((now, item))
        guard held.count > Self.capacity else { return 0 }
        held.removeFirst()
        return 1
    }

    /// The connection is ready: every gesture still within `holdSeconds` of `now`, in
    /// the order made. Empties the hold.
    public mutating func release(at now: Double) -> [Item] {
        defer { held = [] }
        return held.filter { now - $0.at <= Self.holdSeconds }.map(\.item)
    }

    /// Drops the gestures older than `holdSeconds` at `now`; returns how many.
    public mutating func expire(at now: Double) -> Int {
        let before = held.count
        held.removeAll { now - $0.at > Self.holdSeconds }
        return before - held.count
    }

    /// Drops everything (the session ended); returns how many.
    @discardableResult
    public mutating func clear() -> Int {
        defer { held = [] }
        return held.count
    }
}
