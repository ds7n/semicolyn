// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
//! `open_exec` (PTY-backed exec channel): the transport for one-shot remote
//! commands (the `tmux -V` probe, the mosh-server bootstrap). These cases prove
//! the channel streams stdout and reports the real exit status. Gated on
//! `SEMICOLYN_TEST_SSHD`.
use semicolyn_ssh_core::connection::{
    connect_core, AuthOutcome, Connection, HostKeyInfo, HostKeyVerifier, KeepaliveConfig,
    ShellExit, ShellOutput,
};
use std::sync::{Arc, Mutex};
use std::time::Duration;

struct TrustAll;
#[async_trait::async_trait]
impl HostKeyVerifier for TrustAll {
    async fn verify(&self, _info: HostKeyInfo) -> bool {
        true
    }
}

#[derive(Default)]
struct Collected {
    out: Vec<u8>,
    exit: Option<ShellExit>,
}

/// Test double: accumulates output and records the close event so tests can
/// assert on observable channel behavior (streamed bytes, exit code).
#[derive(Clone)]
struct Collector(Arc<Mutex<Collected>>);
impl Collector {
    fn new() -> Self {
        Collector(Arc::new(Mutex::new(Collected::default())))
    }
    fn text(&self) -> String {
        String::from_utf8_lossy(&self.0.lock().unwrap().out).into_owned()
    }
    fn exit(&self) -> Option<ShellExit> {
        self.0.lock().unwrap().exit.clone()
    }
}
impl ShellOutput for Collector {
    fn on_output(&self, data: Vec<u8>) {
        self.0.lock().unwrap().out.extend_from_slice(&data);
    }
    fn on_closed(&self, exit: ShellExit) {
        self.0.lock().unwrap().exit = Some(exit);
    }
}

fn sshd_addr() -> Option<String> {
    std::env::var("SEMICOLYN_TEST_SSHD").ok()
}

/// Poll `pred` up to ~5s. Returns its final value so a real timeout fails the
/// test rather than hanging.
async fn wait_until(mut pred: impl FnMut() -> bool) -> bool {
    for _ in 0..100 {
        if pred() {
            return true;
        }
        tokio::time::sleep(Duration::from_millis(50)).await;
    }
    pred()
}

async fn connect_and_auth(addr: String) -> Connection {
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
    conn
}

#[tokio::test]
async fn exec_streams_command_stdout() {
    let Some(addr) = sshd_addr() else {
        eprintln!("skipping: set SEMICOLYN_TEST_SSHD");
        return;
    };
    let conn = connect_and_auth(addr).await;
    let col = Collector::new();
    // No close(): `printf` self-exits, so the channel closes on its own.
    let _session = conn
        .open_exec(
            "printf semicolyn-exec-marker".into(),
            "xterm".into(),
            80,
            24,
            Arc::new(col.clone()),
        )
        .await
        .expect("open exec");
    let saw = wait_until(|| col.text().contains("semicolyn-exec-marker")).await;
    assert!(
        saw,
        "expected exec stdout to contain marker, got: {:?}",
        col.text()
    );
}

#[tokio::test]
async fn exec_clean_exit_reports_status_zero() {
    let Some(addr) = sshd_addr() else {
        eprintln!("skipping: set SEMICOLYN_TEST_SSHD");
        return;
    };
    let conn = connect_and_auth(addr).await;
    let col = Collector::new();
    let _session = conn
        .open_exec(
            "sh -c 'exit 0'".into(),
            "xterm".into(),
            80,
            24,
            Arc::new(col.clone()),
        )
        .await
        .expect("open exec");
    let closed = wait_until(|| col.exit().is_some()).await;
    assert!(closed, "exec did not report closure");
    let exit = col.exit().unwrap();
    assert_eq!(exit.exit_status, Some(0));
    assert_eq!(exit.signal, None);
    assert_eq!(exit.error, None);
}

#[tokio::test]
async fn exec_nonzero_exit_reports_real_code() {
    let Some(addr) = sshd_addr() else {
        eprintln!("skipping: set SEMICOLYN_TEST_SSHD");
        return;
    };
    let conn = connect_and_auth(addr).await;
    let col = Collector::new();
    let _session = conn
        .open_exec(
            "sh -c 'exit 7'".into(),
            "xterm".into(),
            80,
            24,
            Arc::new(col.clone()),
        )
        .await
        .expect("open exec");
    let closed = wait_until(|| col.exit().is_some()).await;
    assert!(closed, "exec did not report closure");
    // Proves we surface the server's real exit code, not a hardcoded constant.
    assert_eq!(col.exit().unwrap().exit_status, Some(7));
}

// ---- open_exec_raw (no PTY): the transport for `tmux -C` control mode ----

#[tokio::test]
async fn raw_exec_keeps_bare_lf_line_endings() {
    let Some(addr) = sshd_addr() else {
        eprintln!("skipping: set SEMICOLYN_TEST_SSHD");
        return;
    };
    let conn = connect_and_auth(addr).await;
    let col = Collector::new();
    let _session = conn
        .open_exec_raw("printf 'a\\nb\\n'".into(), Arc::new(col.clone()))
        .await
        .expect("open raw exec");
    assert!(
        wait_until(|| col.exit().is_some()).await,
        "raw exec did not close"
    );
    // A PTY would rewrite these as "a\r\nb\r\n"; raw exec must pass bytes through.
    assert_eq!(col.text(), "a\nb\n");
}

#[tokio::test]
async fn raw_exec_discards_stderr() {
    let Some(addr) = sshd_addr() else {
        eprintln!("skipping: set SEMICOLYN_TEST_SSHD");
        return;
    };
    let conn = connect_and_auth(addr).await;
    let col = Collector::new();
    let _session = conn
        .open_exec_raw(
            "sh -c 'echo out; echo err 1>&2; exit 3'".into(),
            Arc::new(col.clone()),
        )
        .await
        .expect("open raw exec");
    assert!(
        wait_until(|| col.exit().is_some()).await,
        "raw exec did not close"
    );
    assert_eq!(col.text(), "out\n");
    assert_eq!(col.exit().unwrap().exit_status, Some(3));
}

/// The discarded stderr is still reported, apart from stdout, as the close's tail (the
/// control channel logs why `tmux -C attach` exited); a PTY exec reports none.
#[tokio::test]
async fn raw_exec_reports_stderr_tail_on_close_not_in_stdout() {
    let Some(addr) = sshd_addr() else {
        eprintln!("skipping: set SEMICOLYN_TEST_SSHD");
        return;
    };
    let conn = connect_and_auth(addr).await;
    let col = Collector::new();
    let _session = conn
        .open_exec_raw(
            "sh -c 'echo out; echo usage: attach-session 1>&2; exit 1'".into(),
            Arc::new(col.clone()),
        )
        .await
        .expect("open raw exec");
    assert!(
        wait_until(|| col.exit().is_some()).await,
        "raw exec did not close"
    );
    assert_eq!(col.text(), "out\n");
    let exit = col.exit().unwrap();
    assert_eq!(exit.stderr_tail.as_deref(), Some("usage: attach-session\n"));
    assert_eq!(exit.exit_status, Some(1));

    let pty = Collector::new();
    let _pty_session = conn
        .open_exec(
            "sh -c 'echo err 1>&2'".into(),
            "xterm".into(),
            80,
            24,
            Arc::new(pty.clone()),
        )
        .await
        .expect("open exec");
    assert!(
        wait_until(|| pty.exit().is_some()).await,
        "exec did not close"
    );
    assert_eq!(pty.exit().unwrap().stderr_tail, None);
}

#[tokio::test]
async fn raw_exec_stdin_round_trips_without_echo() {
    let Some(addr) = sshd_addr() else {
        eprintln!("skipping: set SEMICOLYN_TEST_SSHD");
        return;
    };
    let conn = connect_and_auth(addr).await;
    let col = Collector::new();
    let session = conn
        .open_exec_raw("head -n 1".into(), Arc::new(col.clone()))
        .await
        .expect("open raw exec");
    session.write(b"hello\n".to_vec()).await.expect("write");
    assert!(
        wait_until(|| col.exit().is_some()).await,
        "raw exec did not close"
    );
    // A PTY would echo the input and add CR ("hello\r\nhello\r\n").
    assert_eq!(col.text(), "hello\n");
    assert_eq!(col.exit().unwrap().exit_status, Some(0));
}
