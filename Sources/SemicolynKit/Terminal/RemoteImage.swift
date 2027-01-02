// SPDX-FileCopyrightText: 2027 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import Foundation

// Moving images between the phone and the host over an SSH exec channel: pasted photos go
// up to a private folder (their path is then pasted), and an image path tapped on screen
// comes down for the full-screen viewer. Both commands run through `sh -c` with every
// argument in single quotes, so they work whatever the user's login shell is; text that
// could end such a quote is refused, never escaped.

/// Size limits for images moved over SSH.
public enum RemoteImageLimits {
    /// The largest image fetched for the viewer.
    public static let fetchBytes = 40 * 1024 * 1024
    /// The largest image uploaded.
    public static let uploadBytes = 20 * 1024 * 1024
    /// The longest side of an uploaded image, in pixels.
    public static let uploadLongestSide = 2048
    /// A PNG larger than this is uploaded as JPEG instead.
    public static let preferJPEGAboveBytes = 2 * 1024 * 1024
    /// How long a transfer may take before it is given up.
    public static let transferSeconds: Double = 90
    /// Output allowed around the image itself (the header, and anything a shell startup
    /// file prints before it).
    public static let fetchOverheadBytes = 64 * 1024
    /// The most upload output kept.
    public static let uploadReplyBytes = 16 * 1024
}

/// Why moving an image failed.
public enum RemoteImageError: Error, Equatable, Sendable {
    case notFound, tooLarge, incomplete, notAnImage, noConnection, timedOut, hostRefused

    /// The notice shown for a tapped path that could not be opened.
    public var openNotice: String {
        switch self {
        case .notFound: return "Can't find that image on the host"
        case .tooLarge: return "That image is too large to open"
        case .notAnImage: return "That file isn't an image"
        case .noConnection: return "Can't connect to the host to open the image"
        case .timedOut: return "Opening the image took too long"
        case .incomplete, .hostRefused: return "Couldn't open the image"
        }
    }

    /// The notice shown for a photo that could not be uploaded.
    public var uploadNotice: String {
        switch self {
        case .tooLarge: return "That photo is too large to upload"
        case .notAnImage: return "Couldn't read that photo"
        case .noConnection: return "Can't connect to the host to upload the photo"
        case .timedOut: return "Uploading the photo took too long"
        case .notFound, .incomplete, .hostRefused: return "Couldn't upload the photo"
        }
    }
}

// MARK: - Upload

/// The file types an upload can have.
public enum UploadImageType: String, Sendable, CaseIterable {
    case png, jpg
}

/// The name of an uploaded photo: `paste-<uuid>.<type>`, built only by the app.
public func uploadFileName(id: UUID, type: UploadImageType) -> String {
    "paste-\(id.uuidString.lowercased()).\(type.rawValue)"
}

/// The command that stores exactly `byteCount` bytes of stdin as `fileName` in
/// `~/.cache/semicolyn` (readable only by the user) and prints its path. Photos pasted more
/// than seven days ago are deleted. Exits 4 and leaves nothing when fewer bytes arrive. Nil
/// for a name `uploadFileName` would not build, or a size out of range.
public func uploadImageCommand(fileName: String, byteCount: Int) -> String? {
    guard isUploadFileName(fileName), byteCount > 0, byteCount <= RemoteImageLimits.uploadBytes else { return nil }
    let script = """
        umask 077; d="$HOME/.cache/semicolyn"; mkdir -p "$d" && chmod 700 "$d" || exit 3; \
        find "$d" -type f -name "paste-*" -mtime +7 -exec rm -f {} + 2>/dev/null; \
        f="$d/\(fileName)"; head -c \(byteCount) > "$f.part" || exit 3; \
        n=$(wc -c < "$f.part"); \
        if [ $((n)) -ne \(byteCount) ]; then rm -f "$f.part"; exit 4; fi; \
        mv "$f.part" "$f" && printf "\\n%s%s\\n" "\(uploadMarker)" "$f"
        """
    return "sh -c '\(script)'"
}

private let uploadMarker = "semicolyn-upload:"

private func isUploadFileName(_ name: String) -> Bool {
    UploadImageType.allCases.contains { type in
        guard name.hasPrefix("paste-"), name.hasSuffix(".\(type.rawValue)") else { return false }
        let id = name.dropFirst("paste-".count).dropLast(type.rawValue.count + 1)
        return id == id.lowercased() && UUID(uuidString: String(id)) != nil
    }
}

/// The uploaded file's path from the upload command's output, or nil unless it is exactly
/// the path expected for `fileName`. It is about to be typed into the terminal, so anything
/// but plain path characters is refused: the host's output is not trusted.
public func uploadedImagePath(output: [UInt8], fileName: String) -> String? {
    let marker = Array(uploadMarker.utf8)
    for line in output.split(separator: 0x0A) where line.starts(with: marker) {
        let path = String(decoding: line.dropFirst(marker.count), as: UTF8.self)
        guard path.hasPrefix("/"), path.hasSuffix("/.cache/semicolyn/\(fileName)"), path.utf8.count <= 1024,
              path.unicodeScalars.allSatisfy(isPlainPathScalar) else { return nil }
        return path
    }
    return nil
}

private func isPlainPathScalar(_ s: Unicode.Scalar) -> Bool {
    switch s {
    case "a"..."z", "A"..."Z", "0"..."9", "/", ".", "_", "-", "+", "@": return true
    default: return false
    }
}

// MARK: - Fetch

private let fetchMarker = "semicolyn-image:"

/// The command that prints the image at `path`: a header line with its size, then its bytes.
/// `~/` is the user's home; a relative path is looked up in the current folder of
/// `tmuxSession`'s active pane, else in the home folder. Exits 3 when there is no such
/// readable file and 4 when it is over the limit. Nil for a path `isOpenableImagePath`
/// refuses; a session name that is not valid is ignored.
public func fetchImageCommand(path: String, tmuxSession: String?) -> String? {
    guard isOpenableImagePath(path) else { return nil }
    var folder = ""
    if let tmuxSession, isValidTmuxSessionName(tmuxSession) {
        folder = "d=$(tmux display-message -p -t \"=\(tmuxSession):\" \"#{pane_current_path}\" 2>/dev/null); "
    }
    let script = """
        p="$1"; case "$p" in /*) ;; "~/"*) p="$HOME/${p#"~/"}" ;; \
        *) d=""; \(folder)p="${d:-$HOME}/$p" ;; esac; \
        [ -f "$p" ] && [ -r "$p" ] || exit 3; n=$(wc -c < "$p"); n=$((n)); \
        [ "$n" -le \(RemoteImageLimits.fetchBytes) ] || exit 4; \
        printf "\\n%s%s\\n" "\(fetchMarker)" "$n"; cat "$p"
        """
    return "sh -c '\(script)' sh '\(path)'"
}

/// The image bytes in the fetch command's output, skipping anything a shell startup file
/// printed first.
public func fetchedImage(output: [UInt8], exitStatus: UInt32?) -> Result<[UInt8], RemoteImageError> {
    if exitStatus == 3 { return .failure(.notFound) }
    if exitStatus == 4 { return .failure(.tooLarge) }
    let marker = [0x0A] + Array(fetchMarker.utf8)
    // The header is near the start; never search the image itself for it.
    let head = output.prefix(RemoteImageLimits.fetchOverheadBytes)
    guard let at = head.indices.first(where: { output[$0...].starts(with: marker) }),
          let end = head[(at + marker.count)...].firstIndex(of: 0x0A),
          let size = Int(String(decoding: output[(at + marker.count)..<end], as: UTF8.self)), size > 0
    else { return .failure(.hostRefused) }
    guard size <= RemoteImageLimits.fetchBytes else { return .failure(.tooLarge) }
    let body = output[(end + 1)...]
    guard body.count >= size else { return .failure(.incomplete) }
    return .success(Array(body.prefix(size)))
}

// MARK: - Finding a path on screen

private let imageExtensions: Set<String> = ["png", "jpg", "jpeg", "gif", "webp", "heic", "bmp", "tif", "tiff"]

/// Whether `path` names an image and is safe inside single quotes in any login shell.
public func isOpenableImagePath(_ path: String) -> Bool {
    guard !path.isEmpty, path.utf8.count <= 1024, !path.hasPrefix("//"), !path.hasSuffix("/") else { return false }
    for s in path.unicodeScalars {
        if s.value < 0x20 || (0x7F...0x9F).contains(s.value) { return false }
        if s == "'" || s == "\\" || s == "!" { return false }
    }
    let name = path.split(separator: "/").last ?? ""
    guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return false }
    return imageExtensions.contains(name[name.index(after: dot)...].lowercased())
}

/// How close to the right edge a word must end to count as wrapped onto the next row.
private let wrapMargin = 6

/// The image path under a tapped cell, or nil. `rows` holds one string per column for each
/// viewport row (`viewportCellTexts`). A path broken across rows at the right edge (indented
/// or not) is joined back together; a web address is never taken for a path.
public func imagePath(in rows: [[String]], col: Int, row: Int) -> String? {
    guard row >= 0, row < rows.count, let word = word(in: rows[row], at: col) else { return nil }
    // Rows the word continues from and onto.
    var before: [Word] = []
    var first = word, r = row
    while before.count < 3, r > 0, first.startsRow,
          let previous = lastWord(in: rows[r - 1]), previous.end >= rows[r - 1].count - wrapMargin {
        before.insert(previous, at: 0)
        first = previous
        r -= 1
    }
    var after: [Word] = []
    var last = word
    r = row
    while after.count < 3, r + 1 < rows.count, last.end >= rows[r].count - wrapMargin,
          let next = firstWord(in: rows[r + 1]) {
        after.append(next)
        last = next
        r += 1
    }
    // The longest join whose first part already looks like a path wins; else the word alone.
    for b in before.indices {
        let parts = before[b...].map(\.text)
        guard parts[0].contains("/") else { continue }
        for a in stride(from: after.count, through: 0, by: -1) {
            if let path = validPath((parts + [word.text] + after.prefix(a).map(\.text)).joined(), word: before[b]) {
                return path
            }
        }
    }
    if let path = validPath(word.text, word: word) { return path }
    guard word.text.contains("/") else { return nil }
    for a in after.indices {
        if let path = validPath(([word.text] + after[...a].map(\.text)).joined(), word: word) { return path }
    }
    return nil
}

/// Whether a cell shows part of an inline picture (kitty's Unicode placeholder).
public func isPictureCell(_ cell: String) -> Bool { cell.unicodeScalars.first?.value == 0x10EEEE }

/// How many rows above and below a picture its path may be (a border, a caption).
private let pictureCaptionRows = 3

/// The image path that belongs to the picture under a tapped cell: the nearest one within a
/// few rows below it, else above it. Nil when the cell is no picture or no path is close.
public func imagePath(besidePictureIn rows: [[String]], col: Int, row: Int) -> String? {
    func isPicture(_ r: Int) -> Bool {
        rows.indices.contains(r) && rows[r].indices.contains(col) && isPictureCell(rows[r][col])
    }
    guard isPicture(row) else { return nil }
    var top = row, bottom = row
    while isPicture(top - 1) { top -= 1 }
    while isPicture(bottom + 1) { bottom += 1 }
    for r in Array(bottom + 1...bottom + pictureCaptionRows) + (1...pictureCaptionRows).map({ top - $0 }) {
        guard rows.indices.contains(r) else { continue }
        for c in rows[r].indices {
            if let path = imagePath(in: rows, col: c, row: r) { return path }
        }
    }
    return nil
}

private func validPath(_ text: String, word: Word) -> String? {
    // `https://host/a.png` splits at the colon, leaving `//host/a.png`.
    guard !word.followsColon || !text.hasPrefix("//") else { return nil }
    var path = text
    while let c = path.last, ".;!?".contains(c) { path.removeLast() }
    return isOpenableImagePath(path) ? path : nil
}

private struct Word {
    let text: String
    /// Inclusive last column.
    let end: Int
    /// Only blanks before it on its row.
    let startsRow: Bool
    let followsColon: Bool
}

private func isBlank(_ cell: String) -> Bool { cell == " " || cell == "\u{A0}" }

private func isBoundary(_ cell: String) -> Bool {
    isBlank(cell) || (cell.count == 1 && "\"'`()[]{}<>|│┃,=:*".contains(cell))
}

private func cleanCell(_ cell: String) -> String { cell == "\0" ? "" : cell }

/// An empty cell is either the second half of a wide character (part of the word) or one
/// never written (a boundary).
private func separates(_ cells: [String], _ i: Int) -> Bool {
    let cell = cleanCell(cells[i])
    guard cell.isEmpty else { return isBoundary(cell) }
    guard i > 0, let s = cleanCell(cells[i - 1]).unicodeScalars.first else { return true }
    return s.value < 0x1100
}

private func word(in cells: [String], at col: Int) -> Word? {
    guard col >= 0, col < cells.count, !separates(cells, col) else { return nil }
    var start = col, end = col
    while start > 0, !separates(cells, start - 1) { start -= 1 }
    while end + 1 < cells.count, !separates(cells, end + 1) { end += 1 }
    return Word(text: cells[start...end].map(cleanCell).joined(), end: end,
                startsRow: cells[..<start].allSatisfy { isBlank($0) || cleanCell($0).isEmpty },
                followsColon: start > 0 && cells[start - 1] == ":")
}

private func lastWord(in cells: [String]) -> Word? {
    guard let i = cells.lastIndex(where: { !isBlank($0) && !cleanCell($0).isEmpty }) else { return nil }
    return word(in: cells, at: i)
}

private func firstWord(in cells: [String]) -> Word? {
    guard let i = cells.firstIndex(where: { !isBlank($0) && !cleanCell($0).isEmpty }) else { return nil }
    return word(in: cells, at: i)
}
