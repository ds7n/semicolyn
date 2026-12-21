// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import XCTest
import Foundation
#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
@testable import SemicolynKit

/// A secret store whose reads fail for chosen refs (a Keychain error), everything else
/// delegating to an in-memory store.
private struct FailingReadSecretStore: SecretStore {
    struct ReadFailed: Error, Equatable {}
    let base = InMemorySecretStore()
    let failingReads: Set<SecretRef>

    func setSecret(_ data: Data, for ref: SecretRef) throws { try base.setSecret(data, for: ref) }
    func getSecret(_ ref: SecretRef) throws -> Data? {
        if failingReads.contains(ref) { throw ReadFailed() }
        return try base.getSecret(ref)
    }
    func deleteSecret(_ ref: SecretRef) throws { try base.deleteSecret(ref) }
}

/// A blob store whose deletes of one type fail, everything else delegating.
private final class FailingDeleteBlobStore: BlobStore {
    struct DeleteFailed: Error, Equatable {}
    let base = InMemoryBlobStore()
    let failingType: String

    init(failingType: String) { self.failingType = failingType }

    func putBlob(_ data: Data, type: String, id: UUID) throws { try base.putBlob(data, type: type, id: id) }
    func getBlob(type: String, id: UUID) throws -> Data? { try base.getBlob(type: type, id: id) }
    func deleteBlob(type: String, id: UUID) throws {
        if type == failingType { throw DeleteFailed() }
        try base.deleteBlob(type: type, id: id)
    }
    func listBlobs(type: String) throws -> [(id: UUID, data: Data)] { try base.listBlobs(type: type) }
}

/// Telling "nothing saved" apart from "saved but unreadable" in the resume stores, so a
/// failed read never deletes, replaces or gives up on a session.
final class ResumeSavedReadTests: XCTestCase {
    private let liveHost = UUID()
    private var dir: URL!

    override func setUp() {
        super.setUp()
        dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("savedread-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: dir)
        super.tearDown()
    }

    private func session(host: UUID, at ts: TimeInterval = 1, transport: Transport = .mosh) -> ResumableSession {
        ResumableSession(sessionID: UUID(), hostID: host, transport: transport, host: "h", port: 60001,
                         tmuxSessionName: nil, lastConnectedAt: Date(timeIntervalSince1970: ts))
    }

    /// Makes the record file for `(type, id)` unreadable: a directory where the file goes,
    /// so `Data(contentsOf:)` throws (works as root too).
    private func makeUnreadable(type: RecordType, id: UUID) throws {
        let path = dir.appendingPathComponent(type.rawValue, isDirectory: true)
            .appendingPathComponent("\(id.uuidString).rec", isDirectory: true)
        try FileManager.default.createDirectory(at: path, withIntermediateDirectories: true)
    }

    // MARK: - SavedRead

    func testMayExistIsTrueOnlyForFoundAndUnreadable() {
        XCTAssertTrue(SavedRead<Int>.found(1).mayExist)
        XCTAssertTrue(SavedRead<Int>.unreadable(reason: "io").mayExist)
        XCTAssertFalse(SavedRead<Int>.absent.mayExist)
        XCTAssertFalse(SavedRead<Int>.corrupt.mayExist)
    }

    func testValueAndLabelPerCase() {
        XCTAssertEqual(SavedRead<Int>.found(7).value, 7)
        XCTAssertNil(SavedRead<Int>.absent.value)
        XCTAssertNil(SavedRead<Int>.corrupt.value)
        XCTAssertNil(SavedRead<Int>.unreadable(reason: "io").value)
        XCTAssertEqual([SavedRead<Int>.found(7), .absent, .corrupt, .unreadable(reason: "x")].map(\.label),
                       ["found", "absent", "corrupt", "unreadable"])
    }

    // MARK: - EncryptedRecordStore.read

    func testReadClassifiesFoundAbsentCorruptUnreadable() throws {
        let blobs = FileBlobStore(directory: dir)
        let key = SymmetricKey(size: .bits256)
        let records = EncryptedRecordStore(backend: blobs, key: key)
        let found = session(host: liveHost), foreign = session(host: liveHost), broken = session(host: liveHost)
        try records.put(found, type: .resumableSession, id: found.sessionID)
        try EncryptedRecordStore(backend: blobs, key: SymmetricKey(size: .bits256))
            .put(foreign, type: .resumableSession, id: foreign.sessionID)
        try makeUnreadable(type: .resumableSession, id: broken.sessionID)

        XCTAssertEqual(records.read(.resumableSession, id: found.sessionID, as: ResumableSession.self), .found(found))
        XCTAssertEqual(records.read(.resumableSession, id: UUID(), as: ResumableSession.self), .absent)
        XCTAssertEqual(records.read(.resumableSession, id: foreign.sessionID, as: ResumableSession.self), .corrupt)
        guard case .unreadable = records.read(.resumableSession, id: broken.sessionID, as: ResumableSession.self) else {
            return XCTFail("a record that can't be read must be .unreadable, not absent or corrupt")
        }
    }

    // A record that opens but isn't the expected shape is corrupt (never "absent").
    func testReadOfWrongShapeIsCorrupt() throws {
        let records = EncryptedRecordStore(backend: InMemoryBlobStore(), key: SymmetricKey(size: .bits256))
        let id = UUID()
        try records.put(Data([1, 2, 3]), type: .resumableSession, id: id)
        XCTAssertEqual(records.read(.resumableSession, id: id, as: ResumableSession.self), .corrupt)
    }

    // MARK: - FileBlobStore.listIDs

    // Lists an unreadable record (listBlobs skips it), ignores non-record names.
    func testListIDsIncludesUnreadableRecordsAndSkipsOtherNames() throws {
        let blobs = FileBlobStore(directory: dir)
        let readable = UUID(), unreadable = UUID()
        try blobs.putBlob(Data([1]), type: "moshState", id: readable)
        try makeUnreadable(type: .moshState, id: unreadable)
        try Data([9]).write(to: dir.appendingPathComponent("moshState/notes.txt"))
        try Data([9]).write(to: dir.appendingPathComponent("moshState/not-a-uuid.rec"))

        XCTAssertEqual(Set(try blobs.listIDs(type: "moshState")), [readable, unreadable])
        XCTAssertEqual(try blobs.listBlobs(type: "moshState").map(\.id), [readable])
    }

    func testListIDsOfMissingTypeIsEmpty() throws {
        XCTAssertEqual(try FileBlobStore(directory: dir).listIDs(type: "never-written"), [])
    }

    // MARK: - ResumableSessionStore

    func testRecordLooksUpOnlyThatSession() throws {
        let records = EncryptedRecordStore(backend: InMemoryBlobStore(), key: SymmetricKey(size: .bits256))
        let store = ResumableSessionStore(records: records, secrets: InMemorySecretStore(), hostExists: { _ in true })
        let older = session(host: liveHost, at: 1), newer = session(host: liveHost, at: 2)
        try store.upsert(older, secret: Data([1])); try store.upsert(newer, secret: Data([2]))

        XCTAssertEqual(store.record(sessionID: older.sessionID), .found(older))
        XCTAssertEqual(store.record(sessionID: UUID()), .absent)
    }

    func testSecretReadTellsAbsentFromUnreadable() throws {
        let ok = UUID(), missing = UUID(), failing = UUID()
        let secrets = FailingReadSecretStore(failingReads: [.resumeSecret(sessionID: failing)])
        try secrets.setSecret(Data([5]), for: .resumeSecret(sessionID: ok))
        let store = ResumableSessionStore(
            records: EncryptedRecordStore(backend: InMemoryBlobStore(), key: SymmetricKey(size: .bits256)),
            secrets: secrets, hostExists: { _ in true })

        XCTAssertEqual(store.secretRead(sessionID: ok), .found(Data([5])))
        XCTAssertEqual(store.secretRead(sessionID: missing), .absent)
        guard case .unreadable = store.secretRead(sessionID: failing) else {
            return XCTFail("a Keychain read error must be .unreadable, not .absent")
        }
        XCTAssertFalse(store.hasSecret(sessionID: failing))   // the Bool view stays "not usable"
    }

    // A Mosh record whose secret can't be read is NOT pruned as secretless; one whose
    // secret is really missing still is.
    func testReconcileKeepsMoshRecordWhoseSecretIsUnreadable() throws {
        let unreadableSecret = session(host: liveHost), noSecret = session(host: liveHost)
        let secrets = FailingReadSecretStore(failingReads: [.resumeSecret(sessionID: unreadableSecret.sessionID)])
        let records = EncryptedRecordStore(backend: InMemoryBlobStore(), key: SymmetricKey(size: .bits256))
        let mosh = MoshStateBlobStore(records: records)
        let store = ResumableSessionStore(records: records, secrets: secrets, hostExists: { _ in true })
        try store.upsert(unreadableSecret, secret: Data([1]))
        try store.upsert(noSecret, secret: nil)
        try mosh.put(Data([0xA]), sessionID: unreadableSecret.sessionID)

        let report = try store.reconcileReport()

        XCTAssertEqual(report.pruned, [noSecret.sessionID])
        XCTAssertEqual(store.record(sessionID: unreadableSecret.sessionID), .found(unreadableSecret))
        XCTAssertEqual(try mosh.get(sessionID: unreadableSecret.sessionID), Data([0xA]))
    }

    // One record that can't be opened no longer blocks the rest: it is pruned (with its
    // secret and snapshot) and reported as corrupt; the good record stays resumable.
    func testReconcilePrunesCorruptRecordWithItsSecretAndSnapshot() throws {
        let backend = InMemoryBlobStore()
        let records = EncryptedRecordStore(backend: backend, key: SymmetricKey(size: .bits256))
        let mosh = MoshStateBlobStore(records: records)
        let secrets = InMemorySecretStore()
        let store = ResumableSessionStore(records: records, secrets: secrets, hostExists: { _ in true })
        let good = session(host: liveHost, at: 2), bad = session(host: liveHost, at: 3)
        try store.upsert(good, secret: Data([1]))
        try EncryptedRecordStore(backend: backend, key: SymmetricKey(size: .bits256))
            .put(bad, type: .resumableSession, id: bad.sessionID)
        try secrets.setSecret(Data([2]), for: .resumeSecret(sessionID: bad.sessionID))
        try mosh.put(Data([0xB]), sessionID: bad.sessionID)
        XCTAssertThrowsError(try store.all())   // fail-closed listing: the old failure mode

        let report = try store.reconcileReport()

        XCTAssertEqual(report, ResumeReconcileReport(pruned: [bad.sessionID], corrupt: [bad.sessionID], unreadable: []))
        XCTAssertEqual(try store.all(), [good])
        XCTAssertNil(try secrets.getSecret(.resumeSecret(sessionID: bad.sessionID)))
        XCTAssertEqual(try records.ids(.moshState), [])
    }

    // A record that can't be read this time is kept with its snapshot, reported as
    // unreadable, and skipped (not fatal) when listing what can be resumed.
    func testReconcileKeepsUnreadableRecordAndItsSnapshot() throws {
        let records = EncryptedRecordStore(backend: FileBlobStore(directory: dir), key: SymmetricKey(size: .bits256))
        let mosh = MoshStateBlobStore(records: records)
        let store = ResumableSessionStore(records: records, secrets: InMemorySecretStore(), hostExists: { _ in true })
        let good = session(host: liveHost, at: 2)
        try store.upsert(good, secret: Data([1]))
        let lockedID = UUID()
        try makeUnreadable(type: .resumableSession, id: lockedID)
        try mosh.put(Data([0xC]), sessionID: lockedID)

        let report = try store.reconcileReport()

        XCTAssertEqual(report, ResumeReconcileReport(pruned: [], corrupt: [], unreadable: [lockedID]))
        XCTAssertEqual(try mosh.get(sessionID: lockedID), Data([0xC]))
        let readable = try store.allReadable()
        XCTAssertEqual(readable.records, [good])
        XCTAssertEqual(readable.skipped, [lockedID])
    }

    func testAllReadableIsMostRecentFirst() throws {
        let records = EncryptedRecordStore(backend: InMemoryBlobStore(), key: SymmetricKey(size: .bits256))
        let store = ResumableSessionStore(records: records, secrets: InMemorySecretStore(), hostExists: { _ in true })
        let older = session(host: liveHost, at: 10), newer = session(host: liveHost, at: 20)
        try store.upsert(older, secret: Data([1])); try store.upsert(newer, secret: Data([2]))
        XCTAssertEqual(try store.allReadable().records.map(\.sessionID), [newer.sessionID, older.sessionID])
        XCTAssertEqual(try store.allReadable().skipped, [])
    }

    // A prune that fails (a delete throws) still lets the sweep run: the orphan snapshot
    // goes, the snapshot of the session whose record could not be deleted stays, and the
    // pruning error surfaces afterwards.
    func testSweepRunsWhenAPruneDeleteFails() throws {
        let backend = FailingDeleteBlobStore(failingType: RecordType.resumableSession.rawValue)
        let records = EncryptedRecordStore(backend: backend, key: SymmetricKey(size: .bits256))
        let mosh = MoshStateBlobStore(records: records)
        let store = ResumableSessionStore(records: records, secrets: InMemorySecretStore(),
                                          hostExists: { _ in false })   // every host deleted
        let dead = session(host: UUID())
        try store.upsert(dead, secret: Data([1]))
        try mosh.put(Data([0x1]), sessionID: dead.sessionID)
        let orphan = UUID()
        try mosh.put(Data([0x2]), sessionID: orphan)

        XCTAssertThrowsError(try store.reconcile()) { error in
            XCTAssertEqual(error as? FailingDeleteBlobStore.DeleteFailed, FailingDeleteBlobStore.DeleteFailed())
        }
        XCTAssertEqual(try records.ids(.moshState), [dead.sessionID])
    }

    // MARK: - MoshStateBlobStore.load

    func testMoshStateLoadClassifies() throws {
        let blobs = FileBlobStore(directory: dir)
        let records = EncryptedRecordStore(backend: blobs, key: SymmetricKey(size: .bits256))
        let mosh = MoshStateBlobStore(records: records)
        let saved = UUID(), foreign = UUID(), locked = UUID()
        try mosh.put(Data([0x42]), sessionID: saved)
        try EncryptedRecordStore(backend: blobs, key: SymmetricKey(size: .bits256))
            .put(Data([0x43]), type: .moshState, id: foreign)
        try makeUnreadable(type: .moshState, id: locked)

        XCTAssertEqual(mosh.load(sessionID: saved), .found(Data([0x42])))
        XCTAssertEqual(mosh.load(sessionID: UUID()), .absent)
        XCTAssertEqual(mosh.load(sessionID: foreign), .corrupt)
        guard case .unreadable = mosh.load(sessionID: locked) else {
            return XCTFail("saved state that can't be read must not look like no saved state")
        }
    }
}
