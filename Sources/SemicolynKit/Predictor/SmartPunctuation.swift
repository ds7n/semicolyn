// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only

/// What one typed chunk did to a pending auto-space.
public enum AutoSpaceAction: Equatable, Sendable {
    /// Nothing was pending (or the chunk was empty).
    case none
    /// The chunk was one retracting mark: a DEL was sent before it.
    case retracted
    /// Prose: the space moved after the mark (DEL, mark, space), as phone keyboards do.
    /// The new space stays pending, so `?!` and `...` keep joining the word.
    case swapped
    /// The chunk was a key that keeps the space; the retraction is dropped.
    case kept
    /// The chunk was a terminal report (not a key); the retraction stays pending.
    case reportPassedThrough
}

/// The auto-space a chip tap typed, pending retraction by the very next key (D1, D1a,
/// D1b): on a prose line `word ` + `.` becomes `word. ` (the space moves after the mark),
/// on a command line `word ` + `,` becomes `word,`. Pure; the App owns one per connection and runs
/// every typed chunk through ``bytes(for:)``.
public struct AutoSpaceRetraction: Equatable, Sendable {
    /// The marks that retract the space on a prose line.
    public static let proseMarks: Set<UInt8> = Set(".,;:!?)".utf8)
    /// The marks that retract it on a command line: `.`, `!` and `?` keep the space there
    /// (`git add .`, `sudo !!`, `ls foo ?`).
    public static let commandMarks: Set<UInt8> = Set(",;:)".utf8)
    /// The longest chunk read as a terminal report.
    static let maxReportBytes = 64
    /// The prose marks the space moves after; `)` only retracts, so `(word)` stays closed.
    public static let swapMarks: Set<UInt8> = Set(".,;:!?".utf8)
    /// The marks that act on the pending space now; empty while nothing is pending.
    private var marks: Set<UInt8> = []
    /// True when armed on a prose line: ``swapMarks`` swap instead of retracting.
    private var swaps = false

    /// True while a chip's auto-space is pending.
    public var isArmed: Bool { !marks.isEmpty }

    public init() {}

    /// Arms after a chip edit that ended with the auto-space. `lineKind` is the kind of the
    /// line after the edit: on `.prose` and `.undecided` (one word typed, not a known tool)
    /// lines the space moves after `. , ; : ! ?` and is dropped before `)`; on `.command`
    /// lines it is dropped before `, ; : )` only.
    public mutating func arm(lineKind: LineKind) {
        swaps = lineKind != .command
        marks = swaps ? Self.proseMarks : Self.commandMarks
    }

    /// Drops any pending retraction.
    public mutating func disarm() { marks = []; swaps = false }

    /// The bytes to send for one typed chunk. Unarmed or empty: the chunk, `.none`. Armed:
    /// on a prose line one of ``swapMarks`` gives `[0x7f, mark, 0x20]`, `.swapped`, still
    /// armed; otherwise exactly one retracting mark gives `[0x7f, mark]`, `.retracted`; a
    /// terminal report (``isTerminalReport(_:)``) passes through, `.reportPassedThrough`, still armed;
    /// anything else passes through, `.kept`. Both of the latter but the report disarm.
    public mutating func bytes(for chunk: [UInt8]) -> (bytes: [UInt8], action: AutoSpaceAction) {
        guard isArmed, !chunk.isEmpty else { return (chunk, .none) }
        if isTerminalReport(chunk) { return (chunk, .reportPassedThrough) }
        let pending = marks
        marks = []
        guard chunk.count == 1, pending.contains(chunk[0]) else { swaps = false; return (chunk, .kept) }
        if swaps, Self.swapMarks.contains(chunk[0]) {
            marks = pending
            return ([0x7f, chunk[0], 0x20], .swapped)
        }
        swaps = false
        return ([0x7f, chunk[0]], .retracted)
    }
}

/// True when `chunk` is exactly one complete terminal report of at most 64 bytes, which
/// the terminal sends on its own (not a key): a CSI ending in `c` (DA), `R` (CPR), `n`
/// (DSR), `t` (window report) or `y` (DECRPM), a focus report (`ESC [ I`, `ESC [ O`), or an
/// OSC (`ESC ]`) or DCS (`ESC P`) string ended by BEL or ST. Cursor keys and mouse reports
/// are keys.
func isTerminalReport(_ chunk: [UInt8]) -> Bool {
    guard chunk.count >= 3, chunk.count <= AutoSpaceRetraction.maxReportBytes, chunk[0] == 0x1b else {
        return false
    }
    let body = chunk[2...]
    switch chunk[1] {
    case UInt8(ascii: "["):
        guard let final = body.last else { return false }
        let params = body.dropLast()
        if params.isEmpty, final == UInt8(ascii: "I") || final == UInt8(ascii: "O") { return true }
        guard params.allSatisfy({ (0x20...0x3f).contains($0) }) else { return false }
        return Set("cRnty".utf8).contains(final)
    case UInt8(ascii: "]"), UInt8(ascii: "P"):
        let content: ArraySlice<UInt8>
        if body.last == 0x07 {
            content = body.dropLast()
        } else if body.count >= 2, body.suffix(2).elementsEqual([0x1b, UInt8(ascii: "\\")]) {
            content = body.dropLast(2)
        } else {
            return false
        }
        return !content.contains(0x1b) && !content.contains(0x07)
    default:
        return false
    }
}
