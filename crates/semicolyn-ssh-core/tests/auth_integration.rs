// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
use semicolyn_ssh_core::connection::{
    connect_core, AuthOutcome, ConnectError, HostKeyInfo, HostKeyVerifier, KeepaliveConfig,
    KeyboardInteractiveRequest, KeyboardInteractiveResponder,
};
use std::sync::{Arc, Mutex};

struct TrustAll;
#[async_trait::async_trait]
impl HostKeyVerifier for TrustAll {
    async fn verify(&self, _info: HostKeyInfo) -> bool {
        true
    }
}

fn sshd_addr() -> Option<String> {
    std::env::var("SEMICOLYN_TEST_SSHD").ok()
}

#[tokio::test]
async fn password_auth_succeeds_with_correct_credentials() {
    let Some(addr) = sshd_addr() else {
        eprintln!("skipping: set SEMICOLYN_TEST_SSHD");
        return;
    };
    let conn = connect_core(
        addr,
        false,
        false,
        KeepaliveConfig::default(),
        Arc::new(TrustAll),
    )
    .await
    .expect("connect");
    let outcome = conn
        .authenticate_password("tester".into(), "testpass".into())
        .await
        .expect("auth call");
    assert_eq!(outcome, AuthOutcome::Success);
}

#[tokio::test]
async fn password_auth_fails_with_wrong_password() {
    let Some(addr) = sshd_addr() else {
        eprintln!("skipping: set SEMICOLYN_TEST_SSHD");
        return;
    };
    let conn = connect_core(
        addr,
        false,
        false,
        KeepaliveConfig::default(),
        Arc::new(TrustAll),
    )
    .await
    .expect("connect");
    let outcome = conn
        .authenticate_password("tester".into(), "wrong".into())
        .await
        .expect("auth call");
    assert_eq!(outcome, AuthOutcome::Failure);
}

#[tokio::test]
async fn publickey_auth_succeeds_with_authorized_key() {
    let Some(addr) = sshd_addr() else {
        eprintln!("skipping: set SEMICOLYN_TEST_SSHD");
        return;
    };
    let key = match std::fs::read_to_string("/testkeys/id_ed25519") {
        Ok(k) => k,
        Err(_) => {
            eprintln!("skipping: /testkeys/id_ed25519 not mounted");
            return;
        }
    };
    let conn = connect_core(
        addr,
        false,
        false,
        KeepaliveConfig::default(),
        Arc::new(TrustAll),
    )
    .await
    .expect("connect");
    let outcome = conn
        .authenticate_publickey("tester".into(), key)
        .await
        .expect("auth call");
    assert_eq!(outcome, AuthOutcome::Success);
}

#[tokio::test]
async fn keyboard_interactive_auth_succeeds_with_password_response() {
    let Some(addr) = sshd_addr() else {
        eprintln!("skipping: set SEMICOLYN_TEST_SSHD");
        return;
    };
    let conn = connect_core(
        addr,
        false,
        false,
        KeepaliveConfig::default(),
        Arc::new(TrustAll),
    )
    .await
    .expect("connect");
    // PAM keyboard-interactive presents a single password prompt.
    let outcome = conn
        .authenticate_keyboard_interactive("tester".into(), vec!["testpass".into()])
        .await
        .expect("auth call");
    assert_eq!(outcome, AuthOutcome::Success);
}

#[tokio::test]
async fn keyboard_interactive_auth_fails_with_wrong_response() {
    let Some(addr) = sshd_addr() else {
        eprintln!("skipping: set SEMICOLYN_TEST_SSHD");
        return;
    };
    let conn = connect_core(
        addr,
        false,
        false,
        KeepaliveConfig::default(),
        Arc::new(TrustAll),
    )
    .await
    .expect("connect");
    let outcome = conn
        .authenticate_keyboard_interactive("tester".into(), vec!["wrong".into()])
        .await
        .expect("auth call");
    assert_eq!(outcome, AuthOutcome::Failure);
}

#[tokio::test]
async fn publickey_auth_fails_with_unauthorized_key() {
    // Adversarial "wrong key / credential" vector for the publickey path: a
    // well-formed key that is NOT in the fixture's authorized_keys must be
    // REJECTED (distinct from the malformed-key case below, which is a typed
    // parse error). Guards against a mapping that returns Success for any
    // parseable key.
    let Some(addr) = sshd_addr() else {
        eprintln!("skipping: set SEMICOLYN_TEST_SSHD");
        return;
    };
    // A freshly minted key is valid OpenSSH but was never added to the fixture.
    let unauthorized = semicolyn_ssh_core::keys::mint_ed25519_identity()
        .expect("mint")
        .private_key_openssh;
    let conn = connect_core(
        addr,
        false,
        false,
        KeepaliveConfig::default(),
        Arc::new(TrustAll),
    )
    .await
    .expect("connect");
    let outcome = conn
        .authenticate_publickey("tester".into(), unauthorized)
        .await
        .expect("auth call completes (a rejected key is a normal Failure, not an error)");
    assert_eq!(outcome, AuthOutcome::Failure);
}

#[tokio::test]
async fn publickey_auth_with_malformed_key_is_a_typed_error_not_a_panic() {
    // Adversarial "malformed input" vector: garbage in the private-key slot must
    // surface as a typed ConnectError::Transport ("invalid private key: …"), not
    // a panic across the FFI (an .unwrap() here would abort the app).
    let Some(addr) = sshd_addr() else {
        eprintln!("skipping: set SEMICOLYN_TEST_SSHD");
        return;
    };
    let conn = connect_core(
        addr,
        false,
        false,
        KeepaliveConfig::default(),
        Arc::new(TrustAll),
    )
    .await
    .expect("connect");
    let err = conn
        .authenticate_publickey("tester".into(), "-----BEGIN nonsense-----".into())
        .await
        .expect_err("a malformed key must be a typed error");
    match err {
        ConnectError::Transport { message } => {
            assert!(
                message.starts_with("invalid private key"),
                "unexpected transport message: {message}"
            );
        }
        other => panic!("expected Transport(invalid private key), got {other:?}"),
    }
}

#[tokio::test]
async fn empty_password_auth_is_a_clean_failure() {
    // Empty/boundary auth vector: a zero-length password must be handled as a
    // normal Failure (server rejects it), never a panic or a hang.
    let Some(addr) = sshd_addr() else {
        eprintln!("skipping: set SEMICOLYN_TEST_SSHD");
        return;
    };
    let conn = connect_core(
        addr,
        false,
        false,
        KeepaliveConfig::default(),
        Arc::new(TrustAll),
    )
    .await
    .expect("connect");
    let outcome = conn
        .authenticate_password("tester".into(), String::new())
        .await
        .expect("auth call completes");
    assert_eq!(outcome, AuthOutcome::Failure);
}

#[tokio::test]
async fn keyboard_interactive_with_no_responses_is_a_clean_failure() {
    // Empty/boundary auth for keyboard-interactive: with an empty `responses`
    // vec, the server's (non-empty) password prompt cannot be answered. This must
    // return a typed AuthOutcome::Failure, NOT send a short/blank reply that
    // trips the SSH reply-count mismatch and drops the transport, and NOT hang.
    // (Regression guard for the fail-fast-on-exhaustion fix.)
    let Some(addr) = sshd_addr() else {
        eprintln!("skipping: set SEMICOLYN_TEST_SSHD");
        return;
    };
    let conn = connect_core(
        addr,
        false,
        false,
        KeepaliveConfig::default(),
        Arc::new(TrustAll),
    )
    .await
    .expect("connect");
    let outcome = conn
        .authenticate_keyboard_interactive("tester".into(), vec![])
        .await
        .expect("auth call completes (exhausted responses → typed Failure, not a transport drop)");
    assert_eq!(outcome, AuthOutcome::Failure);
}

// silence unused import warning until Task 2 uses Mutex
#[allow(dead_code)]
fn _uses_mutex() -> Mutex<()> {
    Mutex::new(())
}

/// Records every round it is asked and answers from a fixed script (None = cancel).
struct ScriptedResponder {
    answers: Option<Vec<String>>,
    seen: Mutex<Vec<KeyboardInteractiveRequest>>,
}

#[async_trait::async_trait]
impl KeyboardInteractiveResponder for ScriptedResponder {
    async fn respond(&self, request: KeyboardInteractiveRequest) -> Option<Vec<String>> {
        self.seen.lock().unwrap().push(request);
        self.answers.clone()
    }
}

async fn kbd_connect(addr: String) -> Arc<semicolyn_ssh_core::connection::Connection> {
    Arc::new(
        connect_core(
            addr,
            false,
            false,
            KeepaliveConfig::default(),
            Arc::new(TrustAll),
        )
        .await
        .expect("connect"),
    )
}

#[tokio::test]
async fn interactive_keyboard_auth_shows_the_prompt_and_succeeds_with_the_answer() {
    let Some(addr) = sshd_addr() else {
        eprintln!("skipping: set SEMICOLYN_TEST_SSHD");
        return;
    };
    let conn = kbd_connect(addr).await;
    let responder = Arc::new(ScriptedResponder {
        answers: Some(vec!["testpass".into()]),
        seen: Mutex::new(Vec::new()),
    });
    let outcome = conn
        .authenticate_keyboard_interactive_with("tester".into(), responder.clone())
        .await
        .expect("auth call");
    assert_eq!(outcome, AuthOutcome::Success);
    let seen = responder.seen.lock().unwrap();
    assert_eq!(seen.len(), 1, "PAM asks one round for a password");
    assert_eq!(seen[0].prompts.len(), 1);
    assert!(
        seen[0].prompts[0]
            .prompt
            .to_lowercase()
            .contains("password"),
        "prompt text should reach the responder, got {:?}",
        seen[0].prompts[0].prompt
    );
    assert!(!seen[0].prompts[0].echo, "a password prompt must not echo");
}

#[tokio::test]
async fn interactive_keyboard_auth_fails_with_a_wrong_answer() {
    let Some(addr) = sshd_addr() else {
        eprintln!("skipping: set SEMICOLYN_TEST_SSHD");
        return;
    };
    let conn = kbd_connect(addr).await;
    let responder = Arc::new(ScriptedResponder {
        answers: Some(vec!["wrong".into()]),
        seen: Mutex::new(Vec::new()),
    });
    let outcome = conn
        .authenticate_keyboard_interactive_with("tester".into(), responder)
        .await
        .expect("auth call");
    assert_eq!(outcome, AuthOutcome::Failure);
}

#[tokio::test]
async fn interactive_keyboard_auth_cancel_is_cancelled_not_rejected() {
    let Some(addr) = sshd_addr() else {
        eprintln!("skipping: set SEMICOLYN_TEST_SSHD");
        return;
    };
    let conn = kbd_connect(addr).await;
    let responder = Arc::new(ScriptedResponder {
        answers: None,
        seen: Mutex::new(Vec::new()),
    });
    let outcome = conn
        .authenticate_keyboard_interactive_with("tester".into(), responder.clone())
        .await
        .expect("auth call");
    assert_eq!(outcome, AuthOutcome::Cancelled);
    assert_eq!(responder.seen.lock().unwrap().len(), 1);
}

#[tokio::test]
async fn interactive_keyboard_auth_with_too_few_answers_does_not_drop_the_connection() {
    let Some(addr) = sshd_addr() else {
        eprintln!("skipping: set SEMICOLYN_TEST_SSHD");
        return;
    };
    let conn = kbd_connect(addr).await;
    // Zero answers for a one-prompt round: padded to one empty answer, which the
    // server rejects as a normal failure rather than a protocol error.
    let responder = Arc::new(ScriptedResponder {
        answers: Some(vec![]),
        seen: Mutex::new(Vec::new()),
    });
    let outcome = conn
        .authenticate_keyboard_interactive_with("tester".into(), responder)
        .await
        .expect("a short answer list is padded, not a transport error");
    assert_eq!(outcome, AuthOutcome::Failure);
}

#[tokio::test]
async fn remaining_methods_are_empty_before_auth_listed_after_failure_and_cleared_on_success() {
    let Some(addr) = sshd_addr() else {
        eprintln!("skipping: set SEMICOLYN_TEST_SSHD");
        return;
    };
    let conn = kbd_connect(addr).await;
    assert!(conn.remaining_auth_methods().is_empty());
    let outcome = conn
        .authenticate_password("tester".into(), "wrong".into())
        .await
        .expect("auth call");
    assert_eq!(outcome, AuthOutcome::Failure);
    let methods = conn.remaining_auth_methods();
    assert!(methods.contains(&"password".to_string()), "{methods:?}");
    assert!(
        methods.contains(&"keyboard-interactive".to_string()),
        "{methods:?}"
    );
    let outcome = conn
        .authenticate_password("tester".into(), "testpass".into())
        .await
        .expect("auth call");
    assert_eq!(outcome, AuthOutcome::Success);
    assert!(conn.remaining_auth_methods().is_empty());
}
