// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import XCTest
@testable import SemicolynKit

/// The last tmux window per host and session, restored by the next launch.
final class TmuxWindowMemoryTests: XCTestCase {
    private let hostA = UUID(uuidString: "11111111-1111-1111-1111-111111111111")!
    private let hostB = UUID(uuidString: "22222222-2222-2222-2222-222222222222")!

    func testRememberedWindowIsReturnedForTheSameHostAndSessionOnly() {
        var memory = TmuxWindowMemory(stored: nil)
        XCTAssertTrue(memory.remember("@14", hostID: hostA, sessionName: "main"))
        XCTAssertEqual(memory.window(hostID: hostA, sessionName: "main"), "@14")
        XCTAssertNil(memory.window(hostID: hostA, sessionName: "work"))
        XCTAssertNil(memory.window(hostID: hostB, sessionName: "main"))
    }

    func testLaterWindowReplacesEarlierOne() {
        var memory = TmuxWindowMemory(stored: nil)
        memory.remember("@1", hostID: hostA, sessionName: "main")
        XCTAssertTrue(memory.remember("@2", hostID: hostA, sessionName: "main"))
        XCTAssertEqual(memory.window(hostID: hostA, sessionName: "main"), "@2")
        XCTAssertEqual(memory.entries.count, 1)
    }

    /// Titles arrive on every command change: the same id again is not a change, so the
    /// App skips the UserDefaults write.
    func testSameWindowAgainIsNotAChange() {
        var memory = TmuxWindowMemory(stored: nil)
        memory.remember("@5", hostID: hostA, sessionName: "main")
        XCTAssertFalse(memory.remember("@5", hostID: hostA, sessionName: "main"))
    }

    /// Never remembered, so never typed into a launch.
    func testInvalidWindowIDIsNotRemembered() {
        var memory = TmuxWindowMemory(stored: nil)
        memory.remember("@5", hostID: hostA, sessionName: "main")
        for bad in ["", "5", "@", "@5;x", "@1234567890"] {
            XCTAssertFalse(memory.remember(bad, hostID: hostA, sessionName: "main"), bad)
        }
        XCTAssertEqual(memory.window(hostID: hostA, sessionName: "main"), "@5")
    }

    func testRoundTripsThroughItsStoredDictionary() {
        var memory = TmuxWindowMemory(stored: nil)
        memory.remember("@3", hostID: hostA, sessionName: "main")
        memory.remember("@9", hostID: hostB, sessionName: "semicolyn")
        let reread = TmuxWindowMemory(stored: memory.entries as Any)
        XCTAssertEqual(reread, memory)
        XCTAssertEqual(reread.window(hostID: hostB, sessionName: "semicolyn"), "@9")
    }

    /// A corrupt or tampered stored value never yields an id the launch would type.
    func testStoredValueIsValidatedOnRead() {
        let key = hostA.uuidString + "/main"
        XCTAssertEqual(TmuxWindowMemory(stored: "not a dictionary").entries, [:])
        XCTAssertEqual(TmuxWindowMemory(stored: [key: 7]).entries, [:])
        let mixed = TmuxWindowMemory(stored: [key: "@4", hostB.uuidString + "/main": "@4';rm -rf ~"])
        XCTAssertEqual(mixed.entries, [key: "@4"])
        XCTAssertNil(mixed.window(hostID: hostB, sessionName: "main"))
    }

    /// Deleting a host drops only its windows, for every session.
    func testForgetDropsOnlyThatHost() {
        var memory = TmuxWindowMemory(stored: nil)
        memory.remember("@3", hostID: hostA, sessionName: "main")
        memory.remember("@4", hostID: hostA, sessionName: "work")
        memory.remember("@9", hostID: hostB, sessionName: "main")
        XCTAssertTrue(memory.forget(hostID: hostA))
        XCTAssertEqual(memory.entries, [hostB.uuidString + "/main": "@9"])
        XCTAssertFalse(memory.forget(hostID: hostA))   // nothing left to drop
        XCTAssertEqual(memory.window(hostID: hostB, sessionName: "main"), "@9")
    }
}
