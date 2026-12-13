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

/// Costs above these make a hostile or absurd key hang the app while "decrypting".
const MAX_BCRYPT_ROUNDS: u32 = 1000;
const MAX_PBKDF2_ITERATIONS: u32 = 10_000_000;
const MAX_SCRYPT_MEMORY_BYTES: u128 = 256 * 1024 * 1024;
const MAX_SCRYPT_PARALLELISM: u16 = 16;

/// One PEM block: its label, its RFC 1421 header lines (`Proc-Type:`, `DEK-Info:`)
/// and its base64 body lines, with blank lines dropped.
struct Block {
    label: String,
    headers: Vec<String>,
    body: Vec<String>,
}

impl Block {
    /// The block re-emitted with `width`-column body lines (pasted keys wrap anywhere).
    fn pem(&self, width: usize) -> String {
        let body: String = self.body.concat();
        let mut out = format!("{PEM_DASHES}BEGIN {}{PEM_DASHES}\n", self.label);
        for h in &self.headers {
            out.push_str(h);
            out.push('\n');
        }
        if !self.headers.is_empty() {
            out.push('\n');
        }
        for chunk in body.as_bytes().chunks(width) {
            out.push_str(std::str::from_utf8(chunk).unwrap_or(""));
            out.push('\n');
        }
        out.push_str(&format!("{PEM_DASHES}END {}{PEM_DASHES}\n", self.label));
        out
    }

    fn header_value(&self, name: &str) -> Option<&str> {
        self.headers
            .iter()
            .find_map(|h| h.strip_prefix(name))
            .map(str::trim)
    }
}

/// Every PEM block in `text`, in order, ignoring anything between blocks (OpenSSL
/// "Bag Attributes" preambles and the like).
fn pem_blocks(text: &str) -> Vec<Block> {
    let mut blocks = Vec::new();
    let mut current: Option<Block> = None;
    for line in text.lines().map(str::trim) {
        if let Some(label) = pem_begin_label(line) {
            current = Some(Block {
                label: label.to_string(),
                headers: Vec::new(),
                body: Vec::new(),
            });
            continue;
        }
        let Some(block) = current.as_mut() else {
            continue;
        };
        if line.starts_with(&format!("{PEM_DASHES}END ")) {
            blocks.extend(current.take());
        } else if line.contains(':') {
            block.headers.push(line.to_string());
        } else if !line.is_empty() {
            block.body.push(line.to_string());
        }
    }
    blocks
}

/// Text-level refusals checked before looking for a key block.
fn reject_non_key_text(text: &str) -> Result<(), KeyError> {
    if text.starts_with("PuTTY-User-Key-File-") {
        return Err(KeyError::UnsupportedFormat {
            format: "PuTTY (.ppk)".to_string(),
        });
    }
    let first = text.lines().next().unwrap_or("").trim();
    let is_public_line = first.split_whitespace().next().is_some_and(|t| {
        t.starts_with("ssh-") || t.starts_with("ecdsa-sha2-") || t.starts_with("sk-")
    });
    if is_public_line || first.starts_with("---- BEGIN SSH2 PUBLIC KEY") {
        return Err(KeyError::PublicKeyPasted);
    }
    Ok(())
}

/// A label made safe to show in a message.
fn display_token(raw: &str, max: usize) -> String {
    let ok = !raw.is_empty()
        && raw.len() <= max
        && raw
            .chars()
            .all(|c| c.is_ascii_uppercase() || c.is_ascii_digit() || matches!(c, '-' | ' '));
    if ok {
        raw.to_string()
    } else {
        "an unrecognised format".to_string()
    }
}

const IMPORTABLE_LABELS: [&str; 5] = [
    "OPENSSH PRIVATE KEY",
    "RSA PRIVATE KEY",
    "EC PRIVATE KEY",
    "PRIVATE KEY",
    "ENCRYPTED PRIVATE KEY",
];

/// Why a block that is not an importable private key cannot be used.
fn block_problem(block: &Block) -> KeyError {
    let label = block.label.as_str();
    if label == "DSA PRIVATE KEY" {
        return KeyError::UnsupportedAlgorithm {
            algorithm: "dsa".to_string(),
        };
    }
    if label == "PUBLIC KEY" || label.ends_with(" PUBLIC KEY") {
        return KeyError::PublicKeyPasted;
    }
    if label.contains("CERTIFICATE") {
        return KeyError::UnsupportedFormat {
            format: "certificate".to_string(),
        };
    }
    KeyError::UnsupportedFormat {
        format: display_token(label, 40),
    }
}

/// A readable name for an algorithm OID the decoder does not model.
fn oid_name(oid: &str) -> String {
    match oid {
        "1.3.132.0.10" => "secp256k1".to_string(),
        "1.3.132.0.35" => "ecdsa-sha2-nistp521".to_string(),
        "1.2.840.10040.4.1" => "dsa".to_string(),
        "1.2.840.113549.1.1.10" => "RSA-PSS".to_string(),
        "1.3.101.110" => "X25519".to_string(),
        "1.3.101.111" => "X448".to_string(),
        "1.3.101.113" => "Ed448".to_string(),
        other => other.to_string(),
    }
}

/// Maps a russh decode failure for a key whose encryption is not in play.
fn map_decode_error(error: DecodeError) -> KeyError {
    match error {
        DecodeError::KeyIsEncrypted => KeyError::PassphraseRequired,
        DecodeError::UnsupportedKeyType {
            key_type_string, ..
        } => KeyError::UnsupportedAlgorithm {
            algorithm: key_type_string,
        },
        DecodeError::UnknownAlgorithm(oid) => KeyError::UnsupportedAlgorithm {
            algorithm: oid_name(&oid.to_string()),
        },
        other => KeyError::Corrupt {
            message: other.to_string(),
        },
    }
}

fn unsupported(format: impl Into<String>) -> KeyError {
    KeyError::UnsupportedFormat {
        format: format.into(),
    }
}

/// Checks a legacy PEM (`Proc-Type`/`DEK-Info`) before asking for a passphrase: only
/// RSA keys encrypted with AES-128-CBC can be decrypted.
fn check_legacy_pem(block: &Block) -> Result<(), KeyError> {
    let dek = block.header_value("DEK-Info:").unwrap_or("");
    let cipher = dek.split(',').next().unwrap_or("").trim();
    if block.label != "RSA PRIVATE KEY" {
        return Err(unsupported(format!(
            "passphrase-protected {} PEM",
            display_token(&block.label, 40)
        )));
    }
    if cipher != "AES-128-CBC" {
        return Err(unsupported(format!(
            "PEM key encrypted with {}",
            display_token(cipher, 32)
        )));
    }
    Ok(())
}

/// Checks an `ENCRYPTED PRIVATE KEY` block's PBES2 settings before decrypting.
fn check_pkcs8_encryption(block: &Block) -> Result<(), KeyError> {
    use pkcs8::pkcs5::pbes2::{EncryptionScheme as Cipher, Kdf, Pbkdf2Prf};
    use pkcs8::pkcs5::EncryptionScheme;
    use pkcs8::{der::Decode, EncryptedPrivateKeyInfoOwned};

    let (_, der) =
        pkcs8::der::pem::decode_vec(block.pem(64).as_bytes()).map_err(|e| KeyError::Corrupt {
            message: e.to_string(),
        })?;
    let info = EncryptedPrivateKeyInfoOwned::from_der(&der).map_err(|e| KeyError::Corrupt {
        message: e.to_string(),
    })?;
    let EncryptionScheme::Pbes2(params) = info.encryption_algorithm else {
        return Err(unsupported("PKCS#8 key with old PBES1 encryption"));
    };
    if !matches!(
        params.encryption,
        Cipher::Aes128Cbc { .. } | Cipher::Aes192Cbc { .. } | Cipher::Aes256Cbc { .. }
    ) {
        return Err(unsupported("PKCS#8 key encrypted with 3DES or DES"));
    }
    match params.kdf {
        Kdf::Pbkdf2(p) => {
            if !matches!(
                p.prf,
                Pbkdf2Prf::HmacWithSha256 | Pbkdf2Prf::HmacWithSha384 | Pbkdf2Prf::HmacWithSha512
            ) {
                return Err(unsupported("PKCS#8 key using PBKDF2 with SHA-1"));
            }
            if p.iteration_count > MAX_PBKDF2_ITERATIONS {
                return Err(unsupported(
                    "PKCS#8 key with extreme passphrase-hashing cost",
                ));
            }
        }
        Kdf::Scrypt(p) => {
            let memory = 128u128 * u128::from(p.cost_parameter) * u128::from(p.block_size);
            if memory > MAX_SCRYPT_MEMORY_BYTES || p.parallelization > MAX_SCRYPT_PARALLELISM {
                return Err(unsupported(
                    "PKCS#8 key with extreme passphrase-hashing cost",
                ));
            }
        }
        _ => return Err(unsupported("PKCS#8 key with an unknown passphrase scheme")),
    }
    Ok(())
}

/// Checks an `OPENSSH PRIVATE KEY` block: returns whether it is encrypted, refusing
/// ciphers that cannot be decrypted and absurd bcrypt costs before decrypting.
fn check_openssh(block: &Block) -> Result<bool, KeyError> {
    let key =
        PrivateKey::from_openssh(block.pem(70).as_bytes()).map_err(|e| KeyError::Corrupt {
            message: e.to_string(),
        })?;
    if !key.is_encrypted() {
        return Ok(false);
    }
    let cipher = key.cipher().as_str();
    if !(cipher.starts_with("aes") || cipher == "chacha20-poly1305@openssh.com") {
        return Err(unsupported(format!(
            "OpenSSH key encrypted with {}",
            display_token(&cipher.to_uppercase(), 32)
        )));
    }
    if let russh::keys::ssh_key::Kdf::Bcrypt { rounds, .. } = key.kdf() {
        if *rounds > MAX_BCRYPT_ROUNDS {
            return Err(unsupported(
                "OpenSSH key with extreme passphrase-hashing cost",
            ));
        }
    }
    Ok(true)
}

/// Decodes one importable block (the supported formats are OpenSSH, PKCS#1 RSA and
/// SEC1 EC PEM, PKCS#8 plain and encrypted, and RSA PEM encrypted with AES-128-CBC).
fn decode_block(block: &Block, passphrase: Option<&str>) -> Result<PrivateKey, KeyError> {
    let legacy = block.header_value("DEK-Info:").is_some()
        || block
            .header_value("Proc-Type:")
            .is_some_and(|v| v.contains("ENCRYPTED"));
    let encrypted = if legacy {
        check_legacy_pem(block)?;
        true
    } else if block.label == "ENCRYPTED PRIVATE KEY" {
        check_pkcs8_encryption(block)?;
        true
    } else if block.label == "OPENSSH PRIVATE KEY" {
        check_openssh(block)?
    } else {
        false
    };
    let pass = if encrypted {
        Some(passphrase.ok_or(KeyError::PassphraseRequired)?)
    } else {
        None
    };
    let pem = if block.label == "OPENSSH PRIVATE KEY" {
        block.pem(70)
    } else {
        block.pem(64)
    };
    decode_secret_key(&pem, pass).map_err(|e| match e {
        // The scheme was verified as supported above, so a failed decrypt means the
        // passphrase was wrong (or the body damaged, which looks the same).
        e if encrypted && !is_unsupported_key(&e) => KeyError::WrongPassphrase,
        e => map_decode_error(e),
    })
}

fn is_unsupported_key(error: &DecodeError) -> bool {
    matches!(
        error,
        DecodeError::UnsupportedKeyType { .. } | DecodeError::UnknownAlgorithm(_)
    )
}

/// Finds and decodes the first importable private key in `text`.
fn parse_private_key(text: &str, passphrase: Option<&str>) -> Result<PrivateKey, KeyError> {
    let text = text.trim_start_matches('\u{feff}').trim();
    reject_non_key_text(text)?;
    let blocks = pem_blocks(text);
    if blocks.is_empty() {
        return Err(KeyError::Parse {
            message: "no private key header found".to_string(),
        });
    }
    let mut first_problem = None;
    for block in &blocks {
        if IMPORTABLE_LABELS.contains(&block.label.as_str()) {
            return decode_block(block, passphrase);
        }
        first_problem.get_or_insert_with(|| block_problem(block));
    }
    Err(first_problem.unwrap_or(KeyError::Parse {
        message: "no private key found".to_string(),
    }))
}

/// Imports a private key given as text (OpenSSH or PEM), returning its OpenSSH form.
/// The whole import runs behind a panic guard: the decoders are third-party and have
/// panicking branches that must never unwind into Swift.
#[uniffi::export]
pub fn import_private_key(
    openssh: String,
    passphrase: Option<String>,
) -> Result<KeyMaterial, KeyError> {
    guarded(|| {
        let key = parse_private_key(&openssh, passphrase.as_deref())?;
        material(&key)
    })
}

/// Runs `f`, turning a panic inside a third-party decoder into a `Corrupt` error.
fn guarded<T>(
    f: impl FnOnce() -> Result<T, KeyError> + std::panic::UnwindSafe,
) -> Result<T, KeyError> {
    std::panic::catch_unwind(f).unwrap_or_else(|_| {
        Err(KeyError::Corrupt {
            message: "decoder failure".to_string(),
        })
    })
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
    fn import_encrypted_key_without_passphrase_requires_one() {
        // An encrypted key generated for this test:
        let enc = encrypted_fixture();
        let err = import_private_key(enc, None).unwrap_err();
        assert!(matches!(err, KeyError::PassphraseRequired), "{err:?}");
    }

    #[test]
    fn import_encrypted_key_with_wrong_passphrase_is_named_wrong() {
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

    // ---- Classification before decrypting, multi-block text, guards ----

    use pkcs8::{der::Decode, der::Encode, EncryptedPrivateKeyInfoOwned};

    // russh writes MIME-wrapped (76 column) PEM; `pem_blocks` re-wraps to 64.

    fn der_pem(label: &str, der: &[u8]) -> String {
        pkcs8::der::pem::encode_string(label, pkcs8::LineEnding::LF, der).expect("pem")
    }

    /// An ENCRYPTED PRIVATE KEY (PBES2, PBKDF2-SHA256, AES) rebuilt after `change`.
    fn pkcs8_encrypted_with(change: impl FnOnce(&mut pkcs8::pkcs5::pbes2::Parameters)) -> String {
        let ed = PrivateKey::random(&mut UnwrapErr(SysRng), Algorithm::Ed25519).unwrap();
        let pem = pkcs8_encrypted_pem(&ed, "hunter2");
        let (_, der) = pkcs8::der::pem::decode_vec(pem_blocks(&pem)[0].pem(64).as_bytes()).unwrap();
        let mut info = EncryptedPrivateKeyInfoOwned::from_der(&der).unwrap();
        let pkcs8::pkcs5::EncryptionScheme::Pbes2(params) = &mut info.encryption_algorithm else {
            panic!("expected PBES2");
        };
        change(params);
        der_pem("ENCRYPTED PRIVATE KEY", &info.to_der().unwrap())
    }

    fn unsupported_format(err: KeyError) -> String {
        match err {
            KeyError::UnsupportedFormat { format } => format,
            other => panic!("expected UnsupportedFormat, got {other:?}"),
        }
    }

    #[test]
    fn pkcs8_with_a_sha1_prf_is_named_unsupported_not_a_wrong_passphrase() {
        let pem = pkcs8_encrypted_with(|p| {
            if let pkcs8::pkcs5::pbes2::Kdf::Pbkdf2(k) = &mut p.kdf {
                k.prf = pkcs8::pkcs5::pbes2::Pbkdf2Prf::HmacWithSha1;
            }
        });
        assert_eq!(
            unsupported_format(import_err(&pem, Some("hunter2"))),
            "PKCS#8 key using PBKDF2 with SHA-1"
        );
        // Checked before the passphrase is asked for.
        assert_eq!(
            unsupported_format(import_err(&pem, None)),
            "PKCS#8 key using PBKDF2 with SHA-1"
        );
    }

    #[test]
    fn pkcs8_kdf_cost_boundaries() {
        let at_cap = pkcs8_encrypted_with(|p| {
            if let pkcs8::pkcs5::pbes2::Kdf::Pbkdf2(k) = &mut p.kdf {
                k.iteration_count = MAX_PBKDF2_ITERATIONS;
            }
        });
        // At the cap the scheme is accepted (the passphrase is then simply required).
        assert!(matches!(
            import_err(&at_cap, None),
            KeyError::PassphraseRequired
        ));
        let over = pkcs8_encrypted_with(|p| {
            if let pkcs8::pkcs5::pbes2::Kdf::Pbkdf2(k) = &mut p.kdf {
                k.iteration_count = MAX_PBKDF2_ITERATIONS + 1;
            }
        });
        assert_eq!(
            unsupported_format(import_err(&over, Some("hunter2"))),
            "PKCS#8 key with extreme passphrase-hashing cost"
        );
    }

    #[test]
    fn pkcs8_scrypt_memory_cap() {
        let pem = pkcs8_encrypted_with(|p| {
            let salt = match &p.kdf {
                pkcs8::pkcs5::pbes2::Kdf::Pbkdf2(k) => k.salt,
                _ => unreachable!(),
            };
            p.kdf = pkcs8::pkcs5::pbes2::Kdf::Scrypt(pkcs8::pkcs5::pbes2::ScryptParams {
                salt,
                cost_parameter: 1 << 30,
                block_size: 8,
                parallelization: 1,
                key_length: None,
            });
        });
        assert_eq!(
            unsupported_format(import_err(&pem, Some("hunter2"))),
            "PKCS#8 key with extreme passphrase-hashing cost"
        );
    }

    /// An OpenSSH key encrypted with `pass`, as PEM text.
    fn encrypted_openssh(pass: &str) -> String {
        let key = PrivateKey::random(&mut UnwrapErr(SysRng), Algorithm::Ed25519).unwrap();
        key.encrypt(&mut SysRng, pass.as_bytes())
            .unwrap()
            .to_openssh(LineEnding::LF)
            .unwrap()
            .to_string()
    }

    /// Rewrites the cipher name (and optionally the bcrypt rounds) inside an OpenSSH
    /// private key blob.
    fn patch_openssh(pem: &str, cipher: Option<&str>, rounds: Option<u32>) -> String {
        let (_, mut blob) =
            pkcs8::der::pem::decode_vec(pem_blocks(pem)[0].pem(64).as_bytes()).unwrap();
        let magic = b"openssh-key-v1\0".len();
        let read =
            |b: &[u8], at: usize| u32::from_be_bytes(b[at..at + 4].try_into().unwrap()) as usize;
        let cipher_len = read(&blob, magic);
        if let Some(name) = cipher {
            let mut patched = blob[..magic].to_vec();
            patched.extend((name.len() as u32).to_be_bytes());
            patched.extend(name.as_bytes());
            patched.extend(&blob[magic + 4 + cipher_len..]);
            blob = patched;
        }
        if let Some(rounds) = rounds {
            let cipher_len = read(&blob, magic);
            let kdf_at = magic + 4 + cipher_len;
            let kdf_len = read(&blob, kdf_at);
            let opts_at = kdf_at + 4 + kdf_len;
            let opts_len = read(&blob, opts_at);
            let end = opts_at + 4 + opts_len;
            blob[end - 4..end].copy_from_slice(&rounds.to_be_bytes());
        }
        der_pem("OPENSSH PRIVATE KEY", &blob)
    }

    #[test]
    fn openssh_3des_is_named_unsupported_not_a_wrong_passphrase() {
        let pem = patch_openssh(&encrypted_openssh("pw"), Some("3des-cbc"), None);
        assert_eq!(
            unsupported_format(import_err(&pem, Some("pw"))),
            "OpenSSH key encrypted with 3DES-CBC"
        );
    }

    #[test]
    fn openssh_bcrypt_rounds_over_the_cap_are_refused() {
        let pem = patch_openssh(&encrypted_openssh("pw"), None, Some(MAX_BCRYPT_ROUNDS + 1));
        assert_eq!(
            unsupported_format(import_err(&pem, Some("pw"))),
            "OpenSSH key with extreme passphrase-hashing cost"
        );
    }

    #[test]
    fn double_spaced_openssh_still_asks_for_the_passphrase() {
        let spaced = encrypted_openssh("pw")
            .lines()
            .collect::<Vec<_>>()
            .join("\n\n");
        assert!(matches!(
            import_err(&spaced, None),
            KeyError::PassphraseRequired
        ));
        assert_eq!(import_ok(&spaced, Some("pw")).algorithm, "ed25519");
    }

    #[test]
    fn legacy_ec_pem_is_unsupported_even_with_the_right_passphrase() {
        let pem = pem_text(
            "EC PRIVATE KEY",
            "Proc-Type: 4,ENCRYPTED\nDEK-Info: AES-128-CBC,0123456789ABCDEF0123456789ABCDEF\n\nQUJDREVGR0hJSktMTU5PUA==",
        );
        for pass in [Some("hunter2"), None] {
            assert_eq!(
                unsupported_format(import_err(&pem, pass)),
                "passphrase-protected EC PRIVATE KEY PEM"
            );
        }
    }

    #[test]
    fn dek_info_without_proc_type_is_still_legacy_encryption() {
        let pem = pem_text(
            "RSA PRIVATE KEY",
            "DEK-Info: AES-128-CBC,0123456789ABCDEF0123456789ABCDEF\n\nQUJDREVGR0hJSktMTU5PUA==",
        );
        assert!(matches!(
            import_err(&pem, None),
            KeyError::PassphraseRequired
        ));
    }

    #[test]
    fn hostile_dek_info_cipher_text_is_never_echoed() {
        let pem = pem_text(
            "RSA PRIVATE KEY",
            "Proc-Type: 4,ENCRYPTED\nDEK-Info: <script>alert(1)</script>,00\n\nQUJD",
        );
        assert_eq!(
            unsupported_format(import_err(&pem, Some("x"))),
            "PEM key encrypted with an unrecognised format"
        );
    }

    /// A PKCS#1 RSA key encrypted the legacy OpenSSL way (AES-128-CBC, MD5 key schedule).
    fn legacy_encrypted_rsa_pem(key: &PrivateKey, pass: &str) -> String {
        use aes::cipher::{block_padding::Pkcs7, BlockModeEncrypt, KeyIvInit};
        use pkcs1::EncodeRsaPrivateKey;
        let sk = rsa::RsaPrivateKey::try_from(key.key_data().rsa().unwrap()).unwrap();
        let mut buf = sk.to_pkcs1_der().unwrap().as_bytes().to_vec();
        let len = buf.len();
        buf.resize(len + 16, 0);
        let iv: [u8; 16] = *b"0123456789abcdef";
        let mut ctx = md5::Context::new();
        ctx.consume(pass.as_bytes());
        ctx.consume(&iv[..8]);
        let k = ctx.finalize().0;
        let ct = cbc::Encryptor::<aes::Aes128>::new_from_slices(&k, &iv)
            .unwrap()
            .encrypt_padded::<Pkcs7>(&mut buf, len)
            .unwrap()
            .to_vec();
        let iv_hex: String = iv.iter().map(|b| format!("{b:02X}")).collect();
        let body = der_pem("RSA PRIVATE KEY", &ct);
        let body = body.lines().skip(1).collect::<Vec<_>>().join("\n");
        format!(
            "{PEM_DASHES}BEGIN RSA PRIVATE KEY{PEM_DASHES}\nProc-Type: 4,ENCRYPTED\nDEK-Info: AES-128-CBC,{iv_hex}\n\n{body}\n"
        )
    }

    #[test]
    fn legacy_aes128_rsa_pem_decrypts_with_the_right_passphrase() {
        let key = rsa_key();
        let pem = legacy_encrypted_rsa_pem(&key, "hunter2");
        let m = import_ok(&pem, Some("hunter2"));
        assert_eq!(m.fingerprint_sha256, fingerprint(&key));
        assert!(matches!(
            import_err(&pem, Some("wrong")),
            KeyError::WrongPassphrase
        ));
    }

    #[test]
    fn certificate_then_key_imports_the_key() {
        let ed = PrivateKey::random(&mut UnwrapErr(SysRng), Algorithm::Ed25519).unwrap();
        let text = format!(
            "Bag Attributes\n    friendlyName: x\n{}\n{}",
            pem_text("CERTIFICATE", "AAAA"),
            pkcs8_pem(&ed)
        );
        assert_eq!(import_ok(&text, None).fingerprint_sha256, fingerprint(&ed));
    }

    #[test]
    fn only_a_certificate_is_named_a_certificate() {
        assert_eq!(
            unsupported_format(import_err(&pem_text("CERTIFICATE", "AAAA"), None)),
            "certificate"
        );
    }

    #[test]
    fn any_public_key_label_is_a_public_key() {
        for label in [
            "PUBLIC KEY",
            "RSA PUBLIC KEY",
            "EC PUBLIC KEY",
            "X PUBLIC KEY",
        ] {
            assert!(
                matches!(
                    import_err(&pem_text(label, "AAAA"), None),
                    KeyError::PublicKeyPasted
                ),
                "{label}"
            );
        }
    }

    #[test]
    fn unknown_labels_are_named_and_hostile_ones_are_not_echoed() {
        assert_eq!(
            unsupported_format(import_err(&pem_text("PGP PRIVATE KEY BLOCK", "AAAA"), None)),
            "PGP PRIVATE KEY BLOCK"
        );
        assert_eq!(
            unsupported_format(import_err(&pem_text("evil <b>", "AAAA"), None)),
            "an unrecognised format"
        );
    }

    #[test]
    fn a_byte_order_mark_is_ignored() {
        let ed = PrivateKey::random(&mut UnwrapErr(SysRng), Algorithm::Ed25519).unwrap();
        let text = format!("\u{feff}{}", pkcs8_pem(&ed));
        assert_eq!(import_ok(&text, None).algorithm, "ed25519");
    }

    #[test]
    fn decode_errors_map_to_the_right_classes() {
        let oid = |s: &str| DecodeError::UnknownAlgorithm(pkcs8::ObjectIdentifier::new_unwrap(s));
        assert!(matches!(
            map_decode_error(oid("1.3.132.0.10")),
            KeyError::UnsupportedAlgorithm { algorithm } if algorithm == "secp256k1"
        ));
        assert!(matches!(
            map_decode_error(oid("1.2.3.4")),
            KeyError::UnsupportedAlgorithm { algorithm } if algorithm == "1.2.3.4"
        ));
        assert!(matches!(
            map_decode_error(DecodeError::KeyIsEncrypted),
            KeyError::PassphraseRequired
        ));
        assert!(matches!(
            map_decode_error(DecodeError::CouldNotReadKey),
            KeyError::Corrupt { .. }
        ));
    }

    #[test]
    fn a_panic_in_the_decoder_becomes_a_corrupt_error() {
        let result = guarded(|| -> Result<KeyMaterial, KeyError> { panic!("decoder bug") });
        assert!(matches!(result, Err(KeyError::Corrupt { .. })));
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
