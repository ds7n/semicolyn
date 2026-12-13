// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only

/// The built-in widgets the compact (hardware-keyboard) keybar may show.
private let compactKeybarBuiltins: Set<KeybarSlot> = [.escPill, .pad, .modifier, .tab]

/// The slots shown on the compact keybar when a hardware keyboard is connected:
/// the built-in widgets (Esc pill · Pad · Modifier · Tab) from each fixed region,
/// kept on their own side and in their existing order. Middle (scroll) slots and
/// non-built-ins are dropped (external-keyboard spec "Keybar behavior").
public func compactKeybarSlots(left: [KeybarSlot], right: [KeybarSlot]) -> (left: [KeybarSlot], right: [KeybarSlot]) {
    (left.filter { compactKeybarBuiltins.contains($0) },
     right.filter { compactKeybarBuiltins.contains($0) })
}

/// What the compact bar draws: the built-ins on each side and, while Fn is engaged, the
/// F1 to F12 keys between them.
public struct CompactKeybarContent: Equatable, Sendable {
    public let left: [KeybarSlot]
    public let right: [KeybarSlot]
    /// The F-keys to scroll between the two sides; empty unless Fn is on the bar and engaged.
    public let center: [KeybarScrollItem]
}

/// The compact bar for `layout`. As `compactKeybarSlots`, plus the Fn key when the user
/// has it on their bar (any region): it leads the right-hand side, and while it is
/// engaged the F-keys fill the middle, so a keyboard with no function row can still
/// send F1 to F12. A bar with no Fn key keeps none (the user removed it).
public func compactKeybarContent(layout: KeybarLayout, fnEngaged: Bool) -> CompactKeybarContent {
    let sides = compactKeybarSlots(left: layout.left, right: layout.right)
    guard layout.allSlots.contains(.fn) else {
        return CompactKeybarContent(left: sides.left, right: sides.right, center: [])
    }
    let center: [KeybarScrollItem] = fnEngaged ? (1...12).map { .fkey($0) } : []
    return CompactKeybarContent(left: sides.left, right: [.fn] + sides.right, center: center)
}
