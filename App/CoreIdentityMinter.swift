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

    /// The user-facing class of a core import failure: a 1:1 copy into `CoreKeyFailure`,
    /// mapped by the (tested) `keyImportError(for:)`.
    static func importError(_ error: SemicolynSSHCoreFFI.KeyError) -> Error {
        let failure: CoreKeyFailure
        switch error {
        case .PassphraseRequired: failure = .passphraseRequired
        case .WrongPassphrase: failure = .wrongPassphrase
        case .PublicKeyPasted: failure = .publicKeyPasted
        case .Parse: failure = .parse
        case .Corrupt: failure = .corrupt
        case .UnsupportedFormat(let format): failure = .unsupportedFormat(format)
        case .UnsupportedAlgorithm(let algorithm): failure = .unsupportedAlgorithm(algorithm)
        case .Generation: failure = .generation
        }
        return keyImportError(for: failure)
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
