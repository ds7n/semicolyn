// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import XCTest
@testable import SemicolynKit

/// Guards the shipped `english_trigrams_v1.bin`: it must parse with the app's reader
/// and still answer common pairs sensibly, so a broken or partial rebuild fails CI
/// instead of silently shipping.
final class ShippedTrigramTableTests: XCTestCase {
    private func shippedTable() throws -> EnglishTrigramTable {
        let repo = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let url = repo.appendingPathComponent("App/Resources/predictor/english_trigrams_v1.bin")
        let bytes = [UInt8](try Data(contentsOf: url))
        return try XCTUnwrap(EnglishTrigramTable(deserializing: bytes), "shipped table must parse")
    }

    func testShippedTableHasTheBudgetedPairCount() throws {
        XCTAssertEqual(try shippedTable().pairCount, 60_000)
    }

    func testCommonPairsHaveTheirExpectedTopSuccessor() throws {
        let table = try shippedTable()
        XCTAssertEqual(table.successors(of: "thank", "you", limit: 1).first?.text, "for")
        XCTAssertEqual(table.successors(of: "i", "want", limit: 1).first?.text, "to")
        XCTAssertEqual(table.successors(of: "going", "to", limit: 1).first?.text, "be")
    }

    func testPairsSpreadAcrossTheAlphabetArePresent() throws {
        // A sampled (partial) build missed whole first-word ranges; these span them.
        let table = try shippedTable()
        for (first, second) in [("of", "the"), ("as", "well"), ("at", "the"), ("you", "can")] {
            XCTAssertFalse(table.successors(of: first, second, limit: 1).isEmpty, "\(first) \(second)")
        }
    }
}
