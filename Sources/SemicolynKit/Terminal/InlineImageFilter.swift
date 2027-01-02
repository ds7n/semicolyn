// SPDX-FileCopyrightText: 2027 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only

/// Size limits for pictures taken from the hidden tmux client.
public enum InlineImageLimits {
    /// The most base64 one picture may have, over all its chunks.
    public static let payloadBytes = 8 * 1024 * 1024
    /// The most control text (`a=T,U=1,...`) one command may have.
    public static let controlBytes = 256
    /// The most terminal cells a picture may cover each way: placeholders cannot
    /// address more (one combining mark per row or column).
    public static let cells = 297
}

/// Takes inline pictures, and nothing else, out of a tmux client's output.
///
/// Mosh drops picture data but keeps the placeholder cells that say where a picture
/// goes, so a second, hidden tmux client receives the data and this filter picks it out.
/// That stream is untrusted: anything running in the session can write to it. So it is
/// never forwarded. A picture is accepted only if it is a kitty graphics command that
/// sends its own pixels (`t=d`: never a file or shared memory on this device) for
/// placeholder display (`U=1`: it cannot draw over the screen or move the cursor), with
/// known keys and a base64 payload. What comes out is a new command built from the parsed
/// values, always quiet (`q=2`), so the terminal never answers into the session.
///
/// A picture comes out whole, once its last chunk arrived: a stream that ends halfway
/// leaves nothing behind in the terminal.
public struct InlineImageFilter: Sendable {
    private enum State {
        case text
        case escape
        /// Inside `ESC _`, before the `G` that makes it a graphics command.
        case command
        case control
        case payload
        /// Saw `ESC` inside a command: `\` ends it, anything else breaks it.
        case commandEscape
    }

    /// The accepted values of a picture's first command.
    private struct Header {
        var format = 32
        var id: UInt32 = 0
        var columns = 0
        var rows = 0
        var placement: UInt32?
        var width: Int?
        var height: Int?
        var compressed = false
    }

    private static let esc: UInt8 = 0x1B

    private let payloadLimit: Int
    private var state = State.text
    private var control: [UInt8] = []
    /// The picture being received: its header, and the payload of every chunk so far.
    private var header: Header?
    private var payload: [UInt8] = []
    /// Where the current chunk starts in `payload`.
    private var chunkStart = 0

    public init(payloadLimit: Int = InlineImageLimits.payloadBytes) {
        self.payloadLimit = payloadLimit
    }

    /// Feeds client output (split anywhere); returns the pictures it completed, each one
    /// command ready for the terminal.
    public mutating func feed(_ bytes: [UInt8]) -> [[UInt8]] {
        var pictures: [[UInt8]] = []
        for byte in bytes {
            switch state {
            case .text:
                if byte == Self.esc { state = .escape }
            case .escape:
                if byte == UInt8(ascii: "_") {
                    state = .command
                } else if byte != Self.esc {
                    state = .text
                }
            case .command:
                if byte == UInt8(ascii: "G") {
                    control = []
                    chunkStart = payload.count
                    state = .control
                } else {
                    state = byte == Self.esc ? .escape : .text
                }
            case .control:
                if byte == Self.esc {
                    state = .commandEscape
                } else if byte == UInt8(ascii: ";") {
                    state = .payload
                } else if Self.isControlText(byte), control.count < InlineImageLimits.controlBytes {
                    control.append(byte)
                } else {
                    reset(to: .text)
                }
            case .payload:
                if byte == Self.esc {
                    state = .commandEscape
                } else if Self.isBase64(byte), payload.count < payloadLimit {
                    payload.append(byte)
                } else {
                    reset(to: .text)
                }
            case .commandEscape:
                if byte == UInt8(ascii: "\\") {
                    state = .text
                    if let picture = endCommand() { pictures.append(picture) }
                } else {
                    reset(to: byte == UInt8(ascii: "_") ? .command : .text)
                }
            }
        }
        return pictures
    }

    /// Drops the picture in progress.
    private mutating func reset(to next: State) {
        state = next
        header = nil
        payload = []
        control = []
        chunkStart = 0
    }

    /// One whole command arrived: starts, continues or completes a picture.
    private mutating func endCommand() -> [UInt8]? {
        guard let keys = Self.parse(control) else {
            reset(to: .text)
            return nil
        }
        let more: Bool
        switch keys[UInt8(ascii: "m")] {
        case nil, "0": more = false
        case "1": more = true
        default:
            reset(to: .text)
            return nil
        }
        if keys[UInt8(ascii: "a")] != nil {
            // A new picture; an unfinished one before it is dropped.
            let chunk = Array(payload[chunkStart...])
            reset(to: .text)
            guard let parsed = Self.header(keys) else { return nil }
            header = parsed
            payload = chunk
        } else {
            guard let header, Self.continues(header, keys) else {
                reset(to: .text)
                return nil
            }
        }
        guard !more, let header else { return nil }
        let picture = payload.isEmpty ? nil : Self.command(header, payload: payload)
        reset(to: .text)
        return picture
    }

    private static func isControlText(_ byte: UInt8) -> Bool {
        switch byte {
        case UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "A")...UInt8(ascii: "Z"),
             UInt8(ascii: "0")...UInt8(ascii: "9"), UInt8(ascii: "="), UInt8(ascii: ","):
            return true
        default:
            return false
        }
    }

    private static func isBase64(_ byte: UInt8) -> Bool {
        switch byte {
        case UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "A")...UInt8(ascii: "Z"),
             UInt8(ascii: "0")...UInt8(ascii: "9"), UInt8(ascii: "+"), UInt8(ascii: "/"), UInt8(ascii: "="):
            return true
        default:
            return false
        }
    }

    /// `k=v,k=v` with one-letter keys, each at most once; nil for anything else.
    private static func parse(_ control: [UInt8]) -> [UInt8: String]? {
        var keys: [UInt8: String] = [:]
        for pair in control.split(separator: UInt8(ascii: ","), omittingEmptySubsequences: false) {
            let pair = Array(pair)
            guard pair.count >= 3, pair[1] == UInt8(ascii: "="), !pair[2...].contains(UInt8(ascii: "=")),
                  keys[pair[0]] == nil else { return nil }
            keys[pair[0]] = String(decoding: pair[2...], as: UTF8.self)
        }
        return keys
    }

    private static let headerKeys = Set("aUqfticrpsvom".utf8)
    private static let continuationKeys = Set("mqi".utf8)

    private static func header(_ keys: [UInt8: String]) -> Header? {
        func text(_ key: Character) -> String? { key.asciiValue.flatMap { keys[$0] } }
        /// A value from 1 to `limit`; nil if missing or out of range.
        func number(_ key: Character, upTo limit: UInt32) -> UInt32? {
            guard let value = text(key).flatMap({ UInt32($0) }), value >= 1, value <= limit else { return nil }
            return value
        }
        let cells = UInt32(InlineImageLimits.cells)
        guard headerKeys.isSuperset(of: keys.keys),
              text("a") == "T", text("U") == "1", (text("t") ?? "d") == "d",
              let id = number("i", upTo: .max),
              let columns = number("c", upTo: cells), let rows = number("r", upTo: cells) else { return nil }
        var header = Header()
        header.id = id
        header.columns = Int(columns)
        header.rows = Int(rows)
        if text("p") != nil {
            guard let placement = number("p", upTo: .max) else { return nil }
            header.placement = placement
        }
        if let compression = text("o") {
            guard compression == "z" else { return nil }
            header.compressed = true
        }
        switch text("f") ?? "32" {
        case "100":
            header.format = 100
        case let raw where raw == "24" || raw == "32":
            // Raw pixels say nothing about their own size.
            guard let width = number("s", upTo: 10_000), let height = number("v", upTo: 10_000) else { return nil }
            header.format = raw == "24" ? 24 : 32
            header.width = Int(width)
            header.height = Int(height)
        default:
            return nil
        }
        return header
    }

    private static func continues(_ header: Header, _ keys: [UInt8: String]) -> Bool {
        guard continuationKeys.isSuperset(of: keys.keys), keys[UInt8(ascii: "m")] != nil else { return false }
        guard let id = keys[UInt8(ascii: "i")] else { return true }
        return UInt32(id) == header.id
    }

    private static func command(_ header: Header, payload: [UInt8]) -> [UInt8] {
        var keys = "a=T,U=1,q=2,t=d,f=\(header.format),i=\(header.id),c=\(header.columns),r=\(header.rows)"
        if let placement = header.placement { keys += ",p=\(placement)" }
        if let width = header.width, let height = header.height { keys += ",s=\(width),v=\(height)" }
        if header.compressed { keys += ",o=z" }
        return [esc] + Array("_G\(keys);".utf8) + payload + [esc, UInt8(ascii: "\\")]
    }
}
