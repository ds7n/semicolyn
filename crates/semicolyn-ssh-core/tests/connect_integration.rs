// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
use semicolyn_ssh_core::connection::{
    connect_core, ConnectError, HostKeyInfo, HostKeyVerifier, KeepaliveConfig,
};
use std::sync::{Arc, Mutex};

/// Records what the delegate was shown, and returns a fixed decision.
struct RecordingVerifier {
    trust: bool,
    seen: Mutex<Option<HostKeyInfo>>,
}
#[async_trait::async_trait]
impl HostKeyVerifier for RecordingVerifier {
    async fn verify(&self, info: HostKeyInfo) -> bool {
        *self.seen.lock().unwrap() = Some(info);
        self.trust
    }
}

fn sshd_addr() -> Option<String> {
    std::env::var("SEMICOLYN_TEST_SSHD").ok()
}

#[tokio::test]
async fn connect_presents_well_formed_host_key_then_trusts() {
    let Some(addr) = sshd_addr() else {
        eprintln!("skipping: set SEMICOLYN_TEST_SSHD (run via docker compose)");
        return;
    };
    let v = Arc::new(RecordingVerifier {
        trust: true,
        seen: Mutex::new(None),
    });
    let conn = connect_core(addr, false, false, KeepaliveConfig::default(), v.clone()).await;
    assert!(conn.is_ok(), "trusted connection should succeed: {conn:?}");

    let seen = v
        .seen
        .lock()
        .unwrap()
        .clone()
        .expect("verifier was consulted");
    assert!(
        seen.fingerprint.starts_with("SHA256:"),
        "got {}",
        seen.fingerprint
    );
    assert!(!seen.key_type.is_empty());
}

// Security audit L2: the connection reports the IP its socket actually reached,
// so Mosh can use it instead of resolving the name again.
#[tokio::test]
async fn connect_records_the_peer_ip_it_reached() {
    use std::net::ToSocketAddrs;
    let Some(addr) = sshd_addr() else {
        eprintln!("skipping: set SEMICOLYN_TEST_SSHD");
        return;
    };
    let resolved: Vec<String> = addr
        .to_socket_addrs()
        .expect("fixture resolves")
        .map(|a| a.ip().to_string())
        .collect();
    let v = Arc::new(RecordingVerifier {
        trust: true,
        seen: Mutex::new(None),
    });
    let conn = connect_core(addr, false, false, KeepaliveConfig::default(), v)
        .await
        .expect("trusted connection");
    let ip = conn
        .peer_ip()
        .expect("direct connection records its peer IP");
    assert!(resolved.contains(&ip), "peer {ip} not among {resolved:?}");
    assert!(
        ip.parse::<std::net::IpAddr>().is_ok(),
        "peer IP must be numeric, got {ip}"
    );
}

#[tokio::test]
async fn connect_aborts_when_delegate_rejects() {
    let Some(addr) = sshd_addr() else {
        eprintln!("skipping: set SEMICOLYN_TEST_SSHD");
        return;
    };
    let v = Arc::new(RecordingVerifier {
        trust: false,
        seen: Mutex::new(None),
    });
    let err = connect_core(addr, false, false, KeepaliveConfig::default(), v)
        .await
        .unwrap_err();
    assert!(matches!(err, ConnectError::HostKeyRejected), "got {err:?}");
}

#[tokio::test]
async fn tier3_algorithms_are_detected_when_negotiated() {
    let Some(addr) = std::env::var("SEMICOLYN_TEST_SSHD_LEGACY").ok() else {
        eprintln!("skipping: set SEMICOLYN_TEST_SSHD_LEGACY");
        return;
    };
    // allow_deprecated so build_preferred offers the Tier-3 algorithms the
    // legacy server requires; without it, negotiation would fail outright.
    let v = Arc::new(RecordingVerifier {
        trust: true,
        seen: Mutex::new(None),
    });
    let conn = connect_core(addr, false, true, KeepaliveConfig::default(), v)
        .await
        .expect("legacy connect");

    let flagged = conn.tier3_in_use();
    assert!(flagged.contains(&"ssh-rsa".to_string()), "got {flagged:?}");
    assert!(
        flagged.contains(&"diffie-hellman-group14-sha1".to_string()),
        "got {flagged:?}"
    );
    assert!(
        flagged.contains(&"hmac-sha1".to_string()),
        "got {flagged:?}"
    );
}

/// The legacy fixture offers only Tier-3 algorithms, so neither the default policy nor
/// Tier 2 alone may connect to it, and the failure must read as "no common algorithm":
/// the app maps that text to its "Server needs older algorithms" next step.
#[tokio::test]
async fn legacy_server_needs_tier3_not_just_tier2() {
    let Some(addr) = std::env::var("SEMICOLYN_TEST_SSHD_LEGACY").ok() else {
        eprintln!("skipping: set SEMICOLYN_TEST_SSHD_LEGACY");
        return;
    };
    for (legacy, deprecated) in [(false, false), (true, false)] {
        let v = Arc::new(RecordingVerifier {
            trust: true,
            seen: Mutex::new(None),
        });
        let err = connect_core(
            addr.clone(),
            legacy,
            deprecated,
            KeepaliveConfig::default(),
            v,
        )
        .await
        .unwrap_err();
        match err {
            ConnectError::Transport { message: msg } => assert!(
                msg.to_lowercase().contains("no common"),
                "legacy={legacy}: expected a no-common-algorithm error, got {msg:?}"
            ),
            other => panic!("legacy={legacy}: expected Transport, got {other:?}"),
        }
    }
}

#[tokio::test]
async fn modern_session_flags_no_tier3() {
    let Some(addr) = sshd_addr() else {
        eprintln!("skipping: set SEMICOLYN_TEST_SSHD");
        return;
    };
    let v = Arc::new(RecordingVerifier {
        trust: true,
        seen: Mutex::new(None),
    });
    let conn = connect_core(addr, false, false, KeepaliveConfig::default(), v)
        .await
        .expect("modern connect");
    assert!(conn.tier3_in_use().is_empty());
}
