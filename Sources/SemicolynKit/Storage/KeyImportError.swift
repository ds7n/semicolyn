// Sources/SemicolynKit/Storage/KeyImportError.swift
// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// Why a pasted or picked private key could not be imported. The App's bridge maps
/// the Rust core's key errors onto these, so the screen never shows an enum dump.
public enum KeyImportError: Error, Equatable, Sendable {
    /// The key is encrypted and no passphrase was given.
    case passphraseRequired
    /// The key is encrypted and the passphrase did not decrypt it.
    case wrongPassphrase
    /// A public key was pasted where the private key belongs.
    case publicKeyPasted
    /// The text is not a private key at all.
    case notAKey
    /// A recognised key whose contents cannot be read.
    case corrupted
    /// A format semicolyn cannot import, e.g. "PuTTY (.ppk)".
    case unsupportedFormat(String)
    /// A key algorithm semicolyn does not support, e.g. "dsa".
    case unsupportedAlgorithm(String)
    /// A picked file too big to be a key.
    case fileTooLarge
    /// A picked file that could not be read.
    case fileUnreadable

    /// The largest file accepted as a key (the biggest RSA PEM is about 13 KB).
    public static let maxFileBytes = 100_000

    /// The message shown under the Import button: what is wrong and what to do.
    public var message: String {
        switch self {
        case .passphraseRequired:
            return "This key is protected by a passphrase. Enter it below and try again."
        case .wrongPassphrase:
            return "That passphrase didn't unlock the key. Check it and try again."
        case .publicKeyPasted:
            return "That is a public key. Import the private key instead: the file without .pub, "
                + "which starts with \"-----BEGIN\"."
        case .notAKey:
            return "That doesn't look like a private key. Paste the whole key, including the "
                + "\"-----BEGIN\" and \"-----END\" lines."
        case .corrupted:
            return "The key looks damaged or incomplete. Copy it again from its source."
        case .unsupportedFormat(let format):
            if format.hasPrefix("PuTTY") {
                return "PuTTY (.ppk) keys aren't supported. In PuTTYgen choose Conversions, "
                    + "Export OpenSSH key, then import that file."
            }
            return "semicolyn can't import this key format (\(format)). Export it as an OpenSSH key and try again."
        case .fileTooLarge:
            return "That file is too large to be a key. Choose the private key file itself."
        case .fileUnreadable:
            return "That file couldn't be read. Choose the private key file, or paste its contents."
        case .unsupportedAlgorithm(let algorithm):
            return "semicolyn doesn't support \(Self.algorithmName(algorithm)) keys. "
                + "Use an Ed25519, ECDSA (P-256 or P-384) or RSA key."
        }
    }

    /// A readable name for a core algorithm string ("dsa" becomes "DSA").
    static func algorithmName(_ raw: String) -> String {
        let lower = raw.lowercased()
        if lower == "dsa" || lower.hasPrefix("ssh-dss") { return "DSA" }
        if lower.contains("p521") || lower.contains("nistp521") { return "ECDSA P-521" }
        return raw
    }
}

/// The text of a picked key file, or the reason it can't be a key: nothing over
/// `KeyImportError.maxFileBytes`, and the bytes must be UTF-8 text.
public func keyFileText(from data: Data) -> Result<String, KeyImportError> {
    guard data.count <= KeyImportError.maxFileBytes else { return .failure(.fileTooLarge) }
    guard let text = String(data: data, encoding: .utf8) else { return .failure(.fileUnreadable) }
    return .success(text)
}

/// A display name for an imported key taken from its file name: no extension, and
/// nothing for a hidden or empty name.
public func importedKeyName(fromFileName fileName: String) -> String {
    let name = fileName.trimmingCharacters(in: .whitespaces)
    guard !name.hasPrefix(".") else { return "" }
    guard let dot = name.lastIndex(of: ".") else { return name }
    return String(name[..<dot])
}

/// A failure reported by the Rust core's key import, mirrored 1:1 by the App bridge
/// from the generated `KeyError` so the mapping to user-facing classes is testable here.
public enum CoreKeyFailure: Equatable, Sendable {
    case generation
    case parse
    case corrupt
    case passphraseRequired
    case wrongPassphrase
    case unsupportedAlgorithm(String)
    case unsupportedFormat(String)
    case publicKeyPasted
}

/// The user-facing class of a core import failure. A generation failure cannot happen
/// on import and reads as a damaged key.
public func keyImportError(for failure: CoreKeyFailure) -> KeyImportError {
    switch failure {
    case .generation, .corrupt: return .corrupted
    case .parse: return .notAKey
    case .passphraseRequired: return .passphraseRequired
    case .wrongPassphrase: return .wrongPassphrase
    case .unsupportedAlgorithm(let name): return .unsupportedAlgorithm(name)
    case .unsupportedFormat(let name): return .unsupportedFormat(name)
    case .publicKeyPasted: return .publicKeyPasted
    }
}

/// The text of the key file at `url`, reading at most `KeyImportError.maxFileBytes + 1`
/// bytes so a huge file is refused without loading it.
public func readKeyFile(at url: URL) -> Result<String, KeyImportError> {
    guard let handle = try? FileHandle(forReadingFrom: url) else { return .failure(.fileUnreadable) }
    defer { try? handle.close() }
    guard let data = try? handle.read(upToCount: KeyImportError.maxFileBytes + 1) else {
        return .failure(.fileUnreadable)
    }
    return keyFileText(from: data)
}
