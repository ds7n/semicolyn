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

/// A list sealed with the store's key whose names were never checked (a payload the app
/// did not write), to show that reading never hands such a name on.
private struct UncheckedNames: Codable {
    let names: [String]
}

/// App sessions left behind on a host, kept until the next connection to it retires
/// them: only app session names, at most eight per host, each taken exactly once.
final class StaleMobileSessionStoreTests: XCTestCase {
    private let key = SymmetricKey(size: .bits256)
    private let hostA = UUID()
    private let hostB = UUID()
    private var dir: URL!

    override func setUp() {
        super.setUp()
        dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("stale-mobile-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: dir)
        super.tearDown()
    }

    private func makeStore(_ backend: BlobStore = InMemoryBlobStore()) -> StaleMobileSessionStore {
        StaleMobileSessionStore(records: EncryptedRecordStore(backend: backend, key: key))
    }

    /// `n` distinct app session names, oldest first.
    private func names(_ n: Int) -> [String] {
        (1...n).map { "work-mobile-n\($0)" }
    }

    /// Makes the record file for `id` unreadable: a directory where the file goes, so
    /// reading it throws an I/O error (works as root too).
    private func makeUnreadable(id: UUID) throws {
        let path = dir.appendingPathComponent(RecordType.staleMobileSessions.rawValue, isDirectory: true)
            .appendingPathComponent("\(id.uuidString).rec", isDirectory: true)
        try FileManager.default.createDirectory(at: path, withIntermediateDirectories: true)
    }

    private func assertUnreadable(_ body: () throws -> Void, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertThrowsError(try body(), file: file, line: line) { error in
            guard case StaleMobileSessionStoreError.unreadable = error else {
                return XCTFail("expected .unreadable, got \(error)", file: file, line: line)
            }
        }
    }

    // MARK: - add, then take

    func testANotedSessionIsTakenOnceThenGone() throws {
        let store = makeStore()
        try store.add("work-mobile-a1b2c3d4", hostID: hostA)
        XCTAssertEqual(try store.take(hostID: hostA), ["work-mobile-a1b2c3d4"])
        XCTAssertEqual(try store.take(hostID: hostA), [])
    }

    func testNothingNotedTakesEmpty() throws {
        XCTAssertEqual(try makeStore().take(hostID: hostA), [])
    }

    func testNamesAreTakenOldestFirst() throws {
        let store = makeStore()
        for name in names(3) { try store.add(name, hostID: hostA) }
        XCTAssertEqual(try store.take(hostID: hostA), ["work-mobile-n1", "work-mobile-n2", "work-mobile-n3"])
    }

    func testAddReturnsTheListAsSaved() throws {
        let store = makeStore()
        try store.add("work-mobile-n1", hostID: hostA)
        let saved = try store.add("work-mobile-n2", hostID: hostA)
        XCTAssertEqual(saved.names, ["work-mobile-n1", "work-mobile-n2"])
    }

    func testEachHostKeepsItsOwnList() throws {
        let store = makeStore()
        try store.add("work-mobile-aaa", hostID: hostA)
        try store.add("main-mobile-bbb", hostID: hostB)
        XCTAssertEqual(try store.take(hostID: hostB), ["main-mobile-bbb"])
        XCTAssertEqual(try store.take(hostID: hostA), ["work-mobile-aaa"])
    }

    func testANameNotedTwiceIsKeptOnceAsTheNewest() throws {
        let store = makeStore()
        try store.add("work-mobile-a", hostID: hostA)
        try store.add("work-mobile-b", hostID: hostA)
        try store.add("work-mobile-a", hostID: hostA)
        XCTAssertEqual(try store.take(hostID: hostA), ["work-mobile-b", "work-mobile-a"])
    }

    func testClearForgetsTheHostsList() throws {
        let store = makeStore()
        try store.add("work-mobile-a", hostID: hostA)
        try store.add("work-mobile-b", hostID: hostB)
        try store.clear(hostID: hostA)
        XCTAssertEqual(try store.take(hostID: hostA), [])
        XCTAssertEqual(try store.take(hostID: hostB), ["work-mobile-b"])
    }

    func testListOutlivesTheStoreThatWroteIt() throws {
        let backend = FileBlobStore(directory: dir)
        try makeStore(backend).add("work-mobile-a1b2c3d4", hostID: hostA)
        XCTAssertEqual(try makeStore(backend).take(hostID: hostA), ["work-mobile-a1b2c3d4"])
    }

    // MARK: - cap (BVA around maxNames = 8)

    func testSevenNamesAreAllKept() throws {
        let store = makeStore()
        for name in names(7) { try store.add(name, hostID: hostA) }
        XCTAssertEqual(try store.take(hostID: hostA), names(7))
    }

    func testEightNamesAreAllKept() throws {
        let store = makeStore()
        for name in names(8) { try store.add(name, hostID: hostA) }
        XCTAssertEqual(try store.take(hostID: hostA), names(8))
    }

    func testANinthNameDropsTheOldest() throws {
        let store = makeStore()
        for name in names(9) { try store.add(name, hostID: hostA) }
        XCTAssertEqual(try store.take(hostID: hostA), Array(names(9).dropFirst()))
    }

    func testTenNamesDropTheTwoOldest() throws {
        let store = makeStore()
        for name in names(10) { try store.add(name, hostID: hostA) }
        XCTAssertEqual(try store.take(hostID: hostA), Array(names(10).dropFirst(2)))
    }

    // MARK: - only app session names (EP + BVA on the name rules)

    func testNamesAtTheirLimitsAreAccepted() throws {
        let store = makeStore()
        let longestBase = String(repeating: "b", count: maxTmuxSessionNameLength) + "-mobile-x"
        let longestNonce = "work-mobile-" + String(repeating: "n", count: 16)
        let shortest = "w-mobile-1"
        for name in [longestBase, longestNonce, shortest] { try store.add(name, hostID: hostA) }
        XCTAssertEqual(try store.take(hostID: hostA), [longestBase, longestNonce, shortest])
    }

    func testANameThatIsNotAnAppSessionIsRefusedAndNothingIsWritten() throws {
        let store = makeStore()
        try store.add("work-mobile-keep", hostID: hostA)
        let refused: [String] = [
            "work",                                                                // the user's own session
            "",                                                                      // empty
            "work-mobile-",                                                          // no nonce (0 chars)
            "work-mobile-" + String(repeating: "n", count: 17),                     // nonce 17 chars
            "-mobile-abc",                                                           // no base
            String(repeating: "b", count: maxTmuxSessionNameLength + 1) + "-mobile-x", // base 30 chars
            "work-mobile-a;reboot",                                                  // shell metacharacter
            "work-mobile-a b",                                                       // space
            "work-mobile-a'b",                                                       // quote
        ]
        for name in refused {
            XCTAssertThrowsError(try store.add(name, hostID: hostA), "\(name)") { error in
                XCTAssertEqual(error as? StaleMobileSessionStoreError, .invalidName, "\(name)")
            }
        }
        XCTAssertEqual(try store.take(hostID: hostA), ["work-mobile-keep"])
    }

    func testAnInvalidNameIsRefusedEvenWhenNothingIsSaved() throws {
        let backend = InMemoryBlobStore()
        let store = makeStore(backend)
        XCTAssertThrowsError(try store.add("work", hostID: hostA)) { error in
            XCTAssertEqual(error as? StaleMobileSessionStoreError, .invalidName)
        }
        XCTAssertNil(try backend.getBlob(type: RecordType.staleMobileSessions.rawValue, id: hostA))
    }

    func testListAddRefusesAnInvalidNameAndKeepsItsNames() throws {
        var list = StaleMobileSessions(names: ["work-mobile-a"])
        do {
            try list.add("work;reboot")
            XCTFail("expected .invalidName")
        } catch {
            XCTAssertEqual(error as? StaleMobileSessionStoreError, .invalidName)
        }
        XCTAssertEqual(list.names, ["work-mobile-a"])
    }

    /// Reading never hands on a name the app would not have written: anything that is not
    /// an app session name is left out, duplicates are kept once and only the newest
    /// eight stay.
    func testReadingFiltersUncheckedNames() throws {
        let backend = InMemoryBlobStore()
        let records = EncryptedRecordStore(backend: backend, key: key)
        let unchecked = ["x;reboot", "work-mobile-a1", "work", "work-mobile-a1"] + names(8)
        try records.put(UncheckedNames(names: unchecked), type: .staleMobileSessions, id: hostA)
        XCTAssertEqual(try makeStore(backend).take(hostID: hostA), names(8))
    }

    func testReadingKeepsValidUncheckedNamesInOrder() throws {
        let backend = InMemoryBlobStore()
        let records = EncryptedRecordStore(backend: backend, key: key)
        try records.put(UncheckedNames(names: ["work-mobile-b", "$(reboot)", "work-mobile-a"]),
                        type: .staleMobileSessions, id: hostA)
        XCTAssertEqual(try makeStore(backend).take(hostID: hostA), ["work-mobile-b", "work-mobile-a"])
    }

    func testListRoundTripsThroughCoding() throws {
        let list = StaleMobileSessions(names: ["work-mobile-a", "main-mobile-b"])
        let decoded = try JSONDecoder().decode(StaleMobileSessions.self, from: JSONEncoder().encode(list))
        XCTAssertEqual(decoded, list)
        XCTAssertEqual(decoded.names, ["work-mobile-a", "main-mobile-b"])
    }

    // MARK: - a saved list that can't be opened, or can't be read now

    func testACorruptListIsTakenAsEmptyAndRemoved() throws {
        let backend = InMemoryBlobStore()
        let otherKey = SymmetricKey(size: .bits256)
        try EncryptedRecordStore(backend: backend, key: otherKey)
            .put(StaleMobileSessions(names: ["work-mobile-old"]), type: .staleMobileSessions, id: hostA)
        XCTAssertEqual(try makeStore(backend).take(hostID: hostA), [])
        XCTAssertNil(try backend.getBlob(type: RecordType.staleMobileSessions.rawValue, id: hostA))
    }

    func testAddReplacesACorruptList() throws {
        let backend = InMemoryBlobStore()
        let otherKey = SymmetricKey(size: .bits256)
        try EncryptedRecordStore(backend: backend, key: otherKey)
            .put(StaleMobileSessions(names: ["work-mobile-old"]), type: .staleMobileSessions, id: hostA)
        let saved = try makeStore(backend).add("work-mobile-new", hostID: hostA)
        XCTAssertEqual(saved.names, ["work-mobile-new"])
        XCTAssertEqual(try makeStore(backend).take(hostID: hostA), ["work-mobile-new"])
    }

    func testAnUnreadableListIsNotOverwrittenByAdd() throws {
        let store = makeStore(FileBlobStore(directory: dir))
        try makeUnreadable(id: hostA)
        assertUnreadable { _ = try store.add("work-mobile-new", hostID: hostA) }
        var isDirectory: ObjCBool = false
        let path = dir.appendingPathComponent(RecordType.staleMobileSessions.rawValue)
            .appendingPathComponent("\(hostA.uuidString).rec").path
        XCTAssertTrue(FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory))
        XCTAssertTrue(isDirectory.boolValue, "the unreadable entry was replaced")
    }

    func testAnUnreadableListIsKeptByTake() throws {
        let store = makeStore(FileBlobStore(directory: dir))
        try makeUnreadable(id: hostA)
        assertUnreadable { _ = try store.take(hostID: hostA) }
        let path = dir.appendingPathComponent(RecordType.staleMobileSessions.rawValue)
            .appendingPathComponent("\(hostA.uuidString).rec").path
        XCTAssertTrue(FileManager.default.fileExists(atPath: path))
    }

    func testAnUnreadableListLeavesOtherHostsAlone() throws {
        let store = makeStore(FileBlobStore(directory: dir))
        try store.add("main-mobile-b", hostID: hostB)
        try makeUnreadable(id: hostA)
        assertUnreadable { _ = try store.take(hostID: hostA) }
        XCTAssertEqual(try store.take(hostID: hostB), ["main-mobile-b"])
    }

    // MARK: - backups

    func testTheListsStayOutOfBackups() {
        XCTAssertEqual(backupExcludedRecordTypes, [.resumableSession, .moshState, .staleMobileSessions])
    }
}
