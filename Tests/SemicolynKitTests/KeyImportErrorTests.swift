// Tests/SemicolynKitTests/KeyImportErrorTests.swift
// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import SemicolynKit

final class KeyImportErrorTests: XCTestCase {
    func testEveryCaseHasItsOwnPlainMessage() {
        let cases: [KeyImportError] = [
            .passphraseRequired, .wrongPassphrase, .publicKeyPasted, .notAKey, .corrupted,
            .unsupportedFormat("certificate"), .unsupportedAlgorithm("dsa"), .fileTooLarge, .fileUnreadable,
        ]
        let messages = cases.map(\.message)
        XCTAssertEqual(Set(messages).count, cases.count, "each failure reads differently")
        for message in messages {
            XCTAssertFalse(message.contains("Parse("), message)
            XCTAssertFalse(message.contains("KeyError"), message)
            XCTAssertFalse(message.contains("\u{2013}") || message.contains("\u{2014}"), message)
        }
    }

    func testWrongPassphraseAndRequiredPassphraseAreDistinct() {
        XCTAssertEqual(KeyImportError.wrongPassphrase.message,
                       "That passphrase didn't unlock the key. Check it and try again.")
        XCTAssertEqual(KeyImportError.passphraseRequired.message,
                       "This key is protected by a passphrase. Enter it below and try again.")
    }

    func testPuttyKeyExplainsHowToConvert() {
        XCTAssertEqual(
            KeyImportError.unsupportedFormat("PuTTY (.ppk)").message,
            "PuTTY (.ppk) keys aren't supported. In PuTTYgen choose Conversions, Export OpenSSH key, then import that file.")
    }

    func testOtherUnsupportedFormatNamesTheFormat() {
        XCTAssertEqual(
            KeyImportError.unsupportedFormat("PEM key encrypted with AES-256-CBC").message,
            "semicolyn can't import this key format (PEM key encrypted with AES-256-CBC). Export it as an OpenSSH key and try again.")
    }

    func testUnsupportedAlgorithmNamesIt() {
        XCTAssertTrue(KeyImportError.unsupportedAlgorithm("dsa").message.hasPrefix("semicolyn doesn't support DSA keys."))
        XCTAssertTrue(KeyImportError.unsupportedAlgorithm("ecdsa-sha2-nistp521").message.contains("ECDSA P-521"))
        XCTAssertTrue(KeyImportError.unsupportedAlgorithm("sk-ed25519").message.contains("sk-ed25519"))
    }

    func testPublicKeyMessagePointsAtThePrivateKeyFile() {
        XCTAssertTrue(KeyImportError.publicKeyPasted.message.contains("private key"))
        XCTAssertTrue(KeyImportError.publicKeyPasted.message.contains("-----BEGIN"))
    }

    func testKeyFileSizeBoundary() {
        let atLimit = Data(repeating: 0x41, count: KeyImportError.maxFileBytes)
        XCTAssertEqual(keyFileText(from: atLimit), .success(String(repeating: "A", count: KeyImportError.maxFileBytes)))
        let over = Data(repeating: 0x41, count: KeyImportError.maxFileBytes + 1)
        XCTAssertEqual(keyFileText(from: over), .failure(.fileTooLarge))
    }

    func testBinaryKeyFileIsUnreadable() {
        XCTAssertEqual(keyFileText(from: Data([0xFF, 0xFE, 0x00, 0x80])), .failure(.fileUnreadable))
    }

    func testImportedKeyNameComesFromTheFileName() {
        XCTAssertEqual(importedKeyName(fromFileName: "id_ed25519"), "id_ed25519")
        XCTAssertEqual(importedKeyName(fromFileName: "aws-prod.pem"), "aws-prod")
        XCTAssertEqual(importedKeyName(fromFileName: ".hidden"), "")
        XCTAssertEqual(importedKeyName(fromFileName: ""), "")
    }
}

final class CoreKeyFailureMappingTests: XCTestCase {
    func testEveryCoreFailureMapsToItsUserClass() {
        XCTAssertEqual(keyImportError(for: .passphraseRequired), .passphraseRequired)
        XCTAssertEqual(keyImportError(for: .wrongPassphrase), .wrongPassphrase)
        XCTAssertEqual(keyImportError(for: .publicKeyPasted), .publicKeyPasted)
        XCTAssertEqual(keyImportError(for: .parse), .notAKey)
        XCTAssertEqual(keyImportError(for: .corrupt), .corrupted)
        XCTAssertEqual(keyImportError(for: .generation), .corrupted)
        XCTAssertEqual(keyImportError(for: .unsupportedFormat("PuTTY (.ppk)")), .unsupportedFormat("PuTTY (.ppk)"))
        XCTAssertEqual(keyImportError(for: .unsupportedAlgorithm("dsa")), .unsupportedAlgorithm("dsa"))
    }

    private func tempFile(bytes: Int) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("key-\(UUID().uuidString)")
        try Data(repeating: 0x41, count: bytes).write(to: url)
        return url
    }

    func testReadKeyFileBoundaries() throws {
        let atLimit = try tempFile(bytes: KeyImportError.maxFileBytes)
        defer { try? FileManager.default.removeItem(at: atLimit) }
        XCTAssertEqual(readKeyFile(at: atLimit), .success(String(repeating: "A", count: KeyImportError.maxFileBytes)))
        let over = try tempFile(bytes: KeyImportError.maxFileBytes + 1)
        defer { try? FileManager.default.removeItem(at: over) }
        XCTAssertEqual(readKeyFile(at: over), .failure(.fileTooLarge))
    }

    func testReadKeyFileMissingIsUnreadable() {
        XCTAssertEqual(readKeyFile(at: URL(fileURLWithPath: "/nonexistent/\(UUID().uuidString)")), .failure(.fileUnreadable))
    }
}
