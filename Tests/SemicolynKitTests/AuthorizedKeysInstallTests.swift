// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import SemicolynKit

/// `authorizedKeysInstallCommand`: the paste-able command that installs a public key.
final class AuthorizedKeysInstallTests: XCTestCase {
    private let blob = "AAAAC3NzaC1lZDI1NTE5AAAAIOMqqnkVzrm0SdG6UOoqKLsabgH5C9okWi0dh2l9GKJl"

    private func identity(publicKey: String, name: String = "Laptop") -> Identity {
        Identity(id: UUID(), displayName: name, flavor: .iCloudKeychain, algorithm: .ed25519,
                 publicKey: publicKey, fingerprint: "SHA256:x", createdAt: Date(timeIntervalSince1970: 0),
                 biometricPolicy: .never)
    }

    func testCommandHasTheExactShape() {
        let command = authorizedKeysInstallCommand(identity(publicKey: "ssh-ed25519 \(blob) me@host"))
        XCTAssertEqual(command,
            "mkdir -p ~/.ssh && chmod 700 ~/.ssh && printf '\\n%s\\n' 'ssh-ed25519 \(blob) me@host' "
            + ">> ~/.ssh/authorized_keys && chmod 600 ~/.ssh/authorized_keys")
    }

    func testKeyWithoutACommentGetsTheDisplayName() {
        let command = authorizedKeysInstallCommand(identity(publicKey: "ssh-ed25519 \(blob)", name: "Work Mac"))
        XCTAssertTrue(command?.contains("'ssh-ed25519 \(blob) Work Mac'") == true, command ?? "nil")
    }

    func testQuoteInTheCommentCannotBreakOutOfTheQuotedLine() {
        let command = authorizedKeysInstallCommand(
            identity(publicKey: "ssh-ed25519 \(blob) it's$(rm -rf ~);`x`"))
        XCTAssertEqual(command,
            "mkdir -p ~/.ssh && chmod 700 ~/.ssh && printf '\\n%s\\n' "
            + "'ssh-ed25519 \(blob) it'\\''s$(rm -rf ~);`x`' "
            + ">> ~/.ssh/authorized_keys && chmod 600 ~/.ssh/authorized_keys")
    }

    func testNonPublicKeyMaterialYieldsNoCommand() {
        XCTAssertNil(authorizedKeysInstallCommand(identity(publicKey: "-----BEGIN OPENSSH PRIVATE KEY-----")))
        XCTAssertNil(authorizedKeysInstallCommand(identity(publicKey: "ssh-ed25519 \(blob)\nssh-ed25519 \(blob)")))
        XCTAssertNil(authorizedKeysInstallCommand(identity(publicKey: "not a key")))
        XCTAssertNil(authorizedKeysInstallCommand(identity(publicKey: "")))
    }

    func testControlCharactersAndLineBreaksInTheKeyLineYieldNoCommand() {
        let bad: [(String, String)] = [
            ("CRLF", "ssh-ed25519 \(blob) me\r\nrm -rf ~"),
            ("LF", "ssh-ed25519 \(blob) me\nx"),
            ("CR", "ssh-ed25519 \(blob) me\rx"),
            ("ESC", "ssh-ed25519 \(blob) me\u{1B}[31m"),
            ("DEL", "ssh-ed25519 \(blob) me\u{7F}"),
            ("NUL", "ssh-ed25519 \(blob) me\u{0}"),
            ("NEL", "ssh-ed25519 \(blob) me\u{85}x"),
            ("LS", "ssh-ed25519 \(blob) me\u{2028}x"),
            ("TAB", "ssh-ed25519 \(blob) me\tx"),
        ]
        for (name, line) in bad {
            XCTAssertNil(authorizedKeysInstallCommand(identity(publicKey: line)), name)
            XCTAssertNil(publicKeyShareText(identity(publicKey: line)), name)
        }
    }

    func testATrailingNewlineIsJustTrimmed() {
        XCTAssertNotNil(authorizedKeysInstallCommand(identity(publicKey: "ssh-ed25519 \(blob) me\r\n")))
    }
}
