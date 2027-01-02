// SPDX-FileCopyrightText: 2027 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import SemicolynKit

final class RemoteImageCommandTests: XCTestCase {
    private let id = UUID(uuidString: "0B8E9C5E-3F43-4B60-9C0F-0123456789AB")!
    private var pasteName: String { uploadFileName(id: id, type: .png) }

    func testUploadFileName() {
        XCTAssertEqual(pasteName, "paste-0b8e9c5e-3f43-4b60-9c0f-0123456789ab.png")
        XCTAssertEqual(uploadFileName(id: id, type: .jpg), "paste-0b8e9c5e-3f43-4b60-9c0f-0123456789ab.jpg")
    }

    func testUploadCommandSizeBoundaries() {
        XCTAssertNil(uploadImageCommand(fileName: pasteName, byteCount: 0))
        XCTAssertNotNil(uploadImageCommand(fileName: pasteName, byteCount: 1))
        XCTAssertNotNil(uploadImageCommand(fileName: pasteName, byteCount: RemoteImageLimits.uploadBytes))
        XCTAssertNil(uploadImageCommand(fileName: pasteName, byteCount: RemoteImageLimits.uploadBytes + 1))
    }

    func testUploadCommandRefusesForeignNames() {
        let bare = pasteName.dropLast(4)
        for bad in ["", "x.png", "paste-.png", "../\(pasteName)", "paste-$(id).png", "paste-'.png", "\(bare).sh", "\(pasteName);id"] {
            XCTAssertNil(uploadImageCommand(fileName: bad, byteCount: 5), bad)
        }
    }

    func testUploadedPathAcceptsTheExpectedPathAfterStartupNoise() {
        let out = Array("Welcome!\n\nsemicolyn-upload:/home/sam/.cache/semicolyn/\(pasteName)\n".utf8)
        XCTAssertEqual(uploadedImagePath(output: out, fileName: pasteName), "/home/sam/.cache/semicolyn/\(pasteName)")
    }

    func testUploadedPathRefusesAnythingElse() {
        let bad = [
            "",
            "/home/sam/.cache/semicolyn/\(pasteName)",                                   // no marker
            "semicolyn-upload:home/.cache/semicolyn/\(pasteName)",                       // relative
            "semicolyn-upload:/tmp/\(pasteName)",                                        // another folder
            "semicolyn-upload:/h/.cache/semicolyn/paste-other.png",                 // another file
            "semicolyn-upload:/h\u{1B}[201~id\r/.cache/semicolyn/\(pasteName)",           // ends the paste
            "semicolyn-upload:/h;id/.cache/semicolyn/\(pasteName)",
            "semicolyn-upload:/h o/.cache/semicolyn/\(pasteName)",
            "semicolyn-upload:/h/.cache/semicolyn/\(pasteName)\r",
            "semicolyn-upload:/\(String(repeating: "a", count: 1024))/.cache/semicolyn/\(pasteName)",
        ]
        for text in bad {
            XCTAssertNil(uploadedImagePath(output: Array((text + "\n").utf8), fileName: pasteName), text.debugDescription)
        }
    }

    func testFetchCommandRefusesPathsThatCouldEndTheQuote() {
        for bad in ["a'b.png", "a\\.png", "a!b.png", "a\n.png", "a\u{1B}.png", "a\u{9B}.png", "", "notes.txt", ".png", "a.png/"] {
            XCTAssertNil(fetchImageCommand(path: bad, tmuxSession: nil), bad.debugDescription)
        }
    }

    func testFetchCommandIgnoresAnInvalidSessionName() {
        let plain = fetchImageCommand(path: "a.png", tmuxSession: nil)
        XCTAssertEqual(fetchImageCommand(path: "a.png", tmuxSession: "x\"; id; \""), plain)
        XCTAssertTrue(fetchImageCommand(path: "a.png", tmuxSession: "main")?.contains("\"=main:\"") ?? false)
    }

    // MARK: fetched output

    private func fetched(_ text: String, status: UInt32? = 0) -> Result<[UInt8], RemoteImageError> {
        fetchedImage(output: Array(text.utf8), exitStatus: status)
    }

    func testFetchedImageSkipsNoiseAndKeepsExactlyTheSize() {
        XCTAssertEqual(fetched("hi\n\nsemicolyn-image:4\nABCD"), .success(Array("ABCD".utf8)))
        XCTAssertEqual(fetched("\nsemicolyn-image:4\nABCDlogout"), .success(Array("ABCD".utf8)))
        XCTAssertEqual(fetched("\nsemicolyn-image:4\n\n\n\n\n"), .success([10, 10, 10, 10]))
    }

    func testFetchedImageFailures() {
        XCTAssertEqual(fetched("", status: 3), .failure(.notFound))
        XCTAssertEqual(fetched("", status: 4), .failure(.tooLarge))
        XCTAssertEqual(fetched("\nsemicolyn-image:4\nABC"), .failure(.incomplete))
        XCTAssertEqual(fetched("sh: not found", status: 127), .failure(.hostRefused))
        XCTAssertEqual(fetched("\nsemicolyn-image:x\nABC"), .failure(.hostRefused))
        XCTAssertEqual(fetched("\nsemicolyn-image:-1\nABC"), .failure(.hostRefused))
        XCTAssertEqual(fetched("\nsemicolyn-image:\(RemoteImageLimits.fetchBytes + 1)\nA"), .failure(.tooLarge))
    }

    // MARK: the real commands under a real shell

    private func run(_ command: String, home: URL, stdin: [UInt8] = []) throws -> (out: [UInt8], status: Int32) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", command]
        p.environment = ["HOME": home.path, "PATH": "/usr/bin:/bin"]
        let input = home.appendingPathComponent("stdin-\(UUID().uuidString)")
        try Data(stdin).write(to: input)
        p.standardInput = try FileHandle(forReadingFrom: input)
        let pipe = Pipe()
        p.standardOutput = pipe
        try p.run()
        let out = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return ([UInt8](out), p.terminationStatus)
    }

    private func temporaryHome() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("ri-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    func testUploadStoresPrivateFileAndDeletesOnlyOldPastes() throws {
        let home = try temporaryHome()
        let fm = FileManager.default
        let folder = home.appendingPathComponent(".cache/semicolyn")
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let old = Date(timeIntervalSinceNow: -9 * 86400), recent = Date(timeIntervalSinceNow: -6 * 86400)
        for (file, date) in [("paste-old.png", old), ("paste-recent.png", recent), ("keep.txt", old)] {
            let path = folder.appendingPathComponent(file).path
            XCTAssertTrue(fm.createFile(atPath: path, contents: Data("x".utf8)))
            try fm.setAttributes([.modificationDate: date], ofItemAtPath: path)
        }
        let bytes = (0..<70_000).map { UInt8(truncatingIfNeeded: $0 &* 31) }
        let command = try XCTUnwrap(uploadImageCommand(fileName: pasteName, byteCount: bytes.count))
        let r = try run(command, home: home, stdin: bytes)
        XCTAssertEqual(r.status, 0)
        let path = try XCTUnwrap(uploadedImagePath(output: r.out, fileName: pasteName))
        XCTAssertEqual([UInt8](try Data(contentsOf: URL(fileURLWithPath: path))), bytes)
        XCTAssertEqual(try fm.attributesOfItem(atPath: path)[.posixPermissions] as? Int, 0o600)
        XCTAssertEqual(try fm.attributesOfItem(atPath: folder.path)[.posixPermissions] as? Int, 0o700)
        XCTAssertEqual(Set(try fm.contentsOfDirectory(atPath: folder.path)), [pasteName, "paste-recent.png", "keep.txt"])
    }

    func testAShortUploadLeavesNothingAndPrintsNoPath() throws {
        let home = try temporaryHome()
        let command = try XCTUnwrap(uploadImageCommand(fileName: pasteName, byteCount: 10))
        let r = try run(command, home: home, stdin: [1, 2, 3])
        XCTAssertEqual(r.status, 4)
        XCTAssertNil(uploadedImagePath(output: r.out, fileName: pasteName))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: home.path + "/.cache/semicolyn"), [])
    }

    func testFetchReadsAbsoluteHomeAndRelativePaths() throws {
        let home = try temporaryHome()
        let bytes: [UInt8] = [0x89, 0x50, 0x0A, 0x00, 0xFF, 0x0A]
        let file = home.appendingPathComponent("my $(id) shot.png")
        try Data(bytes).write(to: file)
        for path in [file.path, "~/my $(id) shot.png", "my $(id) shot.png"] {
            let r = try run(try XCTUnwrap(fetchImageCommand(path: path, tmuxSession: nil)), home: home)
            XCTAssertEqual(fetchedImage(output: r.out, exitStatus: UInt32(r.status)), .success(bytes), path)
        }
    }

    func testFetchOfAMissingFileOrAFolderIsNotFound() throws {
        let home = try temporaryHome()
        try FileManager.default.createDirectory(at: home.appendingPathComponent("dir.png"), withIntermediateDirectories: true)
        for path in ["~/none.png", "~/dir.png"] {
            let r = try run(try XCTUnwrap(fetchImageCommand(path: path, tmuxSession: nil)), home: home)
            XCTAssertEqual(fetchedImage(output: r.out, exitStatus: UInt32(r.status)), .failure(.notFound), path)
        }
    }
}

final class ImagePathOnScreenTests: XCTestCase {
    private func grid(_ lines: [String], cols: Int = 40) -> [[String]] {
        lines.map { line in
            let cells = line.map(String.init)
            return cells + Array(repeating: "", count: cols - cells.count)
        }
    }

    private func path(_ line: String, tapping target: Character) -> String? {
        imagePath(in: grid([line], cols: 80), col: Array(line).firstIndex(of: target)!, row: 0)
    }

    func testPathsInOrdinaryText() {
        XCTAssertEqual(path("  Full size: ~/shots/Xa.png", tapping: "X"), "~/shots/Xa.png")
        XCTAssertEqual(path("Read(/tmp/X.JPG)", tapping: "X"), "/tmp/X.JPG")
        XCTAssertEqual(path("see `out/X.webp`.", tapping: "X"), "out/X.webp")
        XCTAssertEqual(path("saved to X.png.", tapping: "X"), "X.png")
        XCTAssertEqual(path("X.png:12", tapping: "X"), "X.png")
    }

    func testOtherTextIsNotAPath() {
        XCTAssertNil(path("https://example.com/X.png", tapping: "X"))
        XCTAssertNil(path("X.txt", tapping: "X"))
        XCTAssertNil(path("Xpng", tapping: "X"))
        XCTAssertNil(path("a.png Xb", tapping: "X"))
        XCTAssertNil(path("a.png b", tapping: " "))
    }

    // MARK: The path beside a picture

    private static let pic = "\u{10EEEE}\u{0305}\u{0305}"

    /// A picture 2 cells wide and 2 rows high at columns 2-3, with `above` and `below` around it.
    private func picture(above: [String] = [], below: [String] = []) -> (rows: [[String]], row: Int) {
        let art = ["|", " ", Self.pic, Self.pic, " ", "|"] + Array(repeating: "", count: 34)
        return (grid(above) + [art, art] + grid(below), above.count)
    }

    func testPathBelowAPictureIsFoundFromAnyOfItsRows() {
        let p = picture(below: ["+----+", "/tmp/a.png"])
        XCTAssertEqual(imagePath(besidePictureIn: p.rows, col: 2, row: p.row), "/tmp/a.png")
        XCTAssertEqual(imagePath(besidePictureIn: p.rows, col: 3, row: p.row + 1), "/tmp/a.png")
    }

    func testPathBelowWinsOverPathAbove() {
        let p = picture(above: ["/tmp/old.png"], below: ["/tmp/new.png"])
        XCTAssertEqual(imagePath(besidePictureIn: p.rows, col: 2, row: p.row), "/tmp/new.png")
    }

    func testNearestPathAboveIsUsedWhenNoneIsBelow() {
        let p = picture(above: ["/tmp/far.png", "/tmp/near.png"], below: ["text"])
        XCTAssertEqual(imagePath(besidePictureIn: p.rows, col: 2, row: p.row), "/tmp/near.png")
    }

    func testPathIsFoundThreeRowsAwayButNotFour() {
        let near = picture(below: ["", "", "/tmp/a.png"]), far = picture(below: ["", "", "", "/tmp/a.png"])
        XCTAssertEqual(imagePath(besidePictureIn: near.rows, col: 2, row: near.row), "/tmp/a.png")
        XCTAssertNil(imagePath(besidePictureIn: far.rows, col: 2, row: far.row))
    }

    func testTapBesideAPictureOrOutsideTheGridFindsNothing() {
        let p = picture(below: ["/tmp/a.png"])
        XCTAssertNil(imagePath(besidePictureIn: p.rows, col: 1, row: p.row))
        XCTAssertNil(imagePath(besidePictureIn: p.rows, col: 99, row: p.row))
        XCTAssertNil(imagePath(besidePictureIn: p.rows, col: 2, row: -1))
    }

    func testTapOutsideTheGridOrOnAnEmptyCell() {
        let g = grid(["~/a.png"])
        XCTAssertNil(imagePath(in: g, col: 7, row: 0))
        XCTAssertNil(imagePath(in: g, col: 40, row: 0))
        XCTAssertNil(imagePath(in: g, col: -1, row: 0))
        XCTAssertNil(imagePath(in: g, col: 0, row: 1))
        XCTAssertNil(imagePath(in: g, col: 0, row: -1))
        XCTAssertEqual(imagePath(in: g, col: 6, row: 0), "~/a.png")
    }

    func testAPathWrappedAtTheEdgeJoinsFromEitherRow() {
        // 40 columns: the first part ends at column 37.
        let g = grid(["  /home/sam/projects/web/screens/checko", "  ut-final.png and more"])
        let whole = "/home/sam/projects/web/screens/checkout-final.png"
        XCTAssertEqual(imagePath(in: g, col: 10, row: 0), whole)
        XCTAssertEqual(imagePath(in: g, col: 4, row: 1), whole)
        XCTAssertNil(imagePath(in: g, col: 16, row: 1))
    }

    func testAPathWrappedOverThreeRows() {
        let g = grid(["/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb", "c.png"])
        let whole = "/" + String(repeating: "a", count: 39) + String(repeating: "b", count: 40) + "c.png"
        for row in 0...2 { XCTAssertEqual(imagePath(in: g, col: 1, row: row), whole, "row \(row)") }
    }

    func testAnOrdinaryWordAtTheEdgeIsNotJoined() {
        let g = grid(["the chart shows the whole week of results", "shot.png"], cols: 41)
        XCTAssertEqual(imagePath(in: g, col: 1, row: 1), "shot.png")
    }

    func testAShortRowIsNotJoinedToTheNext() {
        let g = grid(["in /tmp/out", "shot.png"])
        XCTAssertEqual(imagePath(in: g, col: 1, row: 1), "shot.png")
        XCTAssertNil(imagePath(in: g, col: 5, row: 0))
    }

    func testWideCharactersKeepThePathWhole() {
        // A wide character takes two cells; the second is empty.
        let cells = ["/", "図", "", "a", ".", "p", "n", "g", "", ""]
        XCTAssertEqual(imagePath(in: [cells], col: 4, row: 0), "/図a.png")
        XCTAssertEqual(imagePath(in: [cells], col: 2, row: 0), "/図a.png")
    }

    func testPathLengthBoundary() {
        XCTAssertTrue(isOpenableImagePath(String(repeating: "a", count: 1020) + ".png"))
        XCTAssertFalse(isOpenableImagePath(String(repeating: "a", count: 1021) + ".png"))
    }
}
