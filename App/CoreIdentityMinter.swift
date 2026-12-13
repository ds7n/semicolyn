// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import SemicolynKit
import SemicolynSSHCoreFFI

/// Thrown when the Rust core returns an algorithm string SemicolynKit's `KeyAlgorithm`
/// doesn't model. Unreachable in practice (Rust rejects unsupported algorithms first);
/// kept as a guard for future algorithm additions.
private struct UnmodeledAlgorithm: Error, CustomStringConvertible {
    let algorithm: String
    var description: String { "unsupported algorithm: \(algorithm)" }
}

/// `IdentityMinter` backed by the Rust SSH core. Translates the UniFFI
/// `KeyMaterial`/`KeyError` into SemicolynKit's pure value types. Errors propagate
/// as-is except import failures, which become `KeyImportError` (plain-language
/// messages); `IdentityService` wraps other errors in `IdentityServiceError.minting`.
///
/// Generated Swift field names (confirmed from `uniffi-bindgen` output):
///   `fingerprintSha256`, `privateKeyOpenssh`, `publicKeyOpenssh` (lower-camel).
/// SemicolynKit's `KeyMaterial` uses `fingerprintSHA256`, `privateKeyOpenSSH`,
/// `publicKeyOpenSSH` (acronyms uppercased per Swift API guidelines).
struct CoreIdentityMinter: IdentityMinter {
    func mintEd25519() throws -> SemicolynKit.KeyMaterial {
        try map(SemicolynSSHCoreFFI.mintEd25519Identity())
    }

    func importPrivateKey(_ openssh: String, passphrase: String?) throws -> SemicolynKit.KeyMaterial {
        do {
            return try map(SemicolynSSHCoreFFI.importPrivateKey(openssh: openssh, passphrase: passphrase))
        } catch let error as SemicolynSSHCoreFFI.KeyError {
            throw Self.importError(error)
        }
    }

    /// The user-facing class of a core import failure. A generation failure
    /// cannot happen on import in practice and reads as a damaged key.
    static func importError(_ error: SemicolynSSHCoreFFI.KeyError) -> Error {
        switch error {
        case .PassphraseRequired: return KeyImportError.passphraseRequired
        case .WrongPassphrase: return KeyImportError.wrongPassphrase
        case .PublicKeyPasted: return KeyImportError.publicKeyPasted
        case .Parse: return KeyImportError.notAKey
        case .Corrupt: return KeyImportError.corrupted
        case .UnsupportedFormat(let format): return KeyImportError.unsupportedFormat(format)
        case .UnsupportedAlgorithm(let algorithm): return KeyImportError.unsupportedAlgorithm(algorithm)
        case .Generation: return KeyImportError.corrupted
        }
    }

    /// Maps a UniFFI `KeyMaterial` record to a `SemicolynKit.KeyMaterial` value.
    ///
    /// An unmodeled algorithm string is surfaced as `IdentityServiceError.minting`
    /// rather than a crash, Rust already rejects unsupported algorithms via
    /// `KeyError.UnsupportedAlgorithm`, so this branch is a belt-and-suspenders
    /// guard for future algorithm additions that Rust models but Swift hasn't
    /// added to `KeyAlgorithm` yet.
    private func map(_ m: SemicolynSSHCoreFFI.KeyMaterial) throws -> SemicolynKit.KeyMaterial {
        guard let alg = KeyAlgorithm(rawValue: m.algorithm) else {
            throw UnmodeledAlgorithm(algorithm: m.algorithm)
        }
        return SemicolynKit.KeyMaterial(
            privateKeyOpenSSH: m.privateKeyOpenssh,
            publicKeyOpenSSH: m.publicKeyOpenssh,
            fingerprintSHA256: m.fingerprintSha256,
            algorithm: alg
        )
    }
}
