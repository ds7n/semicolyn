// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only

/// What a chip tap sends: `backspaces` DELs followed by `text`.
public struct AcceptanceEdit: Equatable, Sendable {
    public let backspaces: Int
    public let text: String

    public init(backspaces: Int, text: String) {
        self.backspaces = backspaces
        self.text = text
    }

    /// True when the edit ends with the space ``acceptanceEdit(for:line:)`` appends after a
    /// word (not after `/` or `=`), which a following punctuation mark may retract.
    public var endsWithAutoSpace: Bool { text.hasSuffix(" ") }
}

/// The edit for accepting `suggestion` against the current `line`, or nil when the chip no
/// longer applies (line moved on, trailing punctuation, nothing to add or correct). Pure.
public func acceptanceEdit(for suggestion: Suggestion, line: String) -> AcceptanceEdit? {
    let token = lineContext(line: line, isKnownTool: { _ in false }).currentToken
    let shape = lookupWord(fromToken: token)
    guard shape.trailing.isEmpty else { return nil }
    let typed = shape.word
    let text = suggestion.text
    guard !text.isEmpty else { return nil }
    let space = (text.hasSuffix("/") || text.hasSuffix("=")) ? "" : " "

    switch suggestion.kind {
    case .completion:
        if text.hasPrefix(typed) {
            let suffix = String(text.dropFirst(typed.count))
            return suffix.isEmpty ? nil : AcceptanceEdit(backspaces: 0, text: suffix + space)
        }
        guard text.lowercased().hasPrefix(typed.lowercased()) else { return nil }
        return AcceptanceEdit(backspaces: typed.count, text: text + space)
    case .correction:
        guard !typed.isEmpty else { return nil }
        return AcceptanceEdit(backspaces: typed.count, text: text + space)
    case .nextWord:
        let lead = typed.isEmpty ? "" : " "
        return AcceptanceEdit(backspaces: 0, text: lead + text + space)
    }
}

/// Keystrokes the user avoided by tapping instead of typing: the edit's length minus the tap.
public func keystrokesSaved(_ edit: AcceptanceEdit) -> Int {
    edit.backspaces + edit.text.count - 1
}

/// Minimum width (pt) of one suggestion slot; below it the strip drops to 3 slots.
public let suggestionSlotMinWidth: Double = 90

/// How many equal-width suggestion slots fit in `width` (the space left for slots, after
/// padding and the eraser): 4 when each of four slots gets at least `suggestionSlotMinWidth`,
/// else 3. Pure.
public func suggestionSlotCount(width: Double) -> Int {
    width / 4 >= suggestionSlotMinWidth ? 4 : 3
}

/// The suggestion strip's fixed geometry (pt).
public enum PredictorStripLayout {
    /// The strip's constant row height.
    public static let rowHeight: Double = 34
    /// Padding before the first slot (the slots end at the eraser, with none after).
    public static let leadingPadding: Double = 8
    /// The forget-last-line control's touch width: the full 44 pt target, with its glyph
    /// centred so a clear gap separates it from the last suggestion.
    public static let eraserWidth: Double = 44

    /// The width left for suggestion slots in a strip `stripWidth` wide; the eraser takes
    /// its width only while it is shown (suggestions present).
    public static func slotWidth(stripWidth: Double, eraserShown: Bool) -> Double {
        stripWidth - leadingPadding - (eraserShown ? eraserWidth : 0)
    }
}

/// The narrowest a filled suggestion slot may get (pt): the iOS minimum touch target.
public let suggestionSlotFloorWidth: Double = 44

/// The width of each of `count` suggestion slots in `available` pt.
///
/// `ideal` holds each filled slot's natural width (its word plus padding), in slot order;
/// slots past `ideal.count` are empty. Rule:
/// 1. When every word fits an equal share, the slots stay equal (a stable strip).
/// 2. Otherwise a long word borrows from shorter neighbours: each filled slot needs its
///    natural width (never under `suggestionSlotFloorWidth`), an empty slot needs nothing,
///    and the space left over is shared equally.
/// 3. When the needs together exceed `available`, the widest slots are capped at one common
///    width (the narrow ones keep their need) so the total is exactly `available`; only the
///    capped words truncate.
///
/// Garbage input is defensive: a non-finite or negative ideal counts as 0; `count` below
/// `ideal.count` is raised to it; a non-positive or non-finite `available` gives all zeros.
/// The widths always sum to `available` when it is positive. Pure.
public func suggestionSlotWidths(ideal: [Double], count: Int, available: Double) -> [Double] {
    let n = max(count, ideal.count)
    guard n > 0 else { return [] }
    guard available.isFinite, available > 0 else { return Array(repeating: 0, count: n) }
    let share = available / Double(n)
    let natural = ideal.map { $0.isFinite && $0 > 0 ? $0 : 0 }
    if natural.allSatisfy({ $0 <= share }) {
        return Array(repeating: share, count: n)
    }
    let floor = min(suggestionSlotFloorWidth, share)
    let need = (0..<n).map { i in i < natural.count ? max(natural[i], floor) : 0 }
    let total = need.reduce(0, +)
    if total <= available {
        let extra = (available - total) / Double(n)
        return need.map { $0 + extra }
    }
    // The cap is never below the equal share (a smaller cap could not fill `available`),
    // so a capped slot is never narrower than it would be in an equal strip.
    let cap = _commonCap(need: need, available: available)
    return need.map { min($0, cap) }
}

/// The width `c` with `sum(min(need, c)) == available`, for `sum(need) > available`
/// (water-filling: the narrowest needs are met in full, the rest share what is left).
private func _commonCap(need: [Double], available: Double) -> Double {
    let sorted = need.sorted()
    var remaining = available
    for (i, value) in sorted.enumerated() {
        let slotsLeft = Double(sorted.count - i)
        if value * slotsLeft >= remaining { return remaining / slotsLeft }
        remaining -= value
    }
    return sorted.last ?? 0
}

/// The slot index a tap should accept, or nil when the touched slot no longer holds the
/// word that was pressed (the strip refreshed between touch-down and release). Pure.
public func acceptedSuggestionIndex(pressed: String, index: Int, current: [String]) -> Int? {
    guard current.indices.contains(index), current[index] == pressed else { return nil }
    return index
}

/// True when a refresh result is newer than the last one applied (seq 0 means unsequenced).
public func shouldApplyRefresh(seq: Int, lastApplied: Int) -> Bool {
    seq == 0 || seq > lastApplied
}
