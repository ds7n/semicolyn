// SPDX-FileCopyrightText: 2027 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import ImageIO
import UIKit
import UniformTypeIdentifiers
import SemicolynKit
import SemicolynSSHCoreFFI

// The device side of moving images over SSH (rules and commands: Kit `RemoteImage.swift`).

/// One command run to its end on its own SSH channel, without a PTY.
@MainActor
enum RemoteCommand {
    struct Result {
        let output: [UInt8]
        let exitStatus: UInt32?
    }

    private enum Event: Sendable {
        case opened
        case failed(String)
        case closed(UInt32?)
        case openTimedOut, timedOut
    }

    @MainActor
    private final class Box {
        var session: ShellSession?
        var abandoned = false
    }

    /// Runs `command` on `conn`, writing `input` to its stdin and keeping at most
    /// `outputLimit` bytes of its output. Throws `.noConnection` when the channel does not
    /// open in time (the connection is dead) and `.timedOut` when the command does not end
    /// within `seconds`. The channel is closed in every case. Each wait ends on its own
    /// timer, because a Rust call in flight cannot be cancelled.
    static func run(_ command: String, on conn: Connection, input: Data = Data(),
                    outputLimit: Int, seconds: Double) async throws -> Result {
        let (events, deliver) = AsyncStream.makeStream(of: Event.self)
        let sink = CaptureSink(limit: outputLimit) { deliver.yield(.closed($0)) }
        let box = Box()
        let openDeadline = Task {
            try? await Task.sleep(for: .seconds(MoshBootstrapLimits.openSeconds))
            if !Task.isCancelled { deliver.yield(.openTimedOut) }
        }
        let deadline = Task {
            try? await Task.sleep(for: .seconds(seconds))
            if !Task.isCancelled { deliver.yield(.timedOut) }
        }
        Task { @MainActor in
            let opened: ShellSession
            do {
                opened = try await conn.openExecRaw(command: command, output: sink)
            } catch {
                deliver.yield(.failed(String(describing: error)))
                return
            }
            guard !box.abandoned else {
                try? await opened.close()
                return
            }
            box.session = opened
            deliver.yield(.opened)
            var offset = 0
            while offset < input.count, !box.abandoned {
                let end = min(offset + 32 * 1024, input.count)
                // A failed write means the command ended; its close event says how.
                guard (try? await opened.write(data: input.subdata(in: offset..<end))) != nil else { return }
                offset = end
            }
        }
        defer {
            box.abandoned = true
            openDeadline.cancel()
            deadline.cancel()
            deliver.finish()
            if let session = box.session { Task { try? await session.close() } }
        }
        for await event in events {
            switch event {
            case .opened:
                openDeadline.cancel()
            case .failed(let error):
                DebugLog.shared.log(.connect, "image: exec FAILED to open error=\(logServerText(error))")
                throw RemoteImageError.noConnection
            case .openTimedOut:
                if box.session == nil { throw RemoteImageError.noConnection }
            case .timedOut:
                throw RemoteImageError.timedOut
            case .closed(let status):
                return Result(output: sink.bytes, exitStatus: status)
            }
        }
        throw RemoteImageError.noConnection
    }
}

/// Collects a command's output off the main thread, up to a limit.
private final class CaptureSink: ShellOutput, @unchecked Sendable {
    private let lock = NSLock()
    private var capture: BoundedByteCapture
    private let onEnd: @Sendable (UInt32?) -> Void

    init(limit: Int, onEnd: @escaping @Sendable (UInt32?) -> Void) {
        capture = BoundedByteCapture(limit: limit)
        self.onEnd = onEnd
    }

    var bytes: [UInt8] { lock.withLock { capture.bytes } }

    func onOutput(data: Data) { lock.withLock { capture.append([UInt8](data)) } }

    func onClosed(exit: ShellExit) { onEnd(exit.exitStatus) }
}

/// A photo ready to upload.
struct PreparedUpload: Sendable {
    let data: Data
    let type: UploadImageType
}

/// Decodes and re-encodes a photo for upload: location and other metadata are dropped, the
/// orientation is applied, and it is scaled down to `RemoteImageLimits.uploadLongestSide`.
/// PNG stays PNG unless it comes out large; everything else becomes JPEG.
func prepareUpload(_ original: Data) throws -> PreparedUpload {
    guard let source = CGImageSourceCreateWithData(original as CFData, nil),
          let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
              kCGImageSourceCreateThumbnailFromImageAlways: true,
              kCGImageSourceCreateThumbnailWithTransform: true,
              kCGImageSourceThumbnailMaxPixelSize: RemoteImageLimits.uploadLongestSide,
          ] as CFDictionary)
    else { throw RemoteImageError.notAnImage }
    let picture = UIImage(cgImage: image)
    if CGImageSourceGetType(source) as String? == UTType.png.identifier,
       let png = picture.pngData(), png.count <= RemoteImageLimits.preferJPEGAboveBytes {
        return PreparedUpload(data: png, type: .png)
    }
    guard let jpeg = picture.jpegData(compressionQuality: 0.85) else { throw RemoteImageError.notAnImage }
    guard jpeg.count <= RemoteImageLimits.uploadBytes else { throw RemoteImageError.tooLarge }
    return PreparedUpload(data: jpeg, type: .jpg)
}

/// The fetched images the viewer shows: one at a time, in a temporary folder.
enum OpenedImageFile {
    private static var folder: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("opened-image", isDirectory: true)
    }

    /// Stores `bytes` under the remote file's own name (the viewer's title), replacing the
    /// previous one. Throws `.notAnImage` when iOS can't read it as an image.
    static func store(_ bytes: [UInt8], remotePath: String) throws -> URL {
        let data = Data(bytes)
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetCount(source) > 0, CGImageSourceGetType(source) != nil
        else { throw RemoteImageError.notAnImage }
        clear()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent((remotePath as NSString).lastPathComponent)
        try data.write(to: url, options: .completeFileProtection)
        return url
    }

    static func clear() {
        try? FileManager.default.removeItem(at: folder)
    }
}

extension UIPasteboard {
    /// Whether the clipboard holds something Paste can send. Only detects types, so asking
    /// never triggers iOS's paste prompt.
    var hasPasteableContent: Bool { hasStrings || hasImages }

    /// The clipboard image's original bytes, or nil when it holds none.
    var imageData: Data? {
        guard hasImages else { return nil }
        for type in [UTType.png, .jpeg, .heic] {
            if let data = data(forPasteboardType: type.identifier) { return data }
        }
        return image?.pngData()
    }
}
