// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only

//! SSH algorithm allowlist, the closed set of algorithms Semicolyn offers during
//! negotiation, per the SSH-algorithms spec.
//!
//! Three spec'd algorithms are absent from russh 0.61.2 and omitted from v1
//! (they auto-enter when russh gains them):
//!   - sntrup761x25519-sha512@openssh.com (Tier 1 KEX), ML-KEM remains the PQC KEX.
//!   - umac-128-etm@openssh.com (Tier 1 MAC).
//!   - hmac-sha1-96 (Tier 3 MAC).
//!
//! The spec also lists `ssh-ed25519-cert-v01@openssh.com` as a Tier-1 host-key
//! algorithm, but russh 0.61.2's *client* cannot verify a server host
//! *certificate*: the client kex (`client/kex.rs`) decodes the server host key
//! as a plain `PublicKey` (`parse_public_key`) and the trust delegate only ever
//! sees a `PublicKey`, there is no CA-signature / principal / validity path.
//! Advertising the cert variant would therefore promise a capability we cannot
//! honor, so the host-key list stays bare-key only and the
//! `host_key_list_excludes_unverifiable_cert_variants` test guards against
//! re-adding it. This lifts when russh gains client-side host-cert verification.

//! Known limit (upstream): russh verifies the server's host-key signature with the
//! algorithm named in the signature blob, not the one negotiated, so a server could
//! sign with a weaker RSA hash than the Tier-1 `rsa-sha2-*` we offered. Not patched
//! here; a Tier-3 host key (`ssh-rsa`) is still flagged only when it is the negotiated
//! name.

use russh::keys::ssh_key::{Algorithm, EcdsaCurve, HashAlg};
use russh::{cipher, compression, kex, mac, Preferred};
use std::borrow::Cow;

/// Builds the russh negotiation preference list from the two per-host toggles.
/// Closed set: only algorithms on a permitted tier are offered. Tier order is
/// preference order, strongest first.
pub(crate) fn build_preferred(allow_legacy: bool, allow_deprecated: bool) -> Preferred {
    // Tier 1, always offered. PQ-hybrid KEX leads.
    let mut kex_algs = vec![
        kex::MLKEM768X25519_SHA256,
        kex::CURVE25519,
        kex::CURVE25519_PRE_RFC_8731,
        kex::ECDH_SHA2_NISTP256,
        kex::ECDH_SHA2_NISTP384,
        kex::ECDH_SHA2_NISTP521,
        kex::DH_G16_SHA512,
        kex::DH_G18_SHA512,
    ];
    let mut cipher_algs = vec![
        cipher::CHACHA20_POLY1305,
        cipher::AES_256_GCM,
        cipher::AES_128_GCM,
        cipher::AES_256_CTR,
        cipher::AES_192_CTR,
        cipher::AES_128_CTR,
    ];
    // umac-128-etm@openssh.com is spec'd Tier 1 but absent from russh 0.61 (omitted).
    let mut mac_algs = vec![
        mac::HMAC_SHA256_ETM,
        mac::HMAC_SHA512_ETM,
        mac::HMAC_SHA256,
        mac::HMAC_SHA512,
    ];
    let mut host_keys = vec![
        Algorithm::Ed25519,
        Algorithm::Rsa {
            hash: Some(HashAlg::Sha512),
        },
        Algorithm::Rsa {
            hash: Some(HashAlg::Sha256),
        },
        Algorithm::Ecdsa {
            curve: EcdsaCurve::NistP256,
        },
        Algorithm::Ecdsa {
            curve: EcdsaCurve::NistP384,
        },
        Algorithm::Ecdsa {
            curve: EcdsaCurve::NistP521,
        },
    ];

    // Tier 2, legacy but allowed (per-host `semicolyn.allowLegacyAlgorithms`).
    if allow_legacy {
        kex_algs.push(kex::DH_G14_SHA256);
        kex_algs.push(kex::DH_GEX_SHA256);
        cipher_algs.push(cipher::AES_256_CBC);
        cipher_algs.push(cipher::AES_192_CBC);
        cipher_algs.push(cipher::AES_128_CBC);
    }

    // Tier 3, legacy & risky (per-host `semicolyn.allowDeprecatedAlgorithms`).
    // Every connection that negotiates one of these shows a warning (Phase 1b
    // uses `is_tier3` to detect it). hmac-sha1-96 is spec'd here but absent from
    // russh 0.61 (omitted).
    if allow_deprecated {
        kex_algs.push(kex::DH_G14_SHA1);
        kex_algs.push(kex::DH_GEX_SHA1);
        mac_algs.push(mac::HMAC_SHA1);
        host_keys.push(Algorithm::Rsa { hash: None }); // ssh-rsa (SHA-1)
    }

    Preferred {
        kex: Cow::Owned(kex_algs),
        key: Cow::Owned(host_keys),
        cipher: Cow::Owned(cipher_algs),
        mac: Cow::Owned(mac_algs),
        compression: Cow::Borrowed(&[compression::NONE]),
        // Host certificates are not offered: trust is TOFU on the bare host key,
        // so `check_server_key` refuses any certificate it is shown.
        host_key_certificates: Cow::Borrowed(&[]),
    }
}

/// Wire names of the Tier-3 algorithms Semicolyn can offer. After a handshake,
/// Phase 1b matches each negotiated algorithm name against this set to decide
/// whether to raise the outdated-cryptography warning (ssh-algorithms-design
/// §"Tier 3 warning UX"). hmac-sha1-96 is spec'd Tier 3 but absent from russh
/// 0.61, so it is not listed here.
pub(crate) const TIER3_WIRE_NAMES: &[&str] = &[
    "diffie-hellman-group14-sha1",
    "diffie-hellman-group-exchange-sha1",
    "ssh-rsa",
    "hmac-sha1",
];

/// True if `name` (a negotiated algorithm's wire name) is a Tier-3 algorithm.
pub(crate) fn is_tier3(name: &str) -> bool {
    TIER3_WIRE_NAMES.contains(&name)
}

/// True for ciphers that authenticate the packet themselves (AEAD). Their MAC
/// negotiation is unused on the wire, so a Tier-3 MAC name there is not "in use".
pub(crate) fn is_aead_cipher(name: &str) -> bool {
    name == "chacha20-poly1305@openssh.com" || name.contains("-gcm@")
}

/// The Tier-3 algorithm names a key exchange actually put in use, in first-seen order
/// without repeats. Each direction negotiates its own cipher and MAC (client to server,
/// server to client); a direction's MAC counts only when that direction's cipher is
/// not AEAD.
pub(crate) fn negotiated_tier3(
    kex: &str,
    key: &str,
    client_cipher: &str,
    server_cipher: &str,
    client_mac: &str,
    server_mac: &str,
) -> Vec<String> {
    let mut names = vec![kex, key, client_cipher, server_cipher];
    if !is_aead_cipher(client_cipher) {
        names.push(client_mac);
    }
    if !is_aead_cipher(server_cipher) {
        names.push(server_mac);
    }
    let mut out: Vec<String> = Vec::new();
    for name in names {
        if is_tier3(name) && !out.iter().any(|n| n == name) {
            out.push(name.to_string());
        }
    }
    out
}

/// Whether a key exchange may proceed, given the Tier-3 names it introduces.
#[derive(Debug, PartialEq, Eq)]
pub(crate) enum KexVerdict {
    Allow,
    /// A rekey brought in a Tier-3 algorithm the user was never told about.
    Reject {
        algorithm: String,
    },
}

/// The first key exchange is always allowed: the app decides about it right after the
/// handshake, before any credential is sent. A later one (a rekey) is refused when it
/// introduces a Tier-3 name that was neither in use before nor accepted by the user,
/// so a server cannot quietly downgrade a live session.
pub(crate) fn kex_verdict(
    first: bool,
    accepted: Option<&[String]>,
    already_flagged: &[String],
    new: &[String],
) -> KexVerdict {
    if first {
        return KexVerdict::Allow;
    }
    let accepted = accepted.unwrap_or(&[]);
    for name in new {
        if !already_flagged.contains(name) && !accepted.contains(name) {
            return KexVerdict::Reject {
                algorithm: name.clone(),
            };
        }
    }
    KexVerdict::Allow
}

/// The hash an RSA user key signs with, and whether that is the Tier-3 SHA-1 signature.
#[derive(Debug, PartialEq, Eq)]
pub(crate) struct RsaAuthHash {
    pub hash: Option<HashAlg>,
    pub sha1: bool,
}

/// Picks the RSA signature hash from what the server advertised (`best`: `Some(Some(h))`
/// = strongest SHA-2 it accepts, `Some(None)` = only SHA-1 `ssh-rsa`, `None` = it never
/// said). Without Tier 3 the signature is never SHA-1: like OpenSSH 8.8+, an unknown
/// server gets `rsa-sha2-256` (and may refuse it, which is a normal auth failure). With
/// Tier 3 on, a server that only offers SHA-1, or says nothing, gets SHA-1.
pub(crate) fn rsa_auth_hash(best: Option<Option<HashAlg>>, allow_deprecated: bool) -> RsaAuthHash {
    match best {
        Some(Some(hash)) => RsaAuthHash {
            hash: Some(hash),
            sha1: false,
        },
        Some(None) | None if allow_deprecated => RsaAuthHash {
            hash: None,
            sha1: true,
        },
        _ => RsaAuthHash {
            hash: Some(HashAlg::Sha256),
            sha1: false,
        },
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn kex_wire(p: &russh::Preferred) -> Vec<&str> {
        p.kex.iter().map(|n| n.as_ref()).collect::<Vec<&str>>()
    }
    fn cipher_wire(p: &russh::Preferred) -> Vec<&str> {
        p.cipher.iter().map(|n| n.as_ref()).collect::<Vec<&str>>()
    }
    fn mac_wire(p: &russh::Preferred) -> Vec<&str> {
        p.mac.iter().map(|n| n.as_ref()).collect::<Vec<&str>>()
    }
    fn key_wire(p: &russh::Preferred) -> Vec<&str> {
        p.key.iter().map(|a| a.as_str()).collect::<Vec<&str>>()
    }
    fn comp_wire(p: &russh::Preferred) -> Vec<&str> {
        p.compression
            .iter()
            .map(|n| n.as_ref())
            .collect::<Vec<&str>>()
    }

    // Expected Tier-1 lists, in exact preference order (strongest first). The
    // exact-equality assertions below catch any drop, addition, reorder, or
    // typo, far stronger than membership checks. Tier-4 dead algorithms are
    // proven absent by exact equality (they appear in no expected list).
    const T1_KEX: &[&str] = &[
        "mlkem768x25519-sha256",
        "curve25519-sha256",
        "curve25519-sha256@libssh.org",
        "ecdh-sha2-nistp256",
        "ecdh-sha2-nistp384",
        "ecdh-sha2-nistp521",
        "diffie-hellman-group16-sha512",
        "diffie-hellman-group18-sha512",
    ];
    const T1_CIPHER: &[&str] = &[
        "chacha20-poly1305@openssh.com",
        "aes256-gcm@openssh.com",
        "aes128-gcm@openssh.com",
        "aes256-ctr",
        "aes192-ctr",
        "aes128-ctr",
    ];
    const T1_MAC: &[&str] = &[
        "hmac-sha2-256-etm@openssh.com",
        "hmac-sha2-512-etm@openssh.com",
        "hmac-sha2-256",
        "hmac-sha2-512",
    ];
    const T1_KEY: &[&str] = &[
        "ssh-ed25519",
        "rsa-sha2-512",
        "rsa-sha2-256",
        "ecdsa-sha2-nistp256",
        "ecdsa-sha2-nistp384",
        "ecdsa-sha2-nistp521",
    ];

    // Tier-2 (legacy) appends, in append order.
    const T2_KEX: &[&str] = &[
        "diffie-hellman-group14-sha256",
        "diffie-hellman-group-exchange-sha256",
    ];
    const T2_CIPHER: &[&str] = &["aes256-cbc", "aes192-cbc", "aes128-cbc"];

    // Tier-3 (deprecated) appends, in append order.
    const T3_KEX: &[&str] = &[
        "diffie-hellman-group14-sha1",
        "diffie-hellman-group-exchange-sha1",
    ];
    const T3_MAC: &[&str] = &["hmac-sha1"];
    const T3_KEY: &[&str] = &["ssh-rsa"];

    #[test]
    fn tier1_only_exact_ordered() {
        let p = build_preferred(false, false);
        assert_eq!(kex_wire(&p), T1_KEX);
        assert_eq!(cipher_wire(&p), T1_CIPHER);
        assert_eq!(mac_wire(&p), T1_MAC);
        assert_eq!(key_wire(&p), T1_KEY);
        assert_eq!(comp_wire(&p), ["none"]);
    }

    #[test]
    fn legacy_adds_tier2_exact_ordered() {
        let p = build_preferred(true, false);
        assert_eq!(kex_wire(&p), [T1_KEX, T2_KEX].concat());
        assert_eq!(cipher_wire(&p), [T1_CIPHER, T2_CIPHER].concat());
        // legacy touches only KEX + cipher; MAC and host-key stay Tier-1.
        assert_eq!(mac_wire(&p), T1_MAC);
        assert_eq!(key_wire(&p), T1_KEY);
    }

    #[test]
    fn deprecated_adds_tier3_exact_ordered() {
        let p = build_preferred(false, true);
        assert_eq!(kex_wire(&p), [T1_KEX, T3_KEX].concat());
        assert_eq!(mac_wire(&p), [T1_MAC, T3_MAC].concat());
        assert_eq!(key_wire(&p), [T1_KEY, T3_KEY].concat());
        // deprecated does not pull in Tier-2 ciphers.
        assert_eq!(cipher_wire(&p), T1_CIPHER);
    }

    #[test]
    fn both_toggles_exact_ordered_tier2_before_tier3() {
        let p = build_preferred(true, true);
        // Tier-2 appends precede Tier-3 appends (legacy block runs first).
        assert_eq!(kex_wire(&p), [T1_KEX, T2_KEX, T3_KEX].concat());
        assert_eq!(cipher_wire(&p), [T1_CIPHER, T2_CIPHER].concat());
        assert_eq!(mac_wire(&p), [T1_MAC, T3_MAC].concat());
        assert_eq!(key_wire(&p), [T1_KEY, T3_KEY].concat());
        // Tier-4 floor: dead algorithms appear in no list even with both toggles.
        for dead in [
            "3des-cbc",
            "ssh-dss",
            "hmac-md5",
            "arcfour",
            "diffie-hellman-group1-sha1",
        ] {
            assert!(!kex_wire(&p).contains(&dead));
            assert!(!cipher_wire(&p).contains(&dead));
            assert!(!mac_wire(&p).contains(&dead));
            assert!(!key_wire(&p).contains(&dead));
        }
    }

    #[test]
    fn host_key_list_excludes_unverifiable_cert_variants() {
        // russh 0.61's client cannot verify a server host *certificate* (kex
        // parses the host key as a plain PublicKey; the trust delegate sees no
        // CA / principals / validity). Offering a `*-cert-v01@openssh.com`
        // host-key algorithm would advertise a capability we cannot honor, so no
        // tier, not even with both toggles on, may include one. Asserting this
        // across all four toggle combinations fails the moment a cert variant is
        // added before russh can back it.
        for (legacy, deprecated) in [(false, false), (true, false), (false, true), (true, true)] {
            let p = build_preferred(legacy, deprecated);
            for name in key_wire(&p) {
                assert!(
                    !name.ends_with("-cert-v01@openssh.com"),
                    "host-key list must not offer unverifiable cert variant {name} \
                     (legacy={legacy}, deprecated={deprecated})"
                );
            }
        }
    }

    #[test]
    fn tier3_classifier_flags_negotiated_names() {
        assert!(is_tier3("ssh-rsa"));
        assert!(is_tier3("hmac-sha1"));
        assert!(is_tier3("diffie-hellman-group14-sha1"));
        assert!(is_tier3("diffie-hellman-group-exchange-sha1"));
        assert!(!is_tier3("curve25519-sha256"));
        assert!(!is_tier3("aes256-gcm@openssh.com"));
    }

    #[test]
    fn classifier_matches_what_the_deprecated_toggle_actually_adds() {
        // Every Tier-3 algorithm the builder appends must be classified Tier-3,
        // and nothing the Tier-1 builder offers may be, keeps the warning hook
        // and the offered set from drifting apart.
        let tier1 = build_preferred(false, false);
        let offered: Vec<&str> = [
            kex_wire(&tier1),
            cipher_wire(&tier1),
            mac_wire(&tier1),
            key_wire(&tier1),
        ]
        .concat();
        for name in offered {
            assert!(
                !is_tier3(name),
                "Tier-1 algorithm {name} must not be Tier-3"
            );
        }
        for name in [T3_KEX, T3_MAC, T3_KEY].concat() {
            assert!(
                is_tier3(name),
                "appended Tier-3 algorithm {name} must classify as Tier-3"
            );
        }
    }

    #[test]
    fn tier2_algorithms_are_not_classified_tier3() {
        // Tier 2 (no warning) must never trip the Tier-3 warning hook.
        for name in [T2_KEX, T2_CIPHER].concat() {
            assert!(
                !is_tier3(name),
                "Tier-2 algorithm {name} must not be Tier-3"
            );
        }
    }

    fn names(v: &[&str]) -> Vec<String> {
        v.iter().map(|s| s.to_string()).collect()
    }

    #[test]
    fn aead_cipher_classification() {
        assert!(is_aead_cipher("chacha20-poly1305@openssh.com"));
        assert!(is_aead_cipher("aes256-gcm@openssh.com"));
        assert!(is_aead_cipher("aes128-gcm@openssh.com"));
        assert!(!is_aead_cipher("aes256-ctr"));
        assert!(!is_aead_cipher("aes128-cbc"));
    }

    #[test]
    fn mac_is_not_in_use_under_an_aead_cipher() {
        // hmac-sha1 negotiated but unused: the cipher authenticates the packets.
        let got = negotiated_tier3(
            "curve25519-sha256",
            "ssh-ed25519",
            "chacha20-poly1305@openssh.com",
            "chacha20-poly1305@openssh.com",
            "hmac-sha1",
            "hmac-sha1",
        );
        assert!(got.is_empty(), "got {got:?}");
        let gcm = negotiated_tier3(
            "curve25519-sha256",
            "ssh-ed25519",
            "aes256-gcm@openssh.com",
            "aes256-gcm@openssh.com",
            "hmac-sha1",
            "hmac-sha1",
        );
        assert!(gcm.is_empty(), "got {gcm:?}");
    }

    /// Each direction has its own cipher: a SHA-1 MAC is in use in exactly the
    /// direction whose cipher is not AEAD, whichever direction that is.
    #[test]
    fn mac_counts_per_direction() {
        let server_side = negotiated_tier3(
            "curve25519-sha256",
            "ssh-ed25519",
            "chacha20-poly1305@openssh.com",
            "aes256-ctr",
            "hmac-sha2-256",
            "hmac-sha1",
        );
        assert_eq!(server_side, names(&["hmac-sha1"]));
        let client_side = negotiated_tier3(
            "curve25519-sha256",
            "ssh-ed25519",
            "aes256-ctr",
            "aes256-gcm@openssh.com",
            "hmac-sha1",
            "hmac-sha2-256",
        );
        assert_eq!(client_side, names(&["hmac-sha1"]));
        // The AEAD direction's SHA-1 MAC is unused, so nothing is in use.
        let none = negotiated_tier3(
            "curve25519-sha256",
            "ssh-ed25519",
            "aes256-ctr",
            "aes256-gcm@openssh.com",
            "hmac-sha2-256",
            "hmac-sha1",
        );
        assert!(none.is_empty(), "got {none:?}");
    }

    #[test]
    fn mac_counts_under_a_non_aead_cipher_and_names_are_deduped() {
        let got = negotiated_tier3(
            "diffie-hellman-group14-sha1",
            "ssh-rsa",
            "aes256-ctr",
            "aes256-ctr",
            "hmac-sha1",
            "hmac-sha1",
        );
        assert_eq!(
            got,
            names(&["diffie-hellman-group14-sha1", "ssh-rsa", "hmac-sha1"])
        );
    }

    #[test]
    fn first_kex_is_always_allowed() {
        assert_eq!(
            kex_verdict(true, None, &[], &names(&["ssh-rsa"])),
            KexVerdict::Allow
        );
    }

    #[test]
    fn rekey_with_a_new_tier3_name_is_rejected_naming_it() {
        assert_eq!(
            kex_verdict(
                false,
                Some(&names(&["ssh-rsa"])),
                &names(&["ssh-rsa"]),
                &names(&["hmac-sha1"])
            ),
            KexVerdict::Reject {
                algorithm: "hmac-sha1".into()
            }
        );
        // Nothing accepted yet (the app never answered): still rejected.
        assert_eq!(
            kex_verdict(false, None, &[], &names(&["ssh-rsa"])),
            KexVerdict::Reject {
                algorithm: "ssh-rsa".into()
            }
        );
    }

    #[test]
    fn rekey_repeating_known_or_accepted_names_is_allowed() {
        assert_eq!(
            kex_verdict(false, None, &names(&["ssh-rsa"]), &names(&["ssh-rsa"])),
            KexVerdict::Allow
        );
        assert_eq!(
            kex_verdict(
                false,
                Some(&names(&["hmac-sha1"])),
                &[],
                &names(&["hmac-sha1"])
            ),
            KexVerdict::Allow
        );
        assert_eq!(kex_verdict(false, None, &[], &[]), KexVerdict::Allow);
    }

    #[test]
    fn rsa_hash_prefers_the_servers_sha2() {
        for deprecated in [false, true] {
            assert_eq!(
                rsa_auth_hash(Some(Some(HashAlg::Sha512)), deprecated),
                RsaAuthHash {
                    hash: Some(HashAlg::Sha512),
                    sha1: false
                }
            );
        }
    }

    #[test]
    fn rsa_hash_never_sha1_without_tier3() {
        for best in [None, Some(None)] {
            assert_eq!(
                rsa_auth_hash(best, false),
                RsaAuthHash {
                    hash: Some(HashAlg::Sha256),
                    sha1: false
                }
            );
        }
    }

    #[test]
    fn rsa_hash_falls_back_to_flagged_sha1_with_tier3() {
        for best in [None, Some(None)] {
            assert_eq!(
                rsa_auth_hash(best, true),
                RsaAuthHash {
                    hash: None,
                    sha1: true
                }
            );
        }
    }

    #[test]
    fn swift_tier_lists_match_the_wire_names_offered() {
        // The Swift side mirrors the Tier 2/3 names (it classifies a server's offer to
        // pick the failure's next step). Fail when either side changes alone.
        let swift = include_str!("../../../Sources/SemicolynKit/Connect/AlgorithmTiers.swift");
        let block = swift
            .split("// BEGIN TIERS")
            .nth(1)
            .and_then(|r| r.split("// END TIERS").next())
            .expect("TIERS markers");
        let mut in_swift: Vec<&str> = block.split('"').skip(1).step_by(2).collect();
        in_swift.sort_unstable();
        let mut in_rust: Vec<&str> = [T2_KEX, T2_CIPHER, T3_KEX, T3_MAC, T3_KEY].concat();
        in_rust.sort_unstable();
        assert_eq!(in_swift, in_rust);
        // And per kind: each Swift entry sits in the matching tier/kind group.
        assert!(block.contains("tier3: [AlgorithmKind: [String]]"));
        for name in [T3_KEX, T3_MAC, T3_KEY].concat() {
            let tier3 = block.split("tier3:").nth(1).unwrap();
            assert!(tier3.contains(name), "{name} must be in Swift tier3");
        }
        let tier2 = block.split("tier3:").next().unwrap();
        for name in [T2_KEX, T2_CIPHER].concat() {
            assert!(tier2.contains(name), "{name} must be in Swift tier2");
        }
    }
}
