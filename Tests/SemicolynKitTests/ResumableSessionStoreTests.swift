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

final class ResumableSessionStoreTests: XCTestCase {
    func testStorageSeamsExist() {
        XCTAssertEqual(RecordType.resumableSession.rawValue, "resumableSession")
        let id = UUID()
        XCTAssertEqual(SecretRef.resumeSecret(sessionID: id), SecretRef.resumeSecret(sessionID: id))
    }

    func testRecordRoundTripsThroughCodable() throws {
        let r = ResumableSession(sessionID: UUID(), hostID: UUID(), transport: .mosh,
                                 host: "server01.example.io", port: 60001,
                                 tmuxSessionName: "semicolyn", lastConnectedAt: Date(timeIntervalSince1970: 1_000))
        let data = try JSONEncoder().encode(r)
        let back = try JSONDecoder().decode(ResumableSession.self, from: data)
        XCTAssertEqual(back, r)
        XCTAssertEqual(back.transport, .mosh)
        XCTAssertNil(ResumableSession(sessionID: UUID(), hostID: UUID(), transport: .ssh,
                                      host: "h", port: 22, tmuxSessionName: nil,
                                      lastConnectedAt: Date(timeIntervalSince1970: 0)).tmuxSessionName)
    }

    private func makeStore(hostIDs: Set<UUID>) -> ResumableSessionStore {
        makeStoreWithRecords(hostIDs: hostIDs).store
    }

    private func makeStoreWithRecords(hostIDs: Set<UUID>)
        -> (store: ResumableSessionStore, records: EncryptedRecordStore, secrets: InMemorySecretStore) {
        let records = EncryptedRecordStore(backend: InMemoryBlobStore(), key: SymmetricKey(size: .bits256))
        let secrets = InMemorySecretStore()
        let store = ResumableSessionStore(records: records, secrets: secrets,
                                          hostExists: { hostIDs.contains($0) })
        return (store, records, secrets)
    }

    /// The record shape an Eternal Terminal session saved before ET was removed.
    private struct LegacyETRecord: Encodable {
        let sessionID: UUID
        let hostID: UUID
        let transport = "et"
        let host = "et.example"
        let port = 2022
        let tmuxSessionName: String? = nil
        let lastConnectedAt = Date(timeIntervalSince1970: 50)
    }

    private func rec(_ t: Transport, host: UUID, at ts: TimeInterval) -> ResumableSession {
        ResumableSession(sessionID: UUID(), hostID: host, transport: t, host: "h", port: 1,
                         tmuxSessionName: nil, lastConnectedAt: Date(timeIntervalSince1970: ts))
    }

    func testUpsertAndAllRoundTrips() throws {
        let h = UUID(); let store = makeStore(hostIDs: [h])
        let r = rec(.mosh, host: h, at: 10)
        try store.upsert(r, secret: Data([1, 2, 3]))
        XCTAssertEqual(try store.all(), [r])
        XCTAssertTrue(store.hasSecret(sessionID: r.sessionID))
    }

    func testAllIsMostRecentFirst() throws {
        let h = UUID(); let store = makeStore(hostIDs: [h])
        let older = rec(.mosh, host: h, at: 10); let newer = rec(.mosh, host: h, at: 20)
        try store.upsert(older, secret: Data([1])); try store.upsert(newer, secret: Data([2]))
        XCTAssertEqual(try store.all().map(\.sessionID), [newer.sessionID, older.sessionID])
    }

    func testRemoveDropsRecordAndSecret() throws {
        let h = UUID(); let store = makeStore(hostIDs: [h])
        let r = rec(.mosh, host: h, at: 5); try store.upsert(r, secret: Data([9]))
        try store.remove(sessionID: r.sessionID)
        XCTAssertEqual(try store.all(), [])
        XCTAssertFalse(store.hasSecret(sessionID: r.sessionID))
    }

    func testReconcilePrunesSecretlessMoshRecord() throws {
        let h = UUID(); let store = makeStore(hostIDs: [h])
        let r = rec(.mosh, host: h, at: 5); try store.upsert(r, secret: nil)   // mosh needs a secret
        let pruned = try store.reconcile()
        XCTAssertEqual(pruned, [r.sessionID])
        XCTAssertEqual(try store.all(), [])
    }

    func testReconcilePrunesDeadHostRecord() throws {
        let h = UUID(); let dead = UUID(); let store = makeStore(hostIDs: [h])
        let r = rec(.mosh, host: dead, at: 5); try store.upsert(r, secret: Data([1]))
        XCTAssertEqual(try store.reconcile(), [r.sessionID])
        XCTAssertFalse(store.hasSecret(sessionID: r.sessionID))   // secret pruned too
    }

    func testReconcileKeepsRawRecordWithoutSecret() throws {
        let h = UUID(); let store = makeStore(hostIDs: [h])
        let r = rec(.ssh, host: h, at: 5); try store.upsert(r, secret: nil)   // raw needs no secret
        XCTAssertEqual(try store.reconcile(), [])
        XCTAssertEqual(try store.all(), [r])
    }

    /// A saved ET record (transport removed 2026-12) still loads, so the other records
    /// keep loading too, and reconcile prunes it and its secret even though its host
    /// still exists and the secret is present.
    func testReconcilePrunesLegacyETRecordAndSecret() throws {
        let h = UUID()
        let (store, records, secrets) = makeStoreWithRecords(hostIDs: [h])
        let legacy = LegacyETRecord(sessionID: UUID(), hostID: h)
        try records.put(legacy, type: .resumableSession, id: legacy.sessionID)
        try secrets.setSecret(Data([7]), for: .resumeSecret(sessionID: legacy.sessionID))
        let mosh = rec(.mosh, host: h, at: 10); try store.upsert(mosh, secret: Data([1]))

        let loaded = try store.all()
        XCTAssertEqual(loaded.map(\.sessionID), [legacy.sessionID, mosh.sessionID])
        XCTAssertEqual(loaded.map(\.isRetired), [true, false])

        XCTAssertEqual(try store.reconcile(), [legacy.sessionID])
        XCTAssertEqual(try store.all(), [mosh])
        XCTAssertFalse(store.hasSecret(sessionID: legacy.sessionID))
        XCTAssertTrue(store.hasSecret(sessionID: mosh.sessionID))
    }
}
