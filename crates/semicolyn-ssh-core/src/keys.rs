// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
//! SSH identity key material: generate a fresh ed25519 keypair or import an
//! existing private key (OpenSSH, PKCS#1/SEC1/PKCS#8 PEM), returning its OpenSSH public form + SHA256
//! fingerprint for storage as a Semicolyn identity. Private bytes are returned to
//! the caller (Swift) which stores them in the Keychain-backed SecretStore;
//! this module never persists anything.

use getrandom::SysRng;
use rand_core::UnwrapErr;
use russh::keys::ssh_key::{Algorithm, EcdsaCurve, HashAlg, LineEnding, PrivateKey};
use russh::keys::{decode_secret_key, Error as DecodeError};

#[derive(Debug, uniffi::Record)]
pub struct KeyMaterial {
    pub private_key_openssh: String,
    pub public_key_openssh: String,
    pub fingerprint_sha256: String,
    pub algorithm: String,
}

#[derive(Debug, thiserror::Error, uniffi::Error)]
pub enum KeyError {
    #[error("key generation failed: {message}")]
    Generation { message: String },
    /// The text is not a private key at all.
    #[error("could not parse private key: {message}")]
    Parse { message: String },
    /// A private key that has a known header but whose body cannot be read.
    #[error("private key is damaged: {message}")]
    Corrupt { message: String },
    /// The key is encrypted and no passphrase was given.
    #[error("the private key is passphrase-protected")]
    PassphraseRequired,
    /// The key is encrypted and the given passphrase did not decrypt it.
    #[error("wrong passphrase for the private key")]
    WrongPassphrase,
    #[error("unsupported key algorithm: {algorithm}")]
    UnsupportedAlgorithm { algorithm: String },
    /// A recognised format Semicolyn cannot import (PuTTY .ppk, certificates, ...).
    #[error("unsupported key format: {format}")]
    UnsupportedFormat { format: String },
    /// A public key (or certificate-less public blob) was pasted instead of the private key.
    #[error("that is a public key, not a private key")]
    PublicKeyPasted,
}

/// Maps an ssh-key `Algorithm` to Semicolyn's `KeyAlgorithm` raw value, or `None`
/// for algorithms Semicolyn does not model (dsa, p521, sk-*, etc.).
fn algorithm_tag(alg: &Algorithm) -> Option<&'static str> {
    match alg {
        Algorithm::Ed25519 => Some("ed25519"),
        Algorithm::Ecdsa {
            curve: EcdsaCurve::NistP256,
        } => Some("ecdsa-p256"),
        Algorithm::Ecdsa {
            curve: EcdsaCurve::NistP384,
        } => Some("ecdsa-p384"),
        Algorithm::Rsa { .. } => Some("rsa"),
        _ => None,
    }
}

/// Builds `KeyMaterial` from a decrypted `PrivateKey`, rejecting unmodeled algorithms.
fn material(key: &PrivateKey) -> Result<KeyMaterial, KeyError> {
    let alg = key.algorithm();
    let tag = algorithm_tag(&alg).ok_or_else(|| KeyError::UnsupportedAlgorithm {
        algorithm: alg.to_string(),
    })?;
    let private = key
        .to_openssh(LineEnding::LF)
        .map_err(|e| KeyError::Generation {
            message: e.to_string(),
        })?
        .to_string();
    let public = key
        .public_key()
        .to_openssh()
        .map_err(|e| KeyError::Generation {
            message: e.to_string(),
        })?;
    let fingerprint = key.fingerprint(HashAlg::Sha256).to_string();
    Ok(KeyMaterial {
        private_key_openssh: private,
        public_key_openssh: public,
        fingerprint_sha256: fingerprint,
        algorithm: tag.to_string(),
    })
}

#[uniffi::export]
pub fn mint_ed25519_identity() -> Result<KeyMaterial, KeyError> {
    let key = PrivateKey::random(&mut UnwrapErr(SysRng), Algorithm::Ed25519).map_err(|e| {
        KeyError::Generation {
            message: e.to_string(),
        }
    })?;
    material(&key)
}

/// The dashes that frame a PEM boundary line.
const PEM_DASHES: &str = "-----";

/// The label of a PEM `BEGIN` line (`<dashes>BEGIN RSA PRIVATE KEY<dashes>` gives
/// `RSA PRIVATE KEY`), or `None` for any other line.
fn pem_begin_label(line: &str) -> Option<&str> {
    line.trim()
        .strip_prefix(PEM_DASHES)?
        .strip_prefix("BEGIN ")?
        .strip_suffix(PEM_DASHES)
}

/// Header lines that mark text as something other than an importable private key,
/// checked before decoding so the user gets a specific explanation.
fn reject_non_private(text: &str) -> Result<(), KeyError> {
    if text.starts_with("PuTTY-User-Key-File-") {
        return Err(KeyError::UnsupportedFormat {
            format: "PuTTY (.ppk)".to_string(),
        });
    }
    let first = text.lines().next().unwrap_or("").trim();
    let label = pem_begin_label(first);
    let is_public_line = first.split_whitespace().next().is_some_and(|t| {
        t.starts_with("ssh-") || t.starts_with("ecdsa-sha2-") || t.starts_with("sk-")
    });
    if is_public_line
        || matches!(label, Some("PUBLIC KEY" | "RSA PUBLIC KEY"))
        || first.starts_with("---- BEGIN SSH2 PUBLIC KEY")
    {
        return Err(KeyError::PublicKeyPasted);
    }
    if label == Some("DSA PRIVATE KEY") {
        return Err(KeyError::UnsupportedAlgorithm {
            algorithm: "dsa".to_string(),
        });
    }
    if label == Some("CERTIFICATE") {
        return Err(KeyError::UnsupportedFormat {
            format: "certificate".to_string(),
        });
    }
    Ok(())
}

/// Trims the blob and every line (pasted keys often carry stray spaces or CRLFs).
fn normalize(text: &str) -> String {
    text.trim()
        .lines()
        .map(str::trim)
        .collect::<Vec<_>>()
        .join("\n")
}

/// True when `text` is a passphrase-protected key in any supported format.
fn is_encrypted(text: &str) -> bool {
    let labels: Vec<&str> = text.lines().filter_map(pem_begin_label).collect();
    if labels.contains(&"ENCRYPTED PRIVATE KEY") || text.contains("Proc-Type: 4,ENCRYPTED") {
        return true;
    }
    labels.contains(&"OPENSSH PRIVATE KEY")
        && PrivateKey::from_openssh(text.as_bytes()).is_ok_and(|k| k.is_encrypted())
}

/// Maps a russh decode failure for a key that was not encrypted.
fn map_decode_error(error: DecodeError) -> KeyError {
    match error {
        DecodeError::UnsupportedKeyType {
            key_type_string, ..
        } => KeyError::UnsupportedAlgorithm {
            algorithm: key_type_string,
        },
        DecodeError::UnknownAlgorithm(oid) => KeyError::UnsupportedAlgorithm {
            algorithm: oid.to_string(),
        },
        other => KeyError::Corrupt {
            message: other.to_string(),
        },
    }
}

/// Decodes any supported private key text: OpenSSH, PKCS#1 `RSA PRIVATE KEY`, SEC1
/// `EC PRIVATE KEY`, PKCS#8 `PRIVATE KEY` and `ENCRYPTED PRIVATE KEY`, and PKCS#1
/// encrypted with AES-128-CBC.
fn parse_private_key(text: &str, passphrase: Option<&str>) -> Result<PrivateKey, KeyError> {
    let text = normalize(text);
    reject_non_private(&text)?;
    if text.lines().next().and_then(pem_begin_label).is_none() {
        return Err(KeyError::Parse {
            message: "no private key header found".to_string(),
        });
    }
    let encrypted = is_encrypted(&text);
    let passphrase = if encrypted {
        Some(passphrase.ok_or(KeyError::PassphraseRequired)?)
    } else {
        None
    };
    // Legacy PEM encryption other than AES-128-CBC cannot be decrypted.
    if let Some(dek) = text.lines().find(|l| l.starts_with("DEK-Info:")) {
        if !dek.starts_with("DEK-Info: AES-128-CBC,") {
            let cipher = dek["DEK-Info:".len()..]
                .split(',')
                .next()
                .unwrap_or("")
                .trim();
            return Err(KeyError::UnsupportedFormat {
                format: format!("PEM key encrypted with {cipher}"),
            });
        }
    }
    // The decoders are third-party and have panicking branches; never unwind into Swift.
    let decoded =
        std::panic::catch_unwind(|| decode_secret_key(&text, passphrase)).map_err(|_| {
            KeyError::Corrupt {
                message: "decoder failure".to_string(),
            }
        })?;
    decoded.map_err(|e| match e {
        // A decrypt that fails after the key's encryption was recognised means the
        // passphrase was wrong (a wrong one yields padding or structure errors).
        _ if encrypted && !is_unsupported(&e) => KeyError::WrongPassphrase,
        e => map_decode_error(e),
    })
}

fn is_unsupported(error: &DecodeError) -> bool {
    matches!(
        error,
        DecodeError::UnsupportedKeyType { .. } | DecodeError::UnknownAlgorithm(_)
    )
}

/// Imports a private key given as text (OpenSSH or PEM), returning its OpenSSH form.
#[uniffi::export]
pub fn import_private_key(
    openssh: String,
    passphrase: Option<String>,
) -> Result<KeyMaterial, KeyError> {
    let key = parse_private_key(&openssh, passphrase.as_deref())?;
    material(&key)
}

#[cfg(test)]
mod tests {
    use super::*;

    const FIXTURE: &str = include_str!("../tests/fixtures/ed25519_test_key");
    // Exact values captured from ssh-keygen in Step 2:
    const EXPECTED_PUBLIC: &str =
        "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIHdjdNaZLZK183o6Pa7qySNDPXxGuHmDtFflqfOqtEod glymr-test";
    const EXPECTED_FINGERPRINT: &str = "SHA256:PtkDvL4UyR3eqdGREgOkWeVVVVs4HqzNN3IRI/pohX8";

    #[test]
    fn mint_produces_a_round_trippable_ed25519_key() {
        let m = mint_ed25519_identity().expect("mint");
        assert_eq!(m.algorithm, "ed25519");
        let parts: Vec<&str> = m.public_key_openssh.split_whitespace().collect();
        assert_eq!(parts.first(), Some(&"ssh-ed25519")); // exact algo field, not a prefix
        assert!(
            parts.len() >= 2,
            "public key must have an algo + base64 body"
        );
        assert!(parts[1].starts_with("AAAA"), "base64 body present");
        // The minted private key parses back and yields the SAME public + fingerprint.
        let reparsed = import_private_key(m.private_key_openssh.clone(), None).expect("reparse");
        assert_eq!(reparsed.public_key_openssh, m.public_key_openssh);
        assert_eq!(reparsed.fingerprint_sha256, m.fingerprint_sha256);
    }

    #[test]
    fn mint_keys_are_distinct() {
        let a = mint_ed25519_identity().unwrap();
        let b = mint_ed25519_identity().unwrap();
        assert_ne!(a.fingerprint_sha256, b.fingerprint_sha256);
    }

    #[test]
    fn import_unencrypted_fixture_yields_known_public_and_fingerprint() {
        let m = import_private_key(FIXTURE.to_string(), None).expect("import");
        assert_eq!(m.algorithm, "ed25519");
        assert_eq!(m.public_key_openssh, EXPECTED_PUBLIC);
        assert_eq!(m.fingerprint_sha256, EXPECTED_FINGERPRINT);
    }

    #[test]
    fn import_rejects_malformed_key() {
        let err = import_private_key("not a key".to_string(), None).unwrap_err();
        assert!(matches!(err, KeyError::Parse { .. }));
    }

    #[test]
    fn import_encrypted_key_without_passphrase_is_a_decrypt_error() {
        // An encrypted key generated for this test:
        let enc = encrypted_fixture();
        let err = import_private_key(enc, None).unwrap_err();
        assert!(matches!(err, KeyError::PassphraseRequired), "{err:?}");
    }

    #[test]
    fn import_encrypted_key_with_wrong_passphrase_is_a_decrypt_error() {
        let enc = encrypted_fixture();
        let err = import_private_key(enc, Some("wrong".to_string())).unwrap_err();
        assert!(matches!(err, KeyError::WrongPassphrase), "{err:?}");
    }

    #[test]
    fn import_encrypted_key_with_correct_passphrase_yields_the_underlying_key() {
        // Valid-path coverage for the encrypted branch: an impl that
        // unconditionally errored on decrypt would pass every OTHER keys.rs test,
        // so assert the decrypted import round-trips to the SAME material as the
        // pre-encryption key (public key + fingerprint), not merely that it's Ok.
        let (enc, expected_public, expected_fingerprint) =
            encrypted_fixture_with_material("hunter2");
        let m = import_private_key(enc, Some("hunter2".to_string()))
            .expect("correct passphrase must decrypt");
        assert_eq!(m.algorithm, "ed25519");
        assert_eq!(m.public_key_openssh, expected_public);
        assert_eq!(m.fingerprint_sha256, expected_fingerprint);
    }

    #[test]
    fn algorithm_tag_returns_some_for_supported_and_none_for_unsupported() {
        // Positive anchor: ed25519 is supported.
        assert_eq!(algorithm_tag(&Algorithm::Ed25519), Some("ed25519"));
        // DSA has never been modeled in Semicolyn.
        assert_eq!(algorithm_tag(&Algorithm::Dsa), None);
        // P-521 is not modeled (russh 0.61 client can't verify p521 host certs either).
        assert_eq!(
            algorithm_tag(&Algorithm::Ecdsa {
                curve: EcdsaCurve::NistP521
            }),
            None
        );
    }

    const P521_FIXTURE: &str = include_str!("../tests/fixtures/ecdsa_p521_test_key");

    #[test]
    fn import_p521_key_is_an_unsupported_algorithm_error() {
        // P-521 is parsed fine by ssh-key but rejected by algorithm_tag,
        // ssh-key's `p521` feature is enabled transitively, so it reaches the
        // Semicolyn UnsupportedAlgorithm gate rather than failing at parse.
        let err = import_private_key(P521_FIXTURE.to_string(), None).unwrap_err();
        assert!(matches!(err, KeyError::UnsupportedAlgorithm { .. }));
    }

    // ---- PEM / PKCS formats and plain-copy error classes ----
    //
    // Keys are generated at run time (no key files are committed): PKCS#1 and SEC1 are
    // encoded with the RustCrypto crates, PKCS#8 with russh's own encoder.

    const ED25519_PUB: &str = include_str!("../tests/fixtures/ed25519_test_key.pub");

    fn import_ok(text: &str, pass: Option<&str>) -> KeyMaterial {
        import_private_key(text.to_string(), pass.map(str::to_string)).expect("import")
    }

    fn import_err(text: &str, pass: Option<&str>) -> KeyError {
        import_private_key(text.to_string(), pass.map(str::to_string)).unwrap_err()
    }

    fn rsa_key() -> PrivateKey {
        use russh::keys::ssh_key::private::{KeypairData, RsaKeypair};
        let pair = RsaKeypair::random(&mut UnwrapErr(SysRng), 2048).expect("rsa keygen");
        PrivateKey::new(KeypairData::Rsa(pair), "").expect("rsa key")
    }

    /// The key as a PKCS#1 `RSA PRIVATE KEY` PEM.
    fn pkcs1_pem(key: &PrivateKey) -> String {
        use pkcs1::EncodeRsaPrivateKey;
        let pair = key.key_data().rsa().expect("rsa");
        let sk = rsa::RsaPrivateKey::try_from(pair).expect("rsa key");
        sk.to_pkcs1_pem(pkcs1::der::pem::LineEnding::LF)
            .expect("pkcs1 pem")
            .to_string()
    }

    /// An NIST P-256 key and its SEC1 `EC PRIVATE KEY` PEM.
    fn p256_key_and_sec1_pem() -> (PrivateKey, String) {
        let key = PrivateKey::random(
            &mut UnwrapErr(SysRng),
            Algorithm::Ecdsa {
                curve: EcdsaCurve::NistP256,
            },
        )
        .expect("p256 key");
        let russh::keys::ssh_key::private::EcdsaKeypair::NistP256 { private, .. } =
            key.key_data().ecdsa().expect("ecdsa").clone()
        else {
            panic!("expected a P-256 key");
        };
        let sk = p256::SecretKey::from_slice(private.as_slice()).expect("p256 secret");
        let pem = sk
            .to_sec1_pem(p256::pkcs8::LineEnding::LF)
            .expect("sec1 pem")
            .to_string();
        (key, pem)
    }

    fn pkcs8_pem(key: &PrivateKey) -> String {
        let mut out = Vec::new();
        russh::keys::encode_pkcs8_pem(key, &mut out).expect("pkcs8 pem");
        String::from_utf8(out).unwrap()
    }

    fn pkcs8_encrypted_pem(key: &PrivateKey, pass: &str) -> String {
        let mut out = Vec::new();
        russh::keys::encode_pkcs8_pem_encrypted(key, pass.as_bytes(), 1000, &mut out)
            .expect("encrypted pkcs8 pem");
        String::from_utf8(out).unwrap()
    }

    fn fingerprint(key: &PrivateKey) -> String {
        key.fingerprint(HashAlg::Sha256).to_string()
    }

    #[test]
    fn imports_pkcs1_rsa_pem_and_stores_it_as_openssh() {
        let key = rsa_key();
        let pem = pkcs1_pem(&key);
        assert_eq!(first_label(&pem), Some("RSA PRIVATE KEY"));
        let m = import_ok(&pem, None);
        assert_eq!(m.algorithm, "rsa");
        assert_eq!(m.fingerprint_sha256, fingerprint(&key));
        assert!(m.public_key_openssh.starts_with("ssh-rsa AAAA"));
        assert_eq!(
            first_label(&m.private_key_openssh),
            Some("OPENSSH PRIVATE KEY")
        );
        // The stored OpenSSH form re-imports to the same key.
        let again = import_ok(&m.private_key_openssh, None);
        assert_eq!(again.fingerprint_sha256, m.fingerprint_sha256);
    }

    #[test]
    fn imports_sec1_ec_pem() {
        let (key, pem) = p256_key_and_sec1_pem();
        assert_eq!(first_label(&pem), Some("EC PRIVATE KEY"));
        let m = import_ok(&pem, None);
        assert_eq!(m.algorithm, "ecdsa-p256");
        assert_eq!(m.fingerprint_sha256, fingerprint(&key));
    }

    #[test]
    fn imports_pkcs8_ed25519_rsa_and_ecdsa_pem() {
        let ed = PrivateKey::random(&mut UnwrapErr(SysRng), Algorithm::Ed25519).unwrap();
        let m = import_ok(&pkcs8_pem(&ed), None);
        assert_eq!(m.algorithm, "ed25519");
        assert_eq!(m.fingerprint_sha256, fingerprint(&ed));
        let rsa = rsa_key();
        let m = import_ok(&pkcs8_pem(&rsa), None);
        assert_eq!(m.algorithm, "rsa");
        assert_eq!(m.fingerprint_sha256, fingerprint(&rsa));
        let (ec, _) = p256_key_and_sec1_pem();
        assert_eq!(import_ok(&pkcs8_pem(&ec), None).algorithm, "ecdsa-p256");
    }

    #[test]
    fn encrypted_pkcs8_decrypts_with_the_right_passphrase_only() {
        let ed = PrivateKey::random(&mut UnwrapErr(SysRng), Algorithm::Ed25519).unwrap();
        let pem = pkcs8_encrypted_pem(&ed, "hunter2");
        assert_eq!(first_label(&pem), Some("ENCRYPTED PRIVATE KEY"));
        let m = import_ok(&pem, Some("hunter2"));
        assert_eq!(m.fingerprint_sha256, fingerprint(&ed));
        assert!(matches!(
            import_err(&pem, None),
            KeyError::PassphraseRequired
        ));
        assert!(matches!(
            import_err(&pem, Some("nope")),
            KeyError::WrongPassphrase
        ));
    }

    /// A PKCS#1 PEM with a legacy `Proc-Type`/`DEK-Info` header and a short body
    /// (no real key material: only the header handling is under test).
    fn legacy_encrypted_pem(cipher: &str) -> String {
        pem_text(
            "RSA PRIVATE KEY",
            &format!(
                "Proc-Type: 4,ENCRYPTED\nDEK-Info: {cipher},0123456789ABCDEF0123456789ABCDEF\n\nQUJDREVGR0hJSktMTU5PUA=="
            ),
        )
    }

    /// A PEM block with the given label and body.
    fn pem_text(label: &str, body: &str) -> String {
        format!(
            "{PEM_DASHES}BEGIN {label}{PEM_DASHES}\n{body}\n{PEM_DASHES}END {label}{PEM_DASHES}\n"
        )
    }

    fn first_label(pem: &str) -> Option<&str> {
        pem.lines().next().and_then(pem_begin_label)
    }

    #[test]
    fn legacy_encrypted_pem_needs_a_passphrase_and_a_wrong_one_is_named() {
        let pem = legacy_encrypted_pem("AES-128-CBC");
        assert!(matches!(
            import_err(&pem, None),
            KeyError::PassphraseRequired
        ));
        assert!(matches!(
            import_err(&pem, Some("wrong")),
            KeyError::WrongPassphrase
        ));
    }

    #[test]
    fn legacy_pem_with_another_cipher_is_named_unsupported_not_a_panic() {
        match import_err(&legacy_encrypted_pem("AES-256-CBC"), Some("hunter2")) {
            KeyError::UnsupportedFormat { format } => {
                assert_eq!(format, "PEM key encrypted with AES-256-CBC")
            }
            other => panic!("expected UnsupportedFormat, got {other:?}"),
        }
        assert!(matches!(
            import_err(&legacy_encrypted_pem("DES-EDE3-CBC"), Some("x")),
            KeyError::UnsupportedFormat { .. }
        ));
    }

    #[test]
    fn a_passphrase_given_for_an_unencrypted_key_is_ignored() {
        let pem =
            pkcs8_pem(&PrivateKey::random(&mut UnwrapErr(SysRng), Algorithm::Ed25519).unwrap());
        assert_eq!(import_ok(&pem, Some("unneeded")).algorithm, "ed25519");
    }

    #[test]
    fn pasted_key_with_crlf_and_indentation_still_imports() {
        let (key, pem) = p256_key_and_sec1_pem();
        let mangled = pem
            .lines()
            .map(|l| format!("  {l}  "))
            .collect::<Vec<_>>()
            .join("\r\n");
        assert_eq!(
            import_ok(&mangled, None).fingerprint_sha256,
            fingerprint(&key)
        );
    }

    #[test]
    fn public_key_pasted_is_named() {
        assert!(matches!(
            import_err(ED25519_PUB, None),
            KeyError::PublicKeyPasted
        ));
        assert!(matches!(
            import_err(&pem_text("PUBLIC KEY", "AAAA"), None),
            KeyError::PublicKeyPasted
        ));
        assert!(matches!(
            import_err(
                "---- BEGIN SSH2 PUBLIC KEY ----\nAAAA\n---- END SSH2 PUBLIC KEY ----",
                None
            ),
            KeyError::PublicKeyPasted
        ));
    }

    #[test]
    fn putty_ppk_is_unsupported_format() {
        let ppk = "PuTTY-User-Key-File-3: ssh-ed25519\nEncryption: none\nComment: x\n";
        match import_err(ppk, None) {
            KeyError::UnsupportedFormat { format } => assert_eq!(format, "PuTTY (.ppk)"),
            other => panic!("expected UnsupportedFormat, got {other:?}"),
        }
    }

    #[test]
    fn dsa_pem_is_an_unsupported_algorithm() {
        let dsa = pem_text("DSA PRIVATE KEY", "AAAA");
        match import_err(&dsa, None) {
            KeyError::UnsupportedAlgorithm { algorithm } => assert_eq!(algorithm, "dsa"),
            other => panic!("expected UnsupportedAlgorithm, got {other:?}"),
        }
    }

    #[test]
    fn truncated_pem_body_is_corrupt_not_a_parse_error() {
        let pem = pkcs1_pem(&rsa_key());
        let lines: Vec<&str> = pem.lines().collect();
        let truncated = pem_text("RSA PRIVATE KEY", lines[1]);
        assert!(matches!(
            import_err(&truncated, None),
            KeyError::Corrupt { .. }
        ));
    }

    #[test]
    fn empty_and_headerless_text_is_a_parse_error() {
        assert!(matches!(import_err("", None), KeyError::Parse { .. }));
        assert!(matches!(
            import_err("hello world", None),
            KeyError::Parse { .. }
        ));
    }

    /// Generates an in-test passphrase-encrypted ed25519 key (`hunter2`) in
    /// OpenSSH format, so the encrypted-import cases need no committed secret.
    fn encrypted_fixture() -> String {
        encrypted_fixture_with_material("hunter2").0
    }

    /// Like `encrypted_fixture`, but also returns the pre-encryption public key
    /// and SHA256 fingerprint so a valid-path test can assert the decrypted
    /// import reconstructs the SAME key material.
    fn encrypted_fixture_with_material(passphrase: &str) -> (String, String, String) {
        let key = PrivateKey::random(&mut UnwrapErr(SysRng), Algorithm::Ed25519).unwrap();
        let material = material(&key).expect("fixture key is a modeled algorithm");
        let encrypted = key
            .encrypt(&mut SysRng, passphrase.as_bytes())
            .unwrap()
            .to_openssh(LineEnding::LF)
            .unwrap()
            .to_string();
        (
            encrypted,
            material.public_key_openssh,
            material.fingerprint_sha256,
        )
    }
}
