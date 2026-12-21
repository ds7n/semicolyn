// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// The swappable backend for CloudKit-bound records: opaque `Data` blobs keyed
/// by `(type, id)`. The CloudKit Private DB implements this on Apple (Phase 2b);
/// `InMemoryBlobStore`/`FileBlobStore` back tests and local persistence.
///
/// Blobs are opaque to the store, `EncryptedRecordStore` seals/opens them, so a
/// backend (and CloudKit) only ever sees AES-GCM ciphertext.
public protocol BlobStore {
    /// Store `data` under `(type, id)`, overwriting any existing blob.
    func putBlob(_ data: Data, type: String, id: UUID) throws
    /// The blob at `(type, id)`, or `nil` if none exists.
    func getBlob(type: String, id: UUID) throws -> Data?
    /// Remove the blob at `(type, id)`. Idempotent, removing a missing blob is a no-op.
    func deleteBlob(type: String, id: UUID) throws
    /// Every `(id, data)` pair stored under `type`, in unspecified order.
    func listBlobs(type: String) throws -> [(id: UUID, data: Data)]
    /// The ids of every blob stored under `type`, in unspecified order, WITHOUT reading
    /// the blobs: one that exists but can't be read right now is still listed, so a
    /// cleanup never mistakes it for missing.
    func listIDs(type: String) throws -> [UUID]
}

extension BlobStore {
    /// Default: the ids `listBlobs` returns. Right for a backend whose reads can't fail
    /// per item; `FileBlobStore` lists file names instead.
    public func listIDs(type: String) throws -> [UUID] {
        try listBlobs(type: type).map(\.id)
    }
}

/// In-memory `BlobStore` for tests and previews. Not thread-safe; intended for
/// single-actor use.
public final class InMemoryBlobStore: BlobStore {
    private var store: [String: [UUID: Data]] = [:]

    public init() {}

    public func putBlob(_ data: Data, type: String, id: UUID) throws {
        store[type, default: [:]][id] = data
    }

    public func getBlob(type: String, id: UUID) throws -> Data? {
        store[type]?[id]
    }

    public func deleteBlob(type: String, id: UUID) throws {
        store[type]?[id] = nil
    }

    public func listBlobs(type: String) throws -> [(id: UUID, data: Data)] {
        (store[type] ?? [:]).map { (id: $0.key, data: $0.value) }
    }
}

/// File-backed `BlobStore` for local persistence and Linux integration tests.
/// Layout: one file per record at `<directory>/<type>/<uuid>.rec`. Writes are
/// atomic (mirrors `LearnedStore`); on iOS the file gets complete data protection.
public struct FileBlobStore: BlobStore {
    private let directory: URL

    public init(directory: URL) {
        self.directory = directory
    }

    private func typeDir(_ type: String) -> URL {
        directory.appendingPathComponent(type, isDirectory: true)
    }

    private func fileURL(type: String, id: UUID) -> URL {
        typeDir(type).appendingPathComponent("\(id.uuidString).rec")
    }

    public func putBlob(_ data: Data, type: String, id: UUID) throws {
        try FileManager.default.createDirectory(at: typeDir(type), withIntermediateDirectories: true)
        #if os(iOS)
        try data.write(to: fileURL(type: type, id: id), options: [.atomic, .completeFileProtection])
        #else
        try data.write(to: fileURL(type: type, id: id), options: [.atomic])
        #endif
    }

    /// Nil only when no file exists. A file that exists but can't be read (on iOS: a
    /// complete-protection file while the device is locked) throws, so a caller can't
    /// mistake it for "never saved" and write defaults over it.
    public func getBlob(type: String, id: UUID) throws -> Data? {
        let url = fileURL(type: type, id: id)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return try Data(contentsOf: url)
    }

    public func deleteBlob(type: String, id: UUID) throws {
        let url = fileURL(type: type, id: id)
        if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
    }

    /// Marks `type`'s directory (creating it if needed) as excluded from iCloud and
    /// computer backups. iOS applies the flag to everything inside the directory,
    /// including files written later. A no-op where the platform has no backup flag.
    public func excludeFromBackup(type: String) throws {
        let dir = typeDir(type)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        #if canImport(Darwin)
        var flagged = dir
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try flagged.setResourceValues(values)
        #endif
    }

    public func listBlobs(type: String) throws -> [(id: UUID, data: Data)] {
        let dir = typeDir(type)
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else { return [] }
        var out: [(id: UUID, data: Data)] = []
        for name in names {
            guard name.hasSuffix(".rec"),
                  let id = UUID(uuidString: String(name.dropLast(4))),  // strip ".rec"; skip unparseable
                  let data = try? Data(contentsOf: dir.appendingPathComponent(name)) else { continue }
            out.append((id: id, data: data))
        }
        return out
    }

    /// The ids of the `<uuid>.rec` entries under `type`, from the file names alone: a
    /// record that exists but can't be read now (a locked device, an I/O error) is still
    /// listed, unlike in `listBlobs`. Empty when the type's directory doesn't exist;
    /// throws when it exists but can't be listed.
    public func listIDs(type: String) throws -> [UUID] {
        let dir = typeDir(type)
        guard FileManager.default.fileExists(atPath: dir.path) else { return [] }
        return try FileManager.default.contentsOfDirectory(atPath: dir.path).compactMap { name in
            guard name.hasSuffix(".rec") else { return nil }
            return UUID(uuidString: String(name.dropLast(4)))   // strip ".rec"; skip unparseable
        }
    }
}
