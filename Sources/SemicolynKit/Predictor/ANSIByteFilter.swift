// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only

/// A streaming terminal escape-sequence stripper for raw output bytes.
///
/// Unlike ``stripANSI(_:)`` (a whole-`String` helper) this keeps state across
/// calls, so a sequence split over two network chunks is still removed, and it
/// buffers nothing: bytes of a sequence are consumed as they arrive and every
/// other byte is emitted unchanged. It is deliberately forgiving so a hostile or
/// truncated stream cannot swallow output indefinitely:
///
/// - CSI (`ESC [`, parameter and intermediate bytes, final byte `0x40...0x7e`):
///   a byte below `0x20` (other than ESC) aborts the sequence and is emitted.
/// - OSC (`ESC ]`) and string sequences (`ESC P`, `ESC X`, `ESC ^`, `ESC _`) end at
///   BEL, `ESC \`, or LF (the LF is emitted).
/// - Any other ESC: the ESC, intermediate bytes `0x20...0x2f`, one final byte.
/// - A new ESC inside an unfinished sequence (string sequences included, unless
///   it forms `ESC \`) starts a fresh one.
public struct ANSIByteFilter: Sendable, Equatable {
    private enum State: Sendable, Equatable {
        case ground
        case escape          // saw ESC
        case escapeIntermediate
        case csi(PrivateModes)
        case string          // inside OSC / DCS / SOS / PM / APC
        case stringEscape    // ESC seen inside a string (maybe `ESC \`)
    }

    /// What an open CSI's parameters say so far, carried across chunks: whether it is a
    /// private (`?`) sequence that names a mode moving the cursor.
    private struct PrivateModes: Sendable, Equatable {
        private var isPrivate = false
        private var number = 0
        private var sawJump = false

        /// Modes whose set or reset homes or restores the cursor or switches screens:
        /// column width (3), origin (6), alternate screen (47, 1047, 1049), save/restore
        /// cursor (1048). Visibility (25), bracketed paste and the like are not here.
        private static let jumpModes: Set<Int> = [3, 6, 47, 1047, 1048, 1049]

        mutating func take(_ b: UInt8) {
            switch b {
            case UInt8(ascii: "?"): isPrivate = true
            case UInt8(ascii: "0")...UInt8(ascii: "9"):
                number = min(number * 10 + Int(b - UInt8(ascii: "0")), 100_000)
            default:                                           // `;` ends one parameter
                sawJump = isJump
                number = 0
            }
        }

        /// The parameters read so far name a cursor-moving private mode.
        var isJump: Bool { sawJump || (isPrivate && Self.jumpModes.contains(number)) }
    }

    private var state: State = .ground

    public init() {}

    /// Returns `bytes` with escape sequences removed, advancing the carried state.
    /// With a `jumpMarker`, that byte replaces each sequence after which the next text may
    /// not sit right behind the text before it (see ``isJump(csiFinal:modes:)``).
    public mutating func filter(_ bytes: [UInt8], jumpMarker: UInt8? = nil) -> [UInt8] {
        var out: [UInt8] = []
        out.reserveCapacity(bytes.count)
        for b in bytes { step(b, jumpMarker: jumpMarker, into: &out) }
        return out
    }

    /// CSI sequences that move the cursor or the rows under it (relative, absolute, tab,
    /// restore, scroll-region home, line insert/delete, scroll, some private modes), plus
    /// REP (`b`), which prints characters this filter does not see.
    private static func isJump(csiFinal b: UInt8, modes: PrivateModes) -> Bool {
        switch b {
        case UInt8(ascii: "h"), UInt8(ascii: "l"): return modes.isJump
        case UInt8(ascii: "L"), UInt8(ascii: "M"), UInt8(ascii: "S"), UInt8(ascii: "T"): return true
        case UInt8(ascii: "A")...UInt8(ascii: "I"), UInt8(ascii: "Z"), UInt8(ascii: "`"),
             UInt8(ascii: "a"), UInt8(ascii: "b"), UInt8(ascii: "d"), UInt8(ascii: "e"),
             UInt8(ascii: "f"), UInt8(ascii: "r"), UInt8(ascii: "u"): return true
        default: return false
        }
    }

    /// Two-byte escapes that move the cursor: restore (`8`), index (`D`), next line (`E`),
    /// reverse index (`M`), full reset (`c`).
    private static func isJump(escapeFinal b: UInt8) -> Bool {
        switch b {
        case UInt8(ascii: "8"), UInt8(ascii: "D"), UInt8(ascii: "E"), UInt8(ascii: "M"),
             UInt8(ascii: "c"): return true
        default: return false
        }
    }

    private mutating func step(_ b: UInt8, jumpMarker: UInt8?, into out: inout [UInt8]) {
        if state == .stringEscape {
            // `ESC \` ends the string; any other byte re-dispatches as if it
            // followed a bare ESC (so `ESC [` starts a CSI inside an open string).
            if b == UInt8(ascii: "\\") { state = .ground; return }
            state = .escape
        }
        switch state {
        case .ground:
            if b == 0x1b { state = .escape } else { out.append(b) }
        case .escape:
            switch b {
            case 0x1b: break                                   // restart, stay
            case UInt8(ascii: "["): state = .csi(PrivateModes())
            case UInt8(ascii: "]"), UInt8(ascii: "P"), UInt8(ascii: "X"),
                 UInt8(ascii: "^"), UInt8(ascii: "_"): state = .string
            case 0x20...0x2f: state = .escapeIntermediate
            case 0x00...0x1f: state = .ground; out.append(b)   // control aborts
            default:                                           // the one final byte
                state = .ground
                if let jumpMarker, Self.isJump(escapeFinal: b) { out.append(jumpMarker) }
            }
        case .escapeIntermediate:
            switch b {
            case 0x1b: state = .escape
            case 0x20...0x2f: break
            case 0x00...0x1f: state = .ground; out.append(b)
            default: state = .ground
            }
        case .csi(var modes):
            switch b {
            case 0x1b: state = .escape
            case 0x20...0x3f:                                  // parameter / intermediate
                modes.take(b)
                state = .csi(modes)
            case 0x40...0x7e:                                  // final
                state = .ground
                if let jumpMarker, Self.isJump(csiFinal: b, modes: modes) { out.append(jumpMarker) }
            default: state = .ground; out.append(b)            // control or non-ASCII aborts
            }
        case .string:
            switch b {
            case 0x07: state = .ground
            case 0x1b: state = .stringEscape
            case 0x0a: state = .ground; out.append(b)
            default: break
            }
        case .stringEscape:
            break   // handled before the switch
        }
    }
}
