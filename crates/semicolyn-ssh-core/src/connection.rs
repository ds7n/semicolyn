// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only

//! SSH connection: TCP + transport handshake using the Phase-1a allowlist,
//! host-key trust via an injected delegate, and Tier-3 negotiated-algorithm
//! detection, per the host-key-trust and SSH-algorithms specs.

/// What the host-key trust delegate is shown when deciding whether to trust a
/// server's offered host key. Mirrors the first-trust modal's content.
#[derive(uniffi::Record, Clone, Debug)]
pub struct HostKeyInfo {
    /// The host's human label (for the modal title).
    pub host_label: String,
    /// The offered host-key algorithm, e.g. "ssh-ed25519".
    pub key_type: String,
    /// SHA256 fingerprint, formatted "SHA256:<base64>".
    pub fingerprint: String,
}

/// The host-key trust delegate. Swift implements this (shows the first-trust /
/// mismatch modal, consults the iCloud-Keychain known_hosts); Linux tests use a
/// Rust double. Returns true to trust the offered key and proceed.
#[uniffi::export(with_foreign)]
#[async_trait::async_trait]
pub trait HostKeyVerifier: Send + Sync {
    async fn verify(&self, info: HostKeyInfo) -> bool;
}

/// Errors surfaced from a connection attempt.
#[derive(uniffi::Error, thiserror::Error, Debug)]
pub enum ConnectError {
    #[error("host key rejected by the trust delegate")]
    HostKeyRejected,
    #[error("transport error: {message}")]
    Transport { message: String },
    /// The supplied certificate is unusable on the client side: malformed,
    /// not matching the private key, or outside its validity window. Never a
    /// silent fallback to bare-key auth.
    #[error("certificate invalid: {message}")]
    CertificateInvalid { message: String },
    /// The initial SSH handshake did not complete within the connect deadline,
    /// e.g. a host that accepts the TCP connection but never sends its banner.
    /// Distinct from `Transport` so the caller can report "couldn't reach host"
    /// rather than a raw protocol error, and distinct from the post-handshake
    /// keepalive/inactivity teardown (which surfaces as a normal session close).
    #[error("connection timed out")]
    Timeout,
    /// An outdated (Tier 3) algorithm was about to be used that the user has not
    /// accepted: a rekey introduced it mid-session, or a SHA-1 RSA signature was
    /// needed to sign in. Nothing was sent with it.
    #[error("outdated algorithm {algorithm} not accepted")]
    Tier3NotAccepted { algorithm: String },
}

impl From<russh::Error> for ConnectError {
    fn from(e: russh::Error) -> Self {
        ConnectError::Transport {
            message: e.to_string(),
        }
    }
}

/// The result of an authentication attempt. A failed auth is a normal outcome,
/// not a `ConnectError`, the caller decides what to do (retry, try another
/// method, surface the connect-failed banner).
#[derive(uniffi::Enum, Debug, PartialEq, Eq)]
pub enum AuthOutcome {
    /// Authentication fully succeeded; the session is usable.
    Success,
    /// The method was accepted but the server requires another method too
    /// (multi-factor). Caller should authenticate again with a further method.
    PartialSuccess,
    /// Authentication failed.
    Failure,
    /// The user dismissed the keyboard-interactive prompts. Not a rejection: the
    /// server was never given an answer it could refuse.
    Cancelled,
    /// The connection dropped while the keyboard-interactive prompts waited for
    /// the user (the server ended the sign-in).
    Disconnected,
}

/// Wire names ("password", "keyboard-interactive", ...) of the methods a server
/// said could still continue after a failed or partial attempt.
fn method_names(methods: &russh::MethodSet) -> Vec<String> {
    methods.iter().map(String::from).collect()
}

fn outcome(result: russh::client::AuthResult) -> AuthOutcome {
    match result {
        russh::client::AuthResult::Success => AuthOutcome::Success,
        russh::client::AuthResult::Failure {
            partial_success: true,
            ..
        } => AuthOutcome::PartialSuccess,
        russh::client::AuthResult::Failure { .. } => AuthOutcome::Failure,
    }
}

/// One prompt of a keyboard-interactive round.
#[derive(uniffi::Record, Clone, Debug, PartialEq, Eq)]
pub struct KeyboardInteractivePrompt {
    /// The text the server asks (for example "Password: " or "Verification code: ").
    pub prompt: String,
    /// Whether the answer may be shown as typed (false for secrets).
    pub echo: bool,
}

/// One keyboard-interactive round as the server sent it.
#[derive(uniffi::Record, Clone, Debug, PartialEq, Eq)]
pub struct KeyboardInteractiveRequest {
    /// The server's title for the round (often empty).
    pub name: String,
    /// The server's instructions for the round (often empty).
    pub instructions: String,
    /// The prompts to answer, in order. Never empty when the responder is asked.
    pub prompts: Vec<KeyboardInteractivePrompt>,
}

/// Answers keyboard-interactive rounds. Swift implements it (shows a form and
/// waits for the user); Rust tests use a double. Return one answer per prompt,
/// or `None` when the user cancels. The answers are secrets: never log them.
#[uniffi::export(with_foreign)]
#[async_trait::async_trait]
pub trait KeyboardInteractiveResponder: Send + Sync {
    async fn respond(&self, request: KeyboardInteractiveRequest) -> Option<Vec<String>>;
}

/// Makes `answers` exactly `count` long (truncating extras, padding with empty
/// strings). SSH drops the connection when the reply count differs from the
/// prompt count, so a misbehaving responder must never cause a mismatch.
pub(crate) fn fit_answers(mut answers: Vec<String>, count: usize) -> Vec<String> {
    answers.resize(count, String::new());
    answers
}

/// Sink for shell output and lifecycle. Swift implements it (forwarding into an
/// AsyncStream); Linux tests use a Rust double. Methods are synchronous and MUST
/// be fast/non-blocking, they run on the pump task.
#[uniffi::export(with_foreign)]
pub trait ShellOutput: Send + Sync {
    /// A chunk of merged stdout+stderr from the PTY. May be called many times.
    fn on_output(&self, data: Vec<u8>);
    /// The session ended. Fired exactly once; no callbacks follow.
    fn on_closed(&self, exit: ShellExit);
}

/// How a shell session ended. On a clean teardown at most one of
/// `exit_status` / `signal` is set; `error` is set instead on transport failure.
#[derive(uniffi::Record, Debug, Clone, PartialEq, Eq, Default)]
pub struct ShellExit {
    /// Clean exit code, from the server's `exit-status`.
    pub exit_status: Option<u32>,
    /// Signal name, when the remote process was killed by a signal.
    pub signal: Option<String>,
    /// Transport/protocol error message, when the channel failed.
    pub error: Option<String>,
    /// The last `STDERR_TAIL_BYTES` bytes the remote command wrote to stderr (lossy
    /// UTF-8), for a raw exec only (`Connection::open_exec_raw`); `None` when it wrote
    /// none, and always `None` for PTY channels, whose output already carries stderr.
    /// Kept apart from `on_output` so a line protocol on stdout is never corrupted; for
    /// the close log (e.g. why `tmux -C attach` exited). Server text: untrusted.
    pub stderr_tail: Option<String>,
}

/// How many trailing stderr bytes a raw exec keeps for `ShellExit::stderr_tail`.
pub const STDERR_TAIL_BYTES: usize = 2048;

/// `ShellExit::error` when the server refused a raw exec's command request.
pub const EXEC_REFUSED: &str = "exec request refused by the server";

/// The most keyboard-interactive rounds one attempt may run.
const KEYBOARD_INTERACTIVE_MAX_ROUNDS: usize = 10;

/// One server reply during a keyboard-interactive exchange.
pub(crate) enum KbdReply {
    Success,
    Failure {
        partial: bool,
        methods: Vec<String>,
    },
    /// A round of prompts (possibly none: an informational banner).
    Info(KeyboardInteractiveRequest),
}

fn kbd_reply(reply: russh::client::KeyboardInteractiveAuthResponse) -> KbdReply {
    use russh::client::KeyboardInteractiveAuthResponse as Kir;
    match reply {
        Kir::Success => KbdReply::Success,
        Kir::Failure {
            partial_success,
            remaining_methods,
        } => KbdReply::Failure {
            partial: partial_success,
            methods: method_names(&remaining_methods),
        },
        Kir::InfoRequest {
            name,
            instructions,
            prompts,
        } => KbdReply::Info(KeyboardInteractiveRequest {
            name,
            instructions,
            prompts: prompts
                .into_iter()
                .map(|p| KeyboardInteractivePrompt {
                    prompt: p.prompt,
                    echo: p.echo,
                })
                .collect(),
        }),
    }
}

/// The transport side of a keyboard-interactive exchange, so the round logic in
/// [`drive_keyboard_interactive`] can be tested without a server.
pub(crate) trait KbdSession {
    /// Sends one round's answers and returns the server's next reply.
    async fn respond(&mut self, answers: Vec<String>) -> Result<KbdReply, ConnectError>;
    /// Resolves once the transport is gone.
    async fn closed(&self);
}

struct RusshKbd<'a> {
    handle: &'a mut client::Handle<ClientHandler>,
}

impl KbdSession for RusshKbd<'_> {
    async fn respond(&mut self, answers: Vec<String>) -> Result<KbdReply, ConnectError> {
        Ok(kbd_reply(
            self.handle
                .authenticate_keyboard_interactive_respond(answers)
                .await?,
        ))
    }

    async fn closed(&self) {
        while !self.handle.is_closed() {
            tokio::time::sleep(std::time::Duration::from_millis(500)).await;
        }
    }
}

/// Runs a keyboard-interactive exchange from the server's `first` reply. Returns the
/// outcome and the methods the server listed afterwards (empty on success, cancel,
/// disconnect or the round bound).
pub(crate) async fn drive_keyboard_interactive<S: KbdSession>(
    session: &mut S,
    first: KbdReply,
    responder: &dyn KeyboardInteractiveResponder,
    max_rounds: usize,
) -> Result<(AuthOutcome, Vec<String>), ConnectError> {
    let mut reply = first;
    let mut rounds = 0;
    loop {
        match reply {
            KbdReply::Success => return Ok((AuthOutcome::Success, Vec::new())),
            KbdReply::Failure { partial, methods } => {
                let outcome = if partial {
                    AuthOutcome::PartialSuccess
                } else {
                    AuthOutcome::Failure
                };
                return Ok((outcome, methods));
            }
            KbdReply::Info(request) => {
                // Every reply is examined above; only a further round past the
                // bound is refused.
                if rounds >= max_rounds {
                    return Ok((AuthOutcome::Failure, Vec::new()));
                }
                rounds += 1;
                let count = request.prompts.len();
                let answers = if count == 0 {
                    Vec::new()
                } else {
                    tokio::select! {
                        answered = responder.respond(request) => match answered {
                            Some(answers) => fit_answers(answers, count),
                            None => return Ok((AuthOutcome::Cancelled, Vec::new())),
                        },
                        () = session.closed() => {
                            return Ok((AuthOutcome::Disconnected, Vec::new()));
                        }
                    }
                };
                reply = session.respond(answers).await?;
            }
        }
    }
}

/// Commands the `ShellSession` sends to its owning pump task.
enum ShellCommand {
    Write(Vec<u8>),
    Resize(u32, u32),
    Close,
}

/// A live PTY shell channel. Drives one background pump task that owns the russh
/// channel; this handle only sends it commands.
#[derive(uniffi::Object)]
pub struct ShellSession {
    cmd_tx: tokio::sync::mpsc::Sender<ShellCommand>,
}

use russh::client;
use russh::keys::ssh_key::HashAlg;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};

use crate::algorithms::build_preferred;

/// Server-listen-port → device-local target (host, port) for active remote
/// (forwarded-tcpip) forwards. Shared between `Connection` and `ClientHandler`.
pub(crate) type ForwardMap =
    std::sync::Arc<std::sync::Mutex<std::collections::HashMap<u32, (String, u16)>>>;

/// What the handshake negotiated that is Tier 3, and what the user accepted. Shared
/// between the event handler (which records) and the `Connection` (which the app reads
/// and answers through).
pub(crate) struct Tier3State {
    /// Tier-3 wire names negotiated so far.
    names: Mutex<Vec<String>>,
    /// Names the user accepted; `None` until the app says (via `accept_tier3`).
    accepted: Mutex<Option<Vec<String>>>,
    /// Whether the host opted into Tier 3 at all.
    allow_deprecated: bool,
    /// Key exchanges completed (the first is the handshake; later ones are rekeys).
    kex_count: std::sync::atomic::AtomicU32,
}

impl Tier3State {
    fn new(allow_deprecated: bool) -> Self {
        Self {
            names: Mutex::new(Vec::new()),
            accepted: Mutex::new(None),
            allow_deprecated,
            kex_count: std::sync::atomic::AtomicU32::new(0),
        }
    }

    fn flag(&self, name: &str) {
        let mut names = self.names.lock().unwrap();
        if !names.iter().any(|n| n == name) {
            names.push(name.to_string());
        }
    }
}

/// russh client event handler. Trust decisions go to the injected delegate;
/// `kex_done` records negotiated algorithm names for Tier-3 detection (Task 3).
pub(crate) struct ClientHandler {
    host_label: String,
    verifier: Arc<dyn HostKeyVerifier>,
    /// Set when the delegate rejects the key, so `connect_core` can distinguish
    /// "delegate said no" from a generic transport failure.
    rejected: Arc<AtomicBool>,
    tier3_in_use: Arc<Tier3State>,
    forwards: ForwardMap,
    /// Pauses the handshake deadline while the user decides on the host key.
    gate: Arc<PauseGate>,
}

/// What the trust delegate is shown for the host key a server presented, or None
/// for a host certificate. Semicolyn never offers certificate host-key algorithms
/// (`host_key_certificates` is empty), so a certificate here is unexpected and is
/// refused without asking the user: trusting it would pin a key no CA check backs.
pub(crate) fn host_key_info(
    host_label: &str,
    presented: &russh::keys::PublicKeyOrCertificate,
) -> Option<HostKeyInfo> {
    match presented {
        russh::keys::PublicKeyOrCertificate::PublicKey { key, .. } => Some(HostKeyInfo {
            host_label: host_label.to_string(),
            key_type: key.algorithm().as_str().to_string(),
            fingerprint: key.fingerprint(HashAlg::Sha256).to_string(),
        }),
        russh::keys::PublicKeyOrCertificate::Certificate(_) => None,
    }
}

impl client::Handler for ClientHandler {
    type Error = ConnectError;

    async fn check_server_key(
        &mut self,
        server_public_key: &russh::keys::PublicKeyOrCertificate,
    ) -> Result<bool, Self::Error> {
        let Some(info) = host_key_info(&self.host_label, server_public_key) else {
            self.rejected.store(true, Ordering::SeqCst);
            return Ok(false);
        };
        // The user may take a while to compare the fingerprint: that time must not
        // count against the network handshake deadline (see `with_pausable_timeout`).
        let trusted = {
            let _paused = self.gate.pause();
            self.verifier.verify(info).await
        };
        if trusted {
            self.gate.mark_accepted();
        } else {
            self.rejected.store(true, Ordering::SeqCst);
        }
        Ok(trusted)
    }

    async fn server_channel_open_forwarded_tcpip(
        &mut self,
        channel: russh::Channel<russh::client::Msg>,
        _connected_address: &str,
        connected_port: u32,
        _originator_address: &str,
        _originator_port: u32,
        reply: russh::client::ChannelOpenHandle,
        _session: &mut russh::client::Session,
    ) -> Result<(), Self::Error> {
        // Route an inbound (server-initiated) forwarded connection to the
        // device-local target registered for this server listen port. The open is
        // confirmed only once the local target is reachable; an unregistered port
        // or an unreachable target is refused.
        let target = self.forwards.lock().unwrap().get(&connected_port).cloned();
        let Some((host, port)) = target else {
            reply
                .reject(russh::ChannelOpenFailure::AdministrativelyProhibited)
                .await;
            return Ok(());
        };
        tokio::spawn(async move {
            match tokio::net::TcpStream::connect((host.as_str(), port)).await {
                Ok(mut sock) => {
                    reply.accept().await;
                    let mut stream = channel.into_stream();
                    let _ = tokio::io::copy_bidirectional(&mut sock, &mut stream).await;
                }
                Err(_) => reply.reject(russh::ChannelOpenFailure::ConnectFailed).await,
            }
        });
        Ok(())
    }

    async fn kex_done(
        &mut self,
        _shared_secret: Option<&[u8]>,
        names: &russh::Names,
        _session: &mut russh::client::Session,
    ) -> Result<(), Self::Error> {
        // Keep the Tier-3 names for the outdated-cryptography warning. A rekey that
        // brings in one nobody accepted ends the session instead (fail closed).
        let new = crate::algorithms::negotiated_tier3(
            names.kex.as_ref(),
            names.key.as_str(),
            names.client_cipher.as_ref(),
            names.server_cipher.as_ref(),
            names.client_mac.as_ref(),
            names.server_mac.as_ref(),
        );
        let first = self
            .tier3_in_use
            .kex_count
            .fetch_add(1, std::sync::atomic::Ordering::SeqCst)
            == 0;
        let verdict = {
            let flagged = self.tier3_in_use.names.lock().unwrap();
            let accepted = self.tier3_in_use.accepted.lock().unwrap();
            crate::algorithms::kex_verdict(first, accepted.as_deref(), &flagged, &new)
        };
        if let crate::algorithms::KexVerdict::Reject { algorithm } = verdict {
            return Err(ConnectError::Tier3NotAccepted { algorithm });
        }
        for name in &new {
            self.tier3_in_use.flag(name);
        }
        Ok(())
    }
}

/// A live SSH transport connection. Phase 1c+ adds auth and channels; Phase 1b
/// exposes only the Tier-3 warning list.
#[derive(uniffi::Object)]
pub struct Connection {
    handle: std::sync::Arc<tokio::sync::Mutex<client::Handle<ClientHandler>>>,
    tier3_in_use: Arc<Tier3State>,
    forwards: ForwardMap,
    /// Handles of every hop closer to the device, for a connection reached
    /// through one or more jump hosts (`proxyJump`). Their transports carry
    /// ours, so they must stay alive as long as this connection does. Dropping
    /// this connection releases its references; once nothing in the chain
    /// references a hop, that hop's transport closes. Empty for a direct
    /// connection.
    parents: Vec<std::sync::Arc<tokio::sync::Mutex<client::Handle<ClientHandler>>>>,
    /// The IP address the TCP connection reached, for a direct connection.
    /// `None` through a jump host (the device never reached the target itself).
    peer_ip: Option<std::net::IpAddr>,
    /// The methods the server listed after the most recent failed or partial
    /// authentication attempt (empty before any, and after a success).
    auth_methods: Mutex<Vec<String>>,
    /// True when the first connect failed after the user accepted the host key and
    /// this connection is the silent second attempt (see `retry_after_accepted_prompt`).
    retried_after_prompt: bool,
}

impl Connection {
    /// Records the server's remaining methods from `result`, then maps it.
    fn record(&self, result: russh::client::AuthResult) -> AuthOutcome {
        let methods = match &result {
            russh::client::AuthResult::Failure {
                remaining_methods, ..
            } => method_names(remaining_methods),
            russh::client::AuthResult::Success => Vec::new(),
        };
        *self.auth_methods.lock().unwrap() = methods;
        outcome(result)
    }
}

impl std::fmt::Debug for Connection {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("Connection")
            .field("tier3_in_use", &*self.tier3_in_use.names.lock().unwrap())
            .finish_non_exhaustive()
    }
}

#[uniffi::export]
impl Connection {
    /// Wire names of any Tier-3 algorithms negotiated for this session (empty
    /// when the session is fully modern). Drives the outdated-cryptography
    /// warning per ssh-algorithms-design §"Tier 3 warning UX".
    pub fn tier3_in_use(&self) -> Vec<String> {
        self.tier3_in_use.names.lock().unwrap().clone()
    }

    /// Records which Tier-3 algorithm names the user accepted for this connection (the
    /// host's earlier acceptances plus this prompt's). A later rekey or SHA-1 RSA
    /// signature naming anything else is refused.
    pub fn accept_tier3(&self, names: Vec<String>) {
        *self.tier3_in_use.accepted.lock().unwrap() = Some(names);
    }

    /// The numeric IP this connection's TCP socket reached (IPv6 without
    /// brackets), or `None` when connected through a jump host. Mosh uses it so
    /// its UDP session goes to the server SSH verified instead of a fresh DNS
    /// lookup that could answer differently (security audit L2).
    pub fn peer_ip(&self) -> Option<String> {
        self.peer_ip.map(|ip| ip.to_string())
    }

    /// Wire names of the authentication methods the server said could still
    /// succeed after the last failed or partial attempt, e.g. `["password",
    /// "keyboard-interactive"]`. Empty before any attempt and after a success.
    /// Lets the app tell "wrong password" apart from "this server wants a
    /// different method".
    pub fn remaining_auth_methods(&self) -> Vec<String> {
        self.auth_methods.lock().unwrap().clone()
    }

    /// True when this connection came from a silent second attempt: the first one
    /// failed after the user accepted the host key (a long wait at the prompt let
    /// the server or a timer end it). For the app's log.
    pub fn retried_after_host_key_prompt(&self) -> bool {
        self.retried_after_prompt
    }
}

impl Connection {
    /// The signature hash for a key's publickey or certificate auth. For RSA keys,
    /// the strongest server-supported SHA-2 hash; `None` (ignored) for ed25519/ecdsa.
    /// Never SHA-1 unless the host allows Tier 3 and the user accepted it (see
    /// `rsa_auth_hash`); a SHA-1 signature counts as Tier 3 in use.
    async fn rsa_signature_hash(
        &self,
        handle: &mut russh::client::Handle<ClientHandler>,
        key: &russh::keys::PrivateKey,
    ) -> Result<Option<russh::keys::HashAlg>, ConnectError> {
        if !matches!(key.algorithm(), russh::keys::ssh_key::Algorithm::Rsa { .. }) {
            return Ok(None);
        }
        let best = handle.best_supported_rsa_hash().await?;
        let choice = crate::algorithms::rsa_auth_hash(best, self.tier3_in_use.allow_deprecated);
        if choice.sha1 {
            let consented = {
                let accepted = self.tier3_in_use.accepted.lock().unwrap();
                accepted
                    .as_deref()
                    .unwrap_or(&[])
                    .iter()
                    .any(|n| n == "ssh-rsa")
            };
            if !consented {
                return Err(ConnectError::Tier3NotAccepted {
                    algorithm: "ssh-rsa".into(),
                });
            }
            self.tier3_in_use.flag("ssh-rsa");
        }
        Ok(choice.hash)
    }
}

#[uniffi::export(async_runtime = "tokio")]
impl Connection {
    /// Whether signing in with an RSA key would need the Tier-3 SHA-1 signature: the host
    /// allows Tier 3 and the server accepts no SHA-2 RSA signature (or never said). The
    /// app asks before sign-in so the warning can come before anything is signed.
    pub async fn rsa_sha1_signature_needed(&self) -> bool {
        if !self.tier3_in_use.allow_deprecated {
            return false;
        }
        let handle = self.handle.lock().await;
        let best = handle.best_supported_rsa_hash().await.ok().flatten();
        crate::algorithms::rsa_auth_hash(best, true).sha1
    }

    /// Password authentication. Returns the typed outcome; a wrong password is
    /// `Failure`, not an error.
    pub async fn authenticate_password(
        &self,
        user: String,
        password: String,
    ) -> Result<AuthOutcome, ConnectError> {
        let mut handle = self.handle.lock().await;
        Ok(self.record(handle.authenticate_password(user, password).await?))
    }

    /// Public-key authentication from an in-memory OpenSSH private key. (The
    /// Secure-Enclave / Keychain-backed signing path is Phase 2 + macOS.)
    pub async fn authenticate_publickey(
        &self,
        user: String,
        private_key_openssh: String,
    ) -> Result<AuthOutcome, ConnectError> {
        let key =
            russh::keys::PrivateKey::from_openssh(private_key_openssh.as_bytes()).map_err(|e| {
                ConnectError::Transport {
                    message: format!("invalid private key: {e}"),
                }
            })?;
        let mut handle = self.handle.lock().await;
        let hash = self.rsa_signature_hash(&mut handle, &key).await?;
        let key = russh::keys::PrivateKeyWithHashAlg::new(std::sync::Arc::new(key), hash);
        Ok(self.record(handle.authenticate_publickey(user, key).await?))
    }

    /// OpenSSH certificate authentication: present `<cert> + <private key>`.
    /// Performs the three client-side checks from the cert-auth design (parse,
    /// key↔cert pair match, validity window) then lets the server decide CA
    /// trust. An unusable cert is `CertificateInvalid`, never a fallback to
    /// the bare key.
    pub async fn authenticate_openssh_cert(
        &self,
        user: String,
        private_key_openssh: String,
        cert_openssh: String,
    ) -> Result<AuthOutcome, ConnectError> {
        let key =
            russh::keys::PrivateKey::from_openssh(private_key_openssh.as_bytes()).map_err(|e| {
                ConnectError::Transport {
                    message: format!("invalid private key: {e}"),
                }
            })?;
        let cert = cert_openssh
            .parse::<russh::keys::ssh_key::Certificate>()
            .map_err(|e| ConnectError::CertificateInvalid {
                message: format!("malformed certificate: {e}"),
            })?;
        // Pair sanity: the cert must certify this private key.
        if key.public_key().key_data() != cert.public_key() {
            return Err(ConnectError::CertificateInvalid {
                message: "certificate does not match the private key".into(),
            });
        }
        // Validity window: validAfter <= now <= validBefore (unix seconds).
        let now = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .map(|d| d.as_secs())
            .unwrap_or(0);
        if now < cert.valid_after() {
            return Err(ConnectError::CertificateInvalid {
                message: "certificate is not yet valid".into(),
            });
        }
        if now > cert.valid_before() {
            return Err(ConnectError::CertificateInvalid {
                message: "certificate has expired".into(),
            });
        }
        let mut handle = self.handle.lock().await;
        // russh 0.66 takes the hash explicitly: an RSA certificate now signs with SHA-2
        // like a bare RSA key (0.65 always signed `ssh-rsa-cert-v01`, i.e. SHA-1).
        let hash = self.rsa_signature_hash(&mut handle, &key).await?;
        let key = russh::keys::PrivateKeyWithHashAlg::new(std::sync::Arc::new(key), hash);
        Ok(self.record(handle.authenticate_openssh_cert(user, key, cert).await?))
    }

    /// Keyboard-interactive authentication. `responses` answers each server
    /// prompt in order (typically a single password).
    ///
    /// Each `InfoRequest` round is answered with exactly `prompts.len()` replies
    /// so the reply count always matches the prompt count (SSH drops the
    /// connection on a mismatch). Two cases keep that invariant:
    /// - **Zero-prompt round** (e.g. PAM's final confirmation banner): answered
    ///   with an empty batch, never a stray password.
    /// - **Prompts remain but `responses` is exhausted** (the server is
    ///   re-prompting after a wrong password): we have no answer to give, so we
    ///   return a typed `AuthOutcome::Failure` rather than send blank replies
    ///   (which would just burn the server's retry counter) or a short batch
    ///   (which would trip the count mismatch → a transport drop instead of the
    ///   `Failure` the API contract promises).
    ///
    /// The loop is bounded to avoid a misbehaving server spinning forever.
    pub async fn authenticate_keyboard_interactive(
        &self,
        user: String,
        responses: Vec<String>,
    ) -> Result<AuthOutcome, ConnectError> {
        use russh::client::KeyboardInteractiveAuthResponse as Kir;
        let mut handle = self.handle.lock().await;
        let mut reply = handle
            .authenticate_keyboard_interactive_start(user, None)
            .await?;
        let mut sent = 0usize;
        for _ in 0..10 {
            match reply {
                Kir::Success => {
                    self.auth_methods.lock().unwrap().clear();
                    return Ok(AuthOutcome::Success);
                }
                Kir::Failure {
                    partial_success,
                    remaining_methods,
                } => {
                    *self.auth_methods.lock().unwrap() = method_names(&remaining_methods);
                    return Ok(if partial_success {
                        AuthOutcome::PartialSuccess
                    } else {
                        AuthOutcome::Failure
                    });
                }
                Kir::InfoRequest { prompts, .. } => {
                    // Out of answers for a real (non-empty) prompt round → auth
                    // has failed; stop cleanly with a typed Failure. A zero-prompt
                    // round is NOT exhaustion, answer it with an empty batch.
                    if !prompts.is_empty() && sent >= responses.len() {
                        return Ok(AuthOutcome::Failure);
                    }
                    let batch: Vec<String> = responses
                        .iter()
                        .skip(sent)
                        .take(prompts.len())
                        .cloned()
                        .collect();
                    sent += prompts.len();
                    reply = handle
                        .authenticate_keyboard_interactive_respond(batch)
                        .await?;
                }
            }
        }
        Ok(AuthOutcome::Failure)
    }

    /// Interactive keyboard-interactive authentication (PAM, 2FA, and servers
    /// that offer no other method). Each server round is handed to `responder`
    /// and its answers are sent back, for as many rounds as the server asks.
    /// A zero-prompt round (an informational banner) is acknowledged without
    /// asking. Empty answers are sent as given (RFC 4256 allows them).
    ///
    /// Ends with `Cancelled` when the responder returns `None` (the user
    /// dismissed the prompts; not a rejection), `Disconnected` when the connection
    /// drops while waiting for the user, and `Failure` when the server rejects the
    /// answers or keeps asking past [`KEYBOARD_INTERACTIVE_MAX_ROUNDS`] (the reply
    /// to the last round is still examined first).
    pub async fn authenticate_keyboard_interactive_with(
        &self,
        user: String,
        responder: Arc<dyn KeyboardInteractiveResponder>,
    ) -> Result<AuthOutcome, ConnectError> {
        let mut handle = self.handle.lock().await;
        let first = kbd_reply(
            handle
                .authenticate_keyboard_interactive_start(user, None)
                .await?,
        );
        let mut session = RusshKbd {
            handle: &mut handle,
        };
        let (outcome, methods) = drive_keyboard_interactive(
            &mut session,
            first,
            responder.as_ref(),
            KEYBOARD_INTERACTIVE_MAX_ROUNDS,
        )
        .await?;
        *self.auth_methods.lock().unwrap() = methods;
        Ok(outcome)
    }

    /// Open a local (direct-tcpip) port forward: bind `local_host:local_port`
    /// on the device and tunnel each accepted connection to
    /// `remote_host:remote_port` through the SSH session. Pass `local_port` 0
    /// for an OS-assigned port (read it back via `bound_port()`).
    pub async fn open_local_forward(
        &self,
        local_host: String,
        local_port: u16,
        remote_host: String,
        remote_port: u16,
    ) -> Result<std::sync::Arc<crate::forward::LocalForward>, ConnectError> {
        crate::forward::open_local(
            std::sync::Arc::clone(&self.handle),
            local_host,
            local_port,
            remote_host,
            remote_port,
        )
        .await
        .map(std::sync::Arc::new)
    }

    /// Open a remote (forwarded-tcpip) port forward: ask the server to listen on
    /// `remote_bind_host:remote_bind_port` and route each inbound connection
    /// back to the device-local `local_host:local_port` through the SSH session.
    /// Pass `remote_bind_port` 0 for a server-assigned port (read via
    /// `bound_port()`).
    pub async fn open_remote_forward(
        &self,
        remote_bind_host: String,
        remote_bind_port: u16,
        local_host: String,
        local_port: u16,
    ) -> Result<std::sync::Arc<crate::forward::RemoteForward>, ConnectError> {
        crate::forward::open_remote(
            std::sync::Arc::clone(&self.handle),
            self.forwards.clone(),
            remote_bind_host,
            remote_bind_port,
            local_host,
            local_port,
        )
        .await
        .map(std::sync::Arc::new)
    }

    /// Open a dynamic (SOCKS5) forward: run a device-local SOCKS5 proxy on
    /// `local_host:local_port`; each CONNECT opens a direct-tcpip channel to the
    /// requested target. Pass `local_port` 0 for an OS-assigned port.
    pub async fn open_dynamic_forward(
        &self,
        local_host: String,
        local_port: u16,
    ) -> Result<std::sync::Arc<crate::forward::DynamicForward>, ConnectError> {
        crate::forward::open_dynamic(std::sync::Arc::clone(&self.handle), local_host, local_port)
            .await
            .map(std::sync::Arc::new)
    }

    /// Open a PTY-backed login shell. Requests a PTY (`term`/`cols`/`rows`,
    /// pixel dims 0, no extra modes) then a shell, and starts pumping output to
    /// `output`. Returns once the shell starts; output and the close event
    /// arrive asynchronously via the delegate.
    pub async fn open_shell(
        &self,
        term: String,
        cols: u32,
        rows: u32,
        output: Arc<dyn ShellOutput>,
    ) -> Result<Arc<ShellSession>, ConnectError> {
        let channel = {
            let handle = self.handle.lock().await;
            handle.channel_open_session().await?
        };
        channel
            .request_pty(true, &term, cols, rows, 0, 0, &[])
            .await?;
        channel.request_shell(true).await?;
        let (cmd_tx, cmd_rx) = tokio::sync::mpsc::channel(32);
        tokio::spawn(pump(channel, cmd_rx, output));
        Ok(Arc::new(ShellSession { cmd_tx }))
    }

    /// Exec `command` on a PTY-backed session channel and pump its stdio to
    /// `output`. This serves the app's run-a-remote-command needs: the `tmux -V`
    /// version probe and the mosh-server bootstrap.
    ///
    /// A PTY is requested (the channel was first built for a command that needed
    /// a controlling terminal, and the current callers run fine on one).
    /// `cols`/`rows` set the initial PTY size; `ShellSession::resize` (a
    /// `window_change`) works as for a shell. Returns once the channel is open;
    /// output and the close event arrive asynchronously via the delegate.
    pub async fn open_exec(
        &self,
        command: String,
        term: String,
        cols: u32,
        rows: u32,
        output: Arc<dyn ShellOutput>,
    ) -> Result<Arc<ShellSession>, ConnectError> {
        let channel = {
            let handle = self.handle.lock().await;
            handle.channel_open_session().await?
        };
        channel
            .request_pty(true, &term, cols, rows, 0, 0, &[])
            .await?;
        channel.exec(true, command.into_bytes()).await?;
        let (cmd_tx, cmd_rx) = tokio::sync::mpsc::channel(32);
        tokio::spawn(pump(channel, cmd_rx, output));
        Ok(Arc::new(ShellSession { cmd_tx }))
    }

    /// Exec `command` on a session channel WITHOUT a PTY and pump its stdout to
    /// `output`. For machine-read protocols such as `tmux -C` control mode, where
    /// a PTY would echo input and rewrite line endings.
    ///
    /// stderr never reaches `on_output` (mixed into stdout it would corrupt a line
    /// protocol): its last `STDERR_TAIL_BYTES` bytes come back in
    /// `ShellExit::stderr_tail` with the exit status, via `on_closed`. A server that
    /// refuses the command request ends the session at once (`on_closed` with
    /// `error` = `EXEC_REFUSED`) instead of leaving an open channel that never
    /// answers. `ShellSession::resize` has no PTY to resize and is ignored by the
    /// server.
    pub async fn open_exec_raw(
        &self,
        command: String,
        output: Arc<dyn ShellOutput>,
    ) -> Result<Arc<ShellSession>, ConnectError> {
        let channel = {
            let handle = self.handle.lock().await;
            handle.channel_open_session().await?
        };
        channel.exec(true, command.into_bytes()).await?;
        let (cmd_tx, cmd_rx) = tokio::sync::mpsc::channel(32);
        tokio::spawn(pump_with(channel, cmd_rx, output, ChannelKind::RawExec));
        Ok(Arc::new(ShellSession { cmd_tx }))
    }

    /// Open a jump-host hop: tunnel a `direct-tcpip` channel from this connection
    /// to `target_host:target_port` and run a fresh SSH handshake over it,
    /// returning the target as a new `Connection`. The caller authenticates the
    /// returned connection with the usual `authenticate_*` methods, exactly as
    /// for a direct connection, a `proxyJump` chain is built one hop at a time
    /// by calling `connect_jump` then authenticating, repeatedly. `allow_legacy`,
    /// `allow_deprecated`, and `verifier` apply to the *target* hop only; each
    /// hop verifies its own host key independently. The returned connection keeps
    /// this one (and any hops before it) alive for its whole lifetime; dropping
    /// it tears the chain down.
    pub async fn connect_jump(
        &self,
        target_host: String,
        target_port: u16,
        allow_legacy: bool,
        allow_deprecated: bool,
        keepalive: KeepaliveConfig,
        verifier: Arc<dyn HostKeyVerifier>,
    ) -> Result<Arc<Connection>, ConnectError> {
        let host_label = format!("{target_host}:{target_port}");

        // One attempt: open a direct-tcpip channel to the next hop on the current
        // transport, then run the target's SSH handshake over that channel's byte
        // stream. The handle lock is released at the end of the inner block. The
        // handshake gets the same bound as the direct path (see `connect_core`).
        let attempt = || {
            let host_label = host_label.clone();
            let target_host = target_host.clone();
            let verifier = verifier.clone();
            async move {
                let (config, handler, tier3_in_use, rejected, forwards, gate) = prepare(
                    host_label,
                    allow_legacy,
                    allow_deprecated,
                    keepalive,
                    verifier,
                );
                let result = async {
                    let stream = {
                        let h = self.handle.lock().await;
                        h.channel_open_direct_tcpip(target_host, target_port as u32, "127.0.0.1", 0)
                            .await?
                    }
                    .into_stream();
                    let connect_fut = client::connect_stream(config, stream, handler);
                    match with_pausable_timeout(
                        HANDSHAKE_TIMEOUT,
                        HOST_KEY_DECISION_TIMEOUT,
                        gate.subscribe(),
                        connect_fut,
                    )
                    .await
                    {
                        Some(result) => map_handshake(result, &rejected),
                        None => Err(ConnectError::Timeout),
                    }
                }
                .await
                .map(|handle| (handle, tier3_in_use, forwards));
                (result, gate.was_accepted())
            }
        };
        let ((handle, tier3_in_use, forwards), retried) =
            retry_after_accepted_prompt(attempt).await?;

        // Keep every hop closer to the device alive: their transports carry ours.
        let mut parents = self.parents.clone();
        parents.push(std::sync::Arc::clone(&self.handle));

        Ok(Arc::new(Connection {
            handle: std::sync::Arc::new(tokio::sync::Mutex::new(handle)),
            tier3_in_use,
            forwards,
            parents,
            peer_ip: None,
            auth_methods: Mutex::new(Vec::new()),
            retried_after_prompt: retried,
        }))
    }
}

#[uniffi::export(async_runtime = "tokio")]
impl ShellSession {
    /// Write bytes to the shell's stdin.
    pub async fn write(&self, data: Vec<u8>) -> Result<(), ConnectError> {
        self.cmd_tx
            .send(ShellCommand::Write(data))
            .await
            .map_err(|_| ConnectError::Transport {
                message: "shell session closed".into(),
            })
    }

    /// Tell the remote of a new terminal size (pixel dims 0).
    pub async fn resize(&self, cols: u32, rows: u32) -> Result<(), ConnectError> {
        self.cmd_tx
            .send(ShellCommand::Resize(cols, rows))
            .await
            .map_err(|_| ConnectError::Transport {
                message: "shell session closed".into(),
            })
    }

    /// End the session: EOF + close. After the shell has already exited this
    /// returns the "shell session closed" error.
    pub async fn close(&self) -> Result<(), ConnectError> {
        self.cmd_tx
            .send(ShellCommand::Close)
            .await
            .map_err(|_| ConnectError::Transport {
                message: "shell session closed".into(),
            })
    }
}

/// How long a closing shell waits for each further buffered message after it has
/// sent its own close (see the close arm of `pump`).
const CLOSE_DRAIN: std::time::Duration = std::time::Duration::from_millis(200);

/// Sole owner of the russh channel for a shell session. Multiplexes channel
/// reads and `ShellSession` commands; pushes output to `output` and fires
/// `on_closed` exactly once on exit.
async fn pump(
    channel: russh::Channel<russh::client::Msg>,
    cmd_rx: tokio::sync::mpsc::Receiver<ShellCommand>,
    output: Arc<dyn ShellOutput>,
) {
    pump_with(channel, cmd_rx, output, ChannelKind::Pty).await;
}

/// The kind of channel a pump drives: it decides what happens to stderr and to a
/// refused request.
#[derive(Clone, Copy, PartialEq, Eq, Debug)]
enum ChannelKind {
    /// A PTY shell or exec: stderr goes through `on_output` with stdout (the PTY
    /// merges them anyway), and request replies are not acted on.
    Pty,
    /// A raw exec carrying a line protocol on stdout: stderr is kept apart as a
    /// bounded tail (`ShellExit::stderr_tail`), and a `Failure` reply, which can
    /// only answer the channel's one want-reply request (the exec), ends it.
    RawExec,
}

/// What the pump does with one channel message.
#[derive(Debug, PartialEq, Eq)]
enum MsgAction {
    /// Deliver through `on_output`.
    Output(Vec<u8>),
    /// Append to the stderr tail; never `on_output`.
    StderrTail(Vec<u8>),
    ExitStatus(u32),
    ExitSignal(String),
    /// The channel ended (EOF or close).
    End,
    /// The server refused the raw exec's command request: nothing will run.
    ExecRefused,
    /// Nothing to do (window adjusts, request successes, ...).
    Ignore,
}

/// What `msg` means on a `kind` channel.
fn classify_msg(kind: ChannelKind, msg: russh::ChannelMsg) -> MsgAction {
    use russh::ChannelMsg as M;
    match msg {
        M::Data { data } => MsgAction::Output(data.to_vec()),
        M::ExtendedData { data, .. } => match kind {
            ChannelKind::Pty => MsgAction::Output(data.to_vec()),
            ChannelKind::RawExec => MsgAction::StderrTail(data.to_vec()),
        },
        M::ExitStatus { exit_status } => MsgAction::ExitStatus(exit_status),
        M::ExitSignal { signal_name, .. } => MsgAction::ExitSignal(format!("{signal_name:?}")),
        M::Eof | M::Close => MsgAction::End,
        M::Failure if kind == ChannelKind::RawExec => MsgAction::ExecRefused,
        _ => MsgAction::Ignore,
    }
}

/// How the channel is ending, as the pump learns it.
#[derive(Default)]
struct PumpState {
    exit: ShellExit,
    stderr_tail: Vec<u8>,
}

impl PumpState {
    /// Applies one message's action; true when it ends the channel (`End`).
    /// `ExecRefused` is the caller's to act on (it must close the channel), so it is
    /// ignored here, as it is while draining a channel that is already ending.
    fn apply(&mut self, action: MsgAction, output: &dyn ShellOutput) -> bool {
        match action {
            MsgAction::Output(data) => output.on_output(data),
            MsgAction::StderrTail(data) => {
                push_tail(&mut self.stderr_tail, &data, STDERR_TAIL_BYTES)
            }
            MsgAction::ExitStatus(status) => self.exit.exit_status = Some(status),
            MsgAction::ExitSignal(signal) => self.exit.signal = Some(signal),
            MsgAction::End => return true,
            MsgAction::ExecRefused | MsgAction::Ignore => {}
        }
        false
    }

    /// The `ShellExit` to report, with the stderr tail as (lossy) text.
    fn finish(mut self) -> ShellExit {
        if !self.stderr_tail.is_empty() {
            self.exit.stderr_tail = Some(String::from_utf8_lossy(&self.stderr_tail).into_owned());
        }
        self.exit
    }
}

/// Appends `data` to `tail`, keeping only its last `cap` bytes.
fn push_tail(tail: &mut Vec<u8>, data: &[u8], cap: usize) {
    if data.len() >= cap {
        tail.clear();
        tail.extend_from_slice(&data[data.len() - cap..]);
        return;
    }
    tail.extend_from_slice(data);
    if tail.len() > cap {
        let excess = tail.len() - cap;
        tail.drain(..excess);
    }
}

/// `pump` for a channel of `kind`.
async fn pump_with(
    mut channel: russh::Channel<russh::client::Msg>,
    mut cmd_rx: tokio::sync::mpsc::Receiver<ShellCommand>,
    output: Arc<dyn ShellOutput>,
    kind: ChannelKind,
) {
    let mut state = PumpState::default();
    loop {
        tokio::select! {
            // `wait()` is cancel-safe (it awaits an mpsc recv): if the cmd arm
            // wins this select, dropping this future loses no buffered message,
            // the next `wait()` re-reads it.
            msg = channel.wait() => match msg.map_or(MsgAction::End, |m| classify_msg(kind, m)) {
                MsgAction::End => {
                    // Drain any messages already buffered alongside or just
                    // before the terminator (e.g. ExitStatus). Safe to loop
                    // without a timeout: we already observed a terminating
                    // message, so russh will yield any remaining buffered
                    // messages and then another Eof/Close/None, guaranteeing
                    // termination.
                    while let Some(msg) = channel.wait().await {
                        if state.apply(classify_msg(kind, msg), &*output) {
                            break;
                        }
                    }
                    break;
                }
                MsgAction::ExecRefused => {
                    // The command never started, so nothing would ever answer or
                    // close this channel: end it now.
                    state.exit.error = Some(EXEC_REFUSED.into());
                    let _ = channel.eof().await;
                    let _ = channel.close().await;
                    break;
                }
                action => {
                    state.apply(action, &*output);
                }
            },
            cmd = cmd_rx.recv() => match cmd {
                Some(ShellCommand::Write(bytes)) => {
                    if let Err(e) = channel.data_bytes(bytes).await {
                        state.exit.error = Some(e.to_string());
                        break;
                    }
                }
                Some(ShellCommand::Resize(cols, rows)) => {
                    if let Err(e) = channel.window_change(cols, rows, 0, 0).await {
                        state.exit.error = Some(e.to_string());
                        break;
                    }
                }
                // Explicit close, or all senders dropped: tear down and drain.
                Some(ShellCommand::Close) | None => {
                    let _ = channel.eof().await;
                    let _ = channel.close().await;
                    // russh (0.65) forgets a channel as soon as we send its close, so
                    // the server's reply is dropped and no Close/None ever reaches
                    // `wait()`. Drain only what is already buffered, then finish.
                    while let Ok(Some(msg)) =
                        tokio::time::timeout(CLOSE_DRAIN, channel.wait()).await
                    {
                        if state.apply(classify_msg(kind, msg), &*output) {
                            break;
                        }
                    }
                    break;
                }
            },
        }
    }
    output.on_closed(state.finish());
}

/// The pieces `prepare` hands back: the client config and event handler, plus
/// the shared state the caller needs to assemble a `Connection` and to tell a
/// host-key rejection apart from a transport error.
type Prepared = (
    Arc<client::Config>,
    ClientHandler,
    Arc<Tier3State>,
    Arc<AtomicBool>,
    ForwardMap,
    Arc<PauseGate>,
);

/// SSH keepalive policy, mirroring OpenSSH's `ServerAliveInterval` /
/// `ServerAliveCountMax`. Crosses the FFI so the app's per-host settings drive
/// the live-session liveness check instead of a hardcoded default.
#[derive(uniffi::Record, Debug, Clone, Copy)]
pub struct KeepaliveConfig {
    /// Seconds of quiet before a keepalive probe is sent. `0` disables
    /// keepalives entirely (OpenSSH `ServerAliveInterval 0`).
    pub interval_secs: u32,
    /// Unanswered probes tolerated before the connection is declared dead.
    pub count_max: u32,
}

impl Default for KeepaliveConfig {
    fn default() -> Self {
        // Matches the app's resolve fallbacks (interval 30, countMax 3) and
        // OpenSSH's own defaults, so a caller that can't resolve a saved host
        // still gets a sane liveness policy.
        KeepaliveConfig {
            interval_secs: 30,
            count_max: 3,
        }
    }
}

/// The bounded wall-clock a connection attempt (TCP + SSH handshake) may take
/// before it is abandoned as unreachable. Separate from the post-handshake
/// session timers so a black-hole host fails fast instead of waiting out the
/// (much longer) session inactivity backstop.
const HANDSHAKE_TIMEOUT: std::time::Duration = std::time::Duration::from_secs(20);

/// The longest the handshake deadline stays paused while the user decides on a
/// host key. Generous (a person compares a fingerprint against another device),
/// but bounded so an abandoned prompt cannot hold a half-open connection forever.
/// Five minutes is well past a server's login grace time (OpenSSH defaults to 120 s),
/// so a decision this slow usually finds the server has hung up. That is handled by
/// `retry_after_accepted_prompt`: once the user has accepted the key, one silent
/// reconnect follows (and does not prompt, the key being trusted by then).
const HOST_KEY_DECISION_TIMEOUT: std::time::Duration = std::time::Duration::from_secs(300);

/// Whether a failed connect attempt should be repeated once: the user accepted a
/// host key during it and the failure is a transport one or a timeout (the server
/// or a timer ended a session that sat at the prompt). A rejected key, a bad
/// certificate or a failure with no accepted key are final.
fn should_retry_after_prompt(err: &ConnectError, accepted: bool) -> bool {
    accepted && matches!(err, ConnectError::Transport { .. } | ConnectError::Timeout)
}

/// Runs `attempt` (which reports whether the user accepted a host key during it);
/// when it fails per [`should_retry_after_prompt`], runs it once more. Returns the
/// value and whether the retry produced it.
async fn retry_after_accepted_prompt<T, F, Fut>(mut attempt: F) -> Result<(T, bool), ConnectError>
where
    F: FnMut() -> Fut,
    Fut: std::future::Future<Output = (Result<T, ConnectError>, bool)>,
{
    let (first, accepted) = attempt().await;
    match first {
        Ok(value) => Ok((value, false)),
        Err(e) if should_retry_after_prompt(&e, accepted) => {
            let (second, _) = attempt().await;
            second.map(|value| (value, true))
        }
        Err(e) => Err(e),
    }
}

/// Lets the host-key verifier pause the handshake deadline while a person decides.
/// The paused flag is a watch channel so `with_pausable_timeout` wakes on changes.
///
/// It also records that the user accepted a host key, so a connect that then fails
/// (the long wait let the server's login grace time or an idle timer end the
/// session) can be retried once, silently: the key is trusted by then, so the retry
/// does not prompt again.
pub(crate) struct PauseGate {
    paused: tokio::sync::watch::Sender<bool>,
    accepted: AtomicBool,
}

impl PauseGate {
    fn new() -> Self {
        PauseGate {
            paused: tokio::sync::watch::Sender::new(false),
            accepted: AtomicBool::new(false),
        }
    }

    fn mark_accepted(&self) {
        self.accepted.store(true, Ordering::SeqCst);
    }

    fn was_accepted(&self) -> bool {
        self.accepted.load(Ordering::SeqCst)
    }

    /// Pauses the deadline until the returned guard is dropped (also on cancel).
    fn pause(&self) -> PauseGuard<'_> {
        self.paused.send_replace(true);
        PauseGuard(self)
    }

    fn subscribe(&self) -> tokio::sync::watch::Receiver<bool> {
        self.paused.subscribe()
    }
}

/// Resumes the deadline when dropped.
struct PauseGuard<'a>(&'a PauseGate);

impl Drop for PauseGuard<'_> {
    fn drop(&mut self) {
        self.0.paused.send_replace(false);
    }
}

/// Runs `fut` with a `budget` that only runs down while `paused` is false. While
/// paused, a separate `max_pause` allowance applies instead. `None` means a
/// deadline expired. The future keeps being polled while paused (it is the thing
/// waiting on the user), so the decision is never lost.
///
/// This bounds the network phases (TCP connect, key exchange, the rest of the
/// handshake) by `budget` in total without charging them for the time a person
/// spends comparing the host-key fingerprint.
async fn with_pausable_timeout<F: std::future::Future>(
    budget: std::time::Duration,
    max_pause: std::time::Duration,
    mut paused: tokio::sync::watch::Receiver<bool>,
    fut: F,
) -> Option<F::Output> {
    tokio::pin!(fut);
    let mut budget_left = budget;
    let mut pause_left = max_pause;
    loop {
        let is_paused = *paused.borrow_and_update();
        let limit = if is_paused { pause_left } else { budget_left };
        let started = tokio::time::Instant::now();
        tokio::select! {
            out = &mut fut => return Some(out),
            () = tokio::time::sleep(limit) => return None,
            changed = paused.changed() => {
                let spent = started.elapsed();
                let left = if is_paused { &mut pause_left } else { &mut budget_left };
                *left = left.saturating_sub(spent);
                if changed.is_err() {
                    // The gate is gone, so the state can no longer change: just
                    // finish out the current allowance.
                    return tokio::time::timeout(*left, &mut fut).await.ok();
                }
            }
        }
    }
}

/// Session inactivity backstop used when keepalives are disabled (interval 0):
/// there is no keepalive window to derive a bound from, so fall back to a fixed
/// generous "no traffic at all for this long" safety net rather than `None`.
const NO_KEEPALIVE_INACTIVITY: std::time::Duration = std::time::Duration::from_secs(180);

/// Derives the russh session timers from a [`KeepaliveConfig`].
///
/// Returns `(keepalive_interval, keepalive_max, inactivity_timeout)`.
///
/// The load-bearing invariant: when keepalives are enabled, the inactivity
/// timeout MUST sit strictly above the keepalive-failure window so keepalive's
/// own retry logic, not the inactivity timer, declares a dead connection.
/// russh disconnects when `alive_timeouts > keepalive_max`, i.e. on the
/// `(count_max + 1)`-th probe tick, so the keepalive death point is
/// `interval × (count_max + 1)`. We set the inactivity backstop two intervals
/// higher (`interval × (count_max + 3)`), leaving keepalive to make the call in
/// the normal case and reserving the inactivity timer as a true backstop for a
/// stalled keepalive path. (A too-tight inactivity timeout is exactly the
/// pre-fix bug: a hardcoded 20 s fired before any keepalive could, killing
/// every idle session.)
fn derive_timers(
    cfg: KeepaliveConfig,
) -> (Option<std::time::Duration>, usize, std::time::Duration) {
    if cfg.interval_secs == 0 {
        return (None, cfg.count_max as usize, NO_KEEPALIVE_INACTIVITY);
    }
    let interval = std::time::Duration::from_secs(cfg.interval_secs as u64);
    // (count_max + 3) × interval: death point (count_max + 1) plus a 2-interval
    // cushion. u64 math on u32 inputs cannot overflow.
    let inactivity =
        std::time::Duration::from_secs(cfg.interval_secs as u64 * (cfg.count_max as u64 + 3));
    (Some(interval), cfg.count_max as usize, inactivity)
}

/// Builds the russh client config and event handler shared by direct
/// (`connect_core`) and jumped (`connect_jump`) connections.
fn prepare(
    host_label: String,
    allow_legacy: bool,
    allow_deprecated: bool,
    keepalive: KeepaliveConfig,
    verifier: Arc<dyn HostKeyVerifier>,
) -> Prepared {
    let tier3_in_use = Arc::new(Tier3State::new(allow_deprecated));
    let rejected = Arc::new(AtomicBool::new(false));
    let forwards: ForwardMap =
        std::sync::Arc::new(std::sync::Mutex::new(std::collections::HashMap::new()));

    // ext-info-c is a protocol marker, not a user-facing algorithm, appended
    // here, not in the 1a allowlist.
    let mut preferred = build_preferred(allow_legacy, allow_deprecated);
    let mut kex = preferred.kex.into_owned();
    kex.push(russh::kex::EXTENSION_SUPPORT_AS_CLIENT);
    preferred.kex = std::borrow::Cow::Owned(kex);

    let (keepalive_interval, keepalive_max, inactivity_timeout) = derive_timers(keepalive);
    let config = Arc::new(client::Config {
        preferred,
        keepalive_interval,
        keepalive_max,
        // Backstop only, keepalive (above) is the primary liveness mechanism.
        // Kept strictly above the keepalive-failure window by `derive_timers`.
        inactivity_timeout: Some(inactivity_timeout),
        ..Default::default()
    });

    let gate = Arc::new(PauseGate::new());
    let handler = ClientHandler {
        host_label,
        verifier,
        rejected: rejected.clone(),
        tier3_in_use: tier3_in_use.clone(),
        forwards: forwards.clone(),
        gate: gate.clone(),
    };

    (config, handler, tier3_in_use, rejected, forwards, gate)
}

/// Maps a russh connect result to our error model: when the handshake failed
/// because the trust delegate rejected the host key (recorded in `rejected`),
/// report the specific `HostKeyRejected`; any other failure is the underlying
/// transport error. Shared by the direct and jumped connect paths so the
/// rejection-vs-transport policy lives in one place.
fn map_handshake(
    result: Result<client::Handle<ClientHandler>, ConnectError>,
    rejected: &AtomicBool,
) -> Result<client::Handle<ClientHandler>, ConnectError> {
    result.map_err(|e| {
        if rejected.load(Ordering::SeqCst) {
            ConnectError::HostKeyRejected
        } else {
            e
        }
    })
}

/// Opens a TCP+SSH transport connection to `addr` (host:port), negotiating with
/// the Phase-1a allowlist and routing the host-key decision to `verifier`.
pub async fn connect_core(
    addr: String,
    allow_legacy: bool,
    allow_deprecated: bool,
    keepalive: KeepaliveConfig,
    verifier: Arc<dyn HostKeyVerifier>,
) -> Result<Connection, ConnectError> {
    connect_core_with_timeout(
        addr,
        allow_legacy,
        allow_deprecated,
        keepalive,
        HANDSHAKE_TIMEOUT,
        verifier,
    )
    .await
}

/// Body of [`connect_core`], with the handshake deadline injectable so the
/// timeout→`Timeout` mapping is testable without waiting the full 20 s.
async fn connect_core_with_timeout(
    addr: String,
    allow_legacy: bool,
    allow_deprecated: bool,
    keepalive: KeepaliveConfig,
    handshake_timeout: std::time::Duration,
    verifier: Arc<dyn HostKeyVerifier>,
) -> Result<Connection, ConnectError> {
    let (mut connection, retried) = retry_after_accepted_prompt(|| {
        connect_once(
            addr.clone(),
            allow_legacy,
            allow_deprecated,
            keepalive,
            handshake_timeout,
            verifier.clone(),
        )
    })
    .await?;
    connection.retried_after_prompt = retried;
    Ok(connection)
}

/// One connect attempt, plus whether the user accepted a host key during it.
async fn connect_once(
    addr: String,
    allow_legacy: bool,
    allow_deprecated: bool,
    keepalive: KeepaliveConfig,
    handshake_timeout: std::time::Duration,
    verifier: Arc<dyn HostKeyVerifier>,
) -> (Result<Connection, ConnectError>, bool) {
    let (config, handler, tier3_in_use, rejected, forwards, gate) = prepare(
        addr.clone(),
        allow_legacy,
        allow_deprecated,
        keepalive,
        verifier,
    );

    // Bound the handshake so a host that accepts TCP but never speaks SSH fails
    // fast as `Timeout` instead of hanging until the session inactivity backstop.
    // Dropping the timed-out future tears down the half-open connection.
    // The TCP connect is done here rather than by `client::connect` so the
    // address actually reached is kept (see `Connection::peer_ip`).
    let connect_fut = async {
        let socket = tokio::net::TcpStream::connect(addr.as_str())
            .await
            .map_err(|e| ConnectError::from(russh::Error::from(e)))?;
        if config.nodelay {
            let _ = socket.set_nodelay(true);
        }
        let peer_ip = socket.peer_addr().ok().map(|a| a.ip());
        let handle = map_handshake(
            client::connect_stream(config, socket, handler).await,
            &rejected,
        )?;
        Ok::<_, ConnectError>((handle, peer_ip))
    };
    let result = match with_pausable_timeout(
        handshake_timeout,
        HOST_KEY_DECISION_TIMEOUT,
        gate.subscribe(),
        connect_fut,
    )
    .await
    {
        Some(result) => result,
        None => Err(ConnectError::Timeout),
    }
    .map(|(handle, peer_ip)| Connection {
        handle: std::sync::Arc::new(tokio::sync::Mutex::new(handle)),
        tier3_in_use,
        forwards,
        parents: Vec::new(),
        peer_ip,
        auth_methods: Mutex::new(Vec::new()),
        retried_after_prompt: false,
    });
    (result, gate.was_accepted())
}

/// UniFFI entry point: connect to `addr` ("host:port"), delegating host-key
/// trust to the foreign `verifier`. Async over the tokio runtime.
#[uniffi::export(async_runtime = "tokio")]
pub async fn connect(
    addr: String,
    allow_legacy: bool,
    allow_deprecated: bool,
    keepalive: KeepaliveConfig,
    verifier: Arc<dyn HostKeyVerifier>,
) -> Result<Arc<Connection>, ConnectError> {
    connect_core(addr, allow_legacy, allow_deprecated, keepalive, verifier)
        .await
        .map(Arc::new)
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::Arc;

    /// Trust double used as a fixture by the handshake-timeout test below. It is
    /// NOT exercised as a system-under-test, the real trust/reject paths are
    /// covered by `connect_integration.rs` (which asserts `HostKeyRejected` and
    /// the presented fingerprint). (The former `verifier_double_is_callable_*`
    /// test that asserted only this fake's hardcoded `true` was removed as a
    /// mock-only tautology per the testing standard.)
    struct AlwaysTrust;

    // --- host_key_info: what the trust delegate sees (Critical tier) -----------

    fn ed25519_key() -> russh::keys::ssh_key::PrivateKey {
        use getrandom::SysRng;
        use rand_core::UnwrapErr;
        russh::keys::ssh_key::PrivateKey::random(
            &mut UnwrapErr(SysRng),
            russh::keys::ssh_key::Algorithm::Ed25519,
        )
        .unwrap()
    }

    #[test]
    fn bare_host_key_is_shown_with_its_type_and_fingerprint() {
        let key = ed25519_key().public_key().clone();
        let presented = russh::keys::PublicKeyOrCertificate::PublicKey {
            key: key.clone(),
            hash_alg: None,
        };
        let info = host_key_info("prod", &presented).expect("a bare key goes to the delegate");
        assert_eq!(info.host_label, "prod");
        assert_eq!(info.key_type, "ssh-ed25519");
        assert_eq!(
            info.fingerprint,
            key.fingerprint(HashAlg::Sha256).to_string()
        );
        assert!(info.fingerprint.starts_with("SHA256:"));
    }

    #[test]
    fn host_certificate_is_refused_without_reaching_the_delegate() {
        // Adversarial: a server presents a host certificate (signed by a CA we have
        // never seen) although none was offered. It must not reach the TOFU prompt.
        use getrandom::SysRng;
        use rand_core::UnwrapErr;
        use russh::keys::ssh_key::certificate::{Builder, CertType};
        let host = ed25519_key();
        let ca = ed25519_key();
        let mut builder = Builder::new_with_random_nonce(
            &mut UnwrapErr(SysRng),
            host.public_key().key_data().clone(),
            0,
            u64::MAX - 1,
        )
        .unwrap();
        builder.cert_type(CertType::Host).unwrap();
        builder.valid_principal("prod").unwrap();
        let cert = builder.sign(&ca).unwrap();
        let presented = russh::keys::PublicKeyOrCertificate::Certificate(cert);
        assert!(host_key_info("prod", &presented).is_none());
    }
    #[async_trait::async_trait]
    impl HostKeyVerifier for AlwaysTrust {
        async fn verify(&self, _info: HostKeyInfo) -> bool {
            true
        }
    }

    // --- derive_timers: the keepalive/inactivity policy (Core tier) ------------
    //
    // The bug this replaces was a hardcoded 20 s inactivity timeout that fired
    // before any keepalive could, killing every idle session. These tests pin
    // the derived values exactly and assert the load-bearing invariant
    // (inactivity strictly above the keepalive-failure window) so the race can
    // never silently return.
    use std::time::Duration;

    /// russh disconnects on the `(count_max + 1)`-th unanswered probe tick, so
    /// the keepalive death point is `interval × (count_max + 1)`. The inactivity
    /// backstop must sit strictly above it.
    fn keepalive_death_point(interval_secs: u64, count_max: u64) -> Duration {
        Duration::from_secs(interval_secs * (count_max + 1))
    }

    #[test]
    fn default_interval_derives_exact_timers_above_the_keepalive_window() {
        // EP: keepalives enabled, the shipped default (interval 30, countMax 3).
        let (keepalive, max, inactivity) = derive_timers(KeepaliveConfig {
            interval_secs: 30,
            count_max: 3,
        });
        assert_eq!(keepalive, Some(Duration::from_secs(30)));
        assert_eq!(max, 3);
        // (3 + 3) × 30 = 180: death point (120) + a 2-interval cushion.
        assert_eq!(inactivity, Duration::from_secs(180));
        assert!(
            inactivity > keepalive_death_point(30, 3),
            "inactivity {inactivity:?} must exceed the 120s keepalive death point"
        );
    }

    #[test]
    fn zero_interval_disables_keepalive_with_fixed_backstop() {
        // EP: keepalives disabled (OpenSSH `ServerAliveInterval 0`).
        let (keepalive, max, inactivity) = derive_timers(KeepaliveConfig {
            interval_secs: 0,
            count_max: 3,
        });
        assert_eq!(keepalive, None, "interval 0 must disable keepalive probes");
        assert_eq!(max, 3);
        assert_eq!(
            inactivity, NO_KEEPALIVE_INACTIVITY,
            "no keepalive window to derive from → fixed 180s backstop, not None"
        );
    }

    #[test]
    fn boundary_min_interval_and_zero_count_max_still_backstops_above_window() {
        // BVA: smallest enabling interval (1) and count_max 0.
        // russh treats keepalive_max == 0 as "unlimited retries", so the
        // inactivity backstop is the ONLY liveness bound here, it must be > 0
        // and (trivially) above the degenerate 1×1 window.
        let (keepalive, max, inactivity) = derive_timers(KeepaliveConfig {
            interval_secs: 1,
            count_max: 0,
        });
        assert_eq!(keepalive, Some(Duration::from_secs(1)));
        assert_eq!(max, 0);
        // (0 + 3) × 1 = 3.
        assert_eq!(inactivity, Duration::from_secs(3));
        assert!(inactivity > Duration::from_secs(0));
        assert!(inactivity > keepalive_death_point(1, 0));
    }

    #[test]
    fn invariant_holds_across_representative_configs() {
        // The anti-regression guard: for every enabled config, the inactivity
        // backstop stays strictly above the keepalive death point, so keepalive
        // (not the inactivity timer) declares death in the normal case.
        for (interval, max) in [(15u32, 3u32), (30, 3), (60, 5), (5, 1), (120, 10)] {
            let (_, _, inactivity) = derive_timers(KeepaliveConfig {
                interval_secs: interval,
                count_max: max,
            });
            assert!(
                inactivity > keepalive_death_point(interval as u64, max as u64),
                "config (interval={interval}, max={max}): inactivity {inactivity:?} \
                 must exceed keepalive death point {:?}",
                keepalive_death_point(interval as u64, max as u64),
            );
        }
    }

    #[test]
    fn default_keepalive_config_matches_openssh_and_app_fallbacks() {
        // The Default impl must equal the app's resolve fallbacks (30 / 3) so a
        // quick-connect (no saved Host) still gets a sane liveness policy.
        let cfg = KeepaliveConfig::default();
        assert_eq!(cfg.interval_secs, 30);
        assert_eq!(cfg.count_max, 3);
    }

    /// A host that accepts the TCP connection but never sends its SSH banner
    /// must fail as `ConnectError::Timeout` (not hang, not a `Transport` error).
    /// Uses a short injected deadline against a local black-hole listener so the
    /// assertion runs in milliseconds rather than the production 20 s.
    #[tokio::test]
    async fn handshake_timeout_on_a_silent_host_maps_to_timeout_error() {
        // Accept-and-stay-silent listener: the SSH handshake awaits the server
        // banner forever, so only the timeout wrapper can resolve the connect.
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();
        // Hold accepted sockets open (silent) for the test's lifetime.
        let _pump = tokio::spawn(async move {
            let mut held = Vec::new();
            while let Ok((sock, _)) = listener.accept().await {
                held.push(sock);
            }
        });

        let started = tokio::time::Instant::now();
        let err = connect_core_with_timeout(
            addr.to_string(),
            false,
            false,
            KeepaliveConfig::default(),
            Duration::from_millis(300),
            Arc::new(AlwaysTrust),
        )
        .await
        .expect_err("a silent host must not yield a live connection");

        assert!(
            matches!(err, ConnectError::Timeout),
            "expected ConnectError::Timeout, got {err:?}"
        );
        // Proves the wrapper fired (didn't hang / wasn't the 20 s production bound).
        assert!(
            started.elapsed() < Duration::from_secs(5),
            "timeout should fire near the 300ms deadline, took {:?}",
            started.elapsed()
        );
    }

    /// The TCP connect now runs before `connect_stream` (to record the peer IP);
    /// a refused port must still surface as a `Transport` error, not `Timeout`.
    #[tokio::test]
    async fn refused_tcp_connect_maps_to_transport_error() {
        // Bind then drop: the port is free, so the connect is refused at once.
        let addr = {
            let l = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
            l.local_addr().unwrap()
        };
        let err = connect_core_with_timeout(
            addr.to_string(),
            false,
            false,
            KeepaliveConfig::default(),
            Duration::from_secs(5),
            Arc::new(AlwaysTrust),
        )
        .await
        .expect_err("nothing listens on the port");
        match err {
            ConnectError::Transport { message } => assert!(
                message.to_lowercase().contains("refused"),
                "expected a connection-refused message, got {message}"
            ),
            other => panic!("expected ConnectError::Transport, got {other:?}"),
        }
    }

    // --- with_pausable_timeout: host-key decision time is not handshake time --

    use tokio::sync::watch;

    /// A future that pauses the gate for `decision`, then yields `value`, after
    /// `before` of unpaused work. Models connect -> user decides -> finish kex.
    async fn paused_decision(
        gate: Arc<PauseGate>,
        before: Duration,
        decision: Duration,
        after: Duration,
    ) -> &'static str {
        tokio::time::sleep(before).await;
        {
            let _paused = gate.pause();
            tokio::time::sleep(decision).await;
        }
        tokio::time::sleep(after).await;
        "done"
    }

    #[tokio::test]
    async fn a_decision_longer_than_the_budget_does_not_time_out() {
        let gate = Arc::new(PauseGate::new());
        let started = tokio::time::Instant::now();
        let out = with_pausable_timeout(
            Duration::from_millis(150),
            Duration::from_secs(5),
            gate.subscribe(),
            paused_decision(
                gate.clone(),
                Duration::from_millis(20),
                Duration::from_millis(600),
                Duration::from_millis(20),
            ),
        )
        .await;
        assert_eq!(out, Some("done"));
        // It really waited out the 600ms decision rather than returning early.
        assert!(started.elapsed() >= Duration::from_millis(600));
    }

    #[tokio::test]
    async fn slow_network_work_outside_the_decision_still_times_out() {
        let gate = Arc::new(PauseGate::new());
        let started = tokio::time::Instant::now();
        let out = with_pausable_timeout(
            Duration::from_millis(150),
            Duration::from_secs(5),
            gate.subscribe(),
            // 100ms before + 100ms after = 200ms of unpaused work > 150ms budget,
            // even though the 300ms decision itself is free.
            paused_decision(
                gate.clone(),
                Duration::from_millis(100),
                Duration::from_millis(300),
                Duration::from_millis(100),
            ),
        )
        .await;
        assert_eq!(out, None);
        // Fired only after the 150ms of unpaused budget ran out, not at once.
        assert!(started.elapsed() >= Duration::from_millis(150));
    }

    #[tokio::test]
    async fn work_with_no_decision_times_out_at_the_budget() {
        let (_tx, rx) = watch::channel(false);
        let started = tokio::time::Instant::now();
        let out = with_pausable_timeout(
            Duration::from_millis(100),
            Duration::from_secs(5),
            rx,
            std::future::pending::<()>(),
        )
        .await;
        assert_eq!(out, None);
        assert!(started.elapsed() >= Duration::from_millis(100));
        assert!(started.elapsed() < Duration::from_secs(2));
    }

    #[tokio::test]
    async fn an_abandoned_decision_times_out_at_the_pause_bound() {
        let gate = Arc::new(PauseGate::new());
        let started = tokio::time::Instant::now();
        let out = with_pausable_timeout(
            Duration::from_secs(60),
            Duration::from_millis(150),
            gate.subscribe(),
            paused_decision(
                gate.clone(),
                Duration::from_millis(0),
                Duration::from_secs(30),
                Duration::from_millis(0),
            ),
        )
        .await;
        assert_eq!(out, None);
        assert!(started.elapsed() >= Duration::from_millis(150));
        assert!(
            started.elapsed() < Duration::from_secs(5),
            "must stop at the 150ms pause bound, took {:?}",
            started.elapsed()
        );
    }

    #[tokio::test]
    async fn pause_guard_resumes_the_deadline_when_dropped() {
        let gate = PauseGate::new();
        let rx = gate.subscribe();
        {
            let _guard = gate.pause();
            assert!(*rx.borrow());
        }
        assert!(!*rx.borrow());
    }

    #[tokio::test]
    async fn cancelling_a_paused_decision_future_resumes_the_deadline() {
        // A verifier future dropped mid-decision (cancelled) must not leave the
        // deadline paused forever.
        let gate = PauseGate::new();
        let rx = gate.subscribe();
        let cancelled = tokio::time::timeout(Duration::from_millis(50), async {
            let _paused = gate.pause();
            tokio::time::sleep(Duration::from_secs(30)).await;
        })
        .await;
        assert!(cancelled.is_err(), "the decision was cut short");
        assert!(!*rx.borrow(), "dropping the future resumed the deadline");
    }

    // --- retry after an accepted host-key prompt -------------------------------

    fn transport() -> ConnectError {
        ConnectError::Transport {
            message: "connection closed".into(),
        }
    }

    #[test]
    fn retry_decision_partitions() {
        assert!(should_retry_after_prompt(&transport(), true));
        assert!(should_retry_after_prompt(&ConnectError::Timeout, true));
        // No accepted key: the failure is about the network, not the long prompt.
        assert!(!should_retry_after_prompt(&transport(), false));
        assert!(!should_retry_after_prompt(&ConnectError::Timeout, false));
        // Final answers are never retried.
        assert!(!should_retry_after_prompt(
            &ConnectError::HostKeyRejected,
            true
        ));
        assert!(!should_retry_after_prompt(
            &ConnectError::CertificateInvalid {
                message: "x".into()
            },
            true
        ));
    }

    /// Runs `retry_after_accepted_prompt` over scripted attempts; returns the result
    /// and how many attempts ran.
    async fn run_attempts(
        script: Vec<(Result<&'static str, ConnectError>, bool)>,
    ) -> (Result<(&'static str, bool), ConnectError>, usize) {
        let script = std::sync::Mutex::new(script.into_iter());
        let calls = std::sync::atomic::AtomicUsize::new(0);
        let result = retry_after_accepted_prompt(|| {
            calls.fetch_add(1, Ordering::SeqCst);
            let next = script.lock().unwrap().next().expect("no more attempts");
            async move { next }
        })
        .await;
        (result, calls.load(Ordering::SeqCst))
    }

    #[tokio::test]
    async fn a_failure_after_an_accepted_key_is_retried_once_and_can_succeed() {
        let (result, calls) =
            run_attempts(vec![(Err(transport()), true), (Ok("conn"), false)]).await;
        assert_eq!(calls, 2);
        assert_eq!(result.unwrap(), ("conn", true));
    }

    #[tokio::test]
    async fn a_second_failure_is_returned_not_retried_again() {
        let second = ConnectError::Transport {
            message: "second".into(),
        };
        let (result, calls) =
            run_attempts(vec![(Err(transport()), true), (Err(second), true)]).await;
        assert_eq!(calls, 2);
        match result {
            Err(ConnectError::Transport { message }) => assert_eq!(message, "second"),
            other => panic!("expected the second transport error, got {other:?}"),
        }
    }

    #[tokio::test]
    async fn success_and_unaccepted_failures_do_not_retry() {
        let (ok, calls) = run_attempts(vec![(Ok("conn"), true)]).await;
        assert_eq!((calls, ok.unwrap()), (1, ("conn", false)));
        let (failed, calls) = run_attempts(vec![(Err(transport()), false)]).await;
        assert_eq!(calls, 1);
        assert!(matches!(failed, Err(ConnectError::Transport { .. })));
        let (rejected, calls) =
            run_attempts(vec![(Err(ConnectError::HostKeyRejected), true)]).await;
        assert_eq!(calls, 1);
        assert!(matches!(rejected, Err(ConnectError::HostKeyRejected)));
    }

    /// Verifier that trusts once it has been shown the key (like the app's store).
    struct RememberingTrust(std::sync::atomic::AtomicUsize);
    #[async_trait::async_trait]
    impl HostKeyVerifier for RememberingTrust {
        async fn verify(&self, _info: HostKeyInfo) -> bool {
            self.0.fetch_add(1, Ordering::SeqCst);
            true
        }
    }

    #[tokio::test]
    async fn real_connect_without_a_failure_is_not_marked_retried() {
        let Ok(addr) = std::env::var("SEMICOLYN_TEST_SSHD") else {
            eprintln!("skipping: set SEMICOLYN_TEST_SSHD");
            return;
        };
        let verifier = Arc::new(RememberingTrust(std::sync::atomic::AtomicUsize::new(0)));
        let conn = connect_core_with_timeout(
            addr,
            false,
            false,
            KeepaliveConfig::default(),
            Duration::from_secs(5),
            verifier.clone(),
        )
        .await
        .expect("connect");
        assert!(!conn.retried_after_host_key_prompt());
        assert_eq!(verifier.0.load(Ordering::SeqCst), 1);
    }

    // --- drive_keyboard_interactive --------------------------------------------

    fn round(prompts: &[&str]) -> KbdReply {
        KbdReply::Info(KeyboardInteractiveRequest {
            name: "n".into(),
            instructions: "i".into(),
            prompts: prompts
                .iter()
                .map(|p| KeyboardInteractivePrompt {
                    prompt: (*p).into(),
                    echo: false,
                })
                .collect(),
        })
    }

    /// Replays scripted server replies and records the answers it was sent.
    struct FakeKbd {
        replies: std::collections::VecDeque<KbdReply>,
        sent: Vec<Vec<String>>,
        /// When set, the transport reports closed after this long.
        close_after: Option<Duration>,
    }

    impl FakeKbd {
        fn new(replies: Vec<KbdReply>) -> Self {
            FakeKbd {
                replies: replies.into(),
                sent: Vec::new(),
                close_after: None,
            }
        }
    }

    impl KbdSession for FakeKbd {
        async fn respond(&mut self, answers: Vec<String>) -> Result<KbdReply, ConnectError> {
            self.sent.push(answers);
            Ok(self
                .replies
                .pop_front()
                .expect("server had no more replies"))
        }

        async fn closed(&self) {
            match self.close_after {
                Some(after) => tokio::time::sleep(after).await,
                None => std::future::pending().await,
            }
        }
    }

    /// Answers each round from a script (None = cancel) and records what it was asked.
    struct Scripted {
        answers: std::sync::Mutex<std::collections::VecDeque<Option<Vec<String>>>>,
        asked: std::sync::Mutex<Vec<KeyboardInteractiveRequest>>,
        /// Sleep before answering (simulates a user who takes a while).
        delay: Duration,
    }

    impl Scripted {
        fn new(answers: Vec<Option<Vec<&str>>>) -> Self {
            Scripted {
                answers: std::sync::Mutex::new(
                    answers
                        .into_iter()
                        .map(|a| a.map(|v| v.into_iter().map(String::from).collect()))
                        .collect(),
                ),
                asked: std::sync::Mutex::new(Vec::new()),
                delay: Duration::ZERO,
            }
        }
    }

    #[async_trait::async_trait]
    impl KeyboardInteractiveResponder for Scripted {
        async fn respond(&self, request: KeyboardInteractiveRequest) -> Option<Vec<String>> {
            self.asked.lock().unwrap().push(request);
            tokio::time::sleep(self.delay).await;
            self.answers
                .lock()
                .unwrap()
                .pop_front()
                .expect("asked more than scripted")
        }
    }

    fn failure(partial: bool, methods: &[&str]) -> KbdReply {
        KbdReply::Failure {
            partial,
            methods: methods.iter().map(|m| (*m).to_string()).collect(),
        }
    }

    #[tokio::test]
    async fn two_rounds_are_answered_in_order_then_succeed() {
        let mut session = FakeKbd::new(vec![round(&["Code:"]), KbdReply::Success]);
        let responder = Scripted::new(vec![Some(vec!["pw"]), Some(vec!["123456"])]);
        let (outcome, methods) =
            drive_keyboard_interactive(&mut session, round(&["Password:"]), &responder, 10)
                .await
                .unwrap();
        assert_eq!(outcome, AuthOutcome::Success);
        assert!(methods.is_empty());
        assert_eq!(session.sent, vec![vec!["pw"], vec!["123456"]]);
        let asked = responder.asked.lock().unwrap();
        assert_eq!(asked[0].prompts[0].prompt, "Password:");
        assert_eq!(asked[1].prompts[0].prompt, "Code:");
    }

    #[tokio::test]
    async fn a_zero_prompt_round_is_acknowledged_without_asking() {
        let mut session = FakeKbd::new(vec![KbdReply::Success]);
        let responder = Scripted::new(vec![]);
        let (outcome, _) = drive_keyboard_interactive(&mut session, round(&[]), &responder, 10)
            .await
            .unwrap();
        assert_eq!(outcome, AuthOutcome::Success);
        assert_eq!(session.sent, vec![Vec::<String>::new()]);
        assert!(responder.asked.lock().unwrap().is_empty());
    }

    #[tokio::test]
    async fn empty_answers_are_sent_as_given() {
        let mut session = FakeKbd::new(vec![KbdReply::Success]);
        let responder = Scripted::new(vec![Some(vec![""])]);
        let (outcome, _) =
            drive_keyboard_interactive(&mut session, round(&["PIN:"]), &responder, 10)
                .await
                .unwrap();
        assert_eq!(outcome, AuthOutcome::Success);
        assert_eq!(session.sent, vec![vec![""]]);
    }

    #[tokio::test]
    async fn cancel_is_not_a_rejection_and_sends_nothing() {
        let mut session = FakeKbd::new(vec![]);
        let responder = Scripted::new(vec![None]);
        let (outcome, methods) =
            drive_keyboard_interactive(&mut session, round(&["Password:"]), &responder, 10)
                .await
                .unwrap();
        assert_eq!(outcome, AuthOutcome::Cancelled);
        assert!(methods.is_empty());
        assert!(session.sent.is_empty());
    }

    #[tokio::test]
    async fn a_server_rejection_is_failure_with_its_remaining_methods() {
        let mut session = FakeKbd::new(vec![failure(false, &["keyboard-interactive"])]);
        let responder = Scripted::new(vec![Some(vec!["wrong"])]);
        let (outcome, methods) =
            drive_keyboard_interactive(&mut session, round(&["Password:"]), &responder, 10)
                .await
                .unwrap();
        assert_eq!(outcome, AuthOutcome::Failure);
        assert_eq!(methods, vec!["keyboard-interactive"]);
    }

    #[tokio::test]
    async fn a_partial_success_is_reported_as_such() {
        let mut session = FakeKbd::new(vec![failure(true, &["password"])]);
        let responder = Scripted::new(vec![Some(vec!["x"])]);
        let (outcome, methods) =
            drive_keyboard_interactive(&mut session, round(&["Code:"]), &responder, 10)
                .await
                .unwrap();
        assert_eq!(outcome, AuthOutcome::PartialSuccess);
        assert_eq!(methods, vec!["password"]);
    }

    #[tokio::test]
    async fn the_reply_to_the_last_allowed_round_is_still_examined() {
        // Bound 2: rounds 1 and 2 are answered, and the server's reply to round 2 is
        // a Success, which must win over the bound.
        let mut session = FakeKbd::new(vec![round(&["b"]), KbdReply::Success]);
        let responder = Scripted::new(vec![Some(vec!["1"]), Some(vec!["2"])]);
        let (outcome, _) = drive_keyboard_interactive(&mut session, round(&["a"]), &responder, 2)
            .await
            .unwrap();
        assert_eq!(outcome, AuthOutcome::Success);
        assert_eq!(session.sent.len(), 2);
    }

    #[tokio::test]
    async fn a_further_round_past_the_bound_is_a_failure_and_is_not_answered() {
        let mut session = FakeKbd::new(vec![round(&["b"]), round(&["c"])]);
        let responder = Scripted::new(vec![Some(vec!["1"]), Some(vec!["2"])]);
        let (outcome, methods) =
            drive_keyboard_interactive(&mut session, round(&["a"]), &responder, 2)
                .await
                .unwrap();
        assert_eq!(outcome, AuthOutcome::Failure);
        assert!(methods.is_empty());
        assert_eq!(session.sent.len(), 2, "the third round got no answer");
    }

    #[tokio::test]
    async fn a_dropped_connection_while_waiting_for_the_user_is_disconnected() {
        let mut session = FakeKbd::new(vec![]);
        session.close_after = Some(Duration::from_millis(50));
        let mut responder = Scripted::new(vec![Some(vec!["late"])]);
        responder.delay = Duration::from_secs(30);
        let started = tokio::time::Instant::now();
        let (outcome, _) =
            drive_keyboard_interactive(&mut session, round(&["Password:"]), &responder, 10)
                .await
                .unwrap();
        assert_eq!(outcome, AuthOutcome::Disconnected);
        assert!(started.elapsed() < Duration::from_secs(5));
        assert!(session.sent.is_empty());
    }

    #[tokio::test]
    async fn too_few_answers_are_padded_to_the_prompt_count() {
        let mut session = FakeKbd::new(vec![KbdReply::Success]);
        let responder = Scripted::new(vec![Some(vec!["only"])]);
        drive_keyboard_interactive(&mut session, round(&["a", "b"]), &responder, 10)
            .await
            .unwrap();
        assert_eq!(session.sent, vec![vec!["only", ""]]);
    }

    /// Verifier that decides only after `delay` (a person comparing fingerprints).
    struct SlowTrust(Duration);
    #[async_trait::async_trait]
    impl HostKeyVerifier for SlowTrust {
        async fn verify(&self, _info: HostKeyInfo) -> bool {
            tokio::time::sleep(self.0).await;
            true
        }
    }

    /// End to end against the sshd fixture: the host-key decision takes 4x the
    /// handshake timeout and the connect still succeeds.
    #[tokio::test]
    async fn slow_host_key_decision_does_not_fail_the_connect() {
        let Ok(addr) = std::env::var("SEMICOLYN_TEST_SSHD") else {
            eprintln!("skipping: set SEMICOLYN_TEST_SSHD");
            return;
        };
        let conn = connect_core_with_timeout(
            addr,
            false,
            false,
            KeepaliveConfig::default(),
            Duration::from_secs(2),
            Arc::new(SlowTrust(Duration::from_secs(8))),
        )
        .await
        .expect("a slow decision must not surface as Timeout");
        assert!(conn.tier3_in_use().is_empty());
    }

    // --- fit_answers: reply count must equal prompt count -----------------------

    #[test]
    fn fit_answers_keeps_an_exact_list() {
        assert_eq!(fit_answers(vec!["a".into(), "b".into()], 2), vec!["a", "b"]);
    }

    #[test]
    fn fit_answers_pads_a_short_list_with_empty_answers() {
        assert_eq!(fit_answers(vec!["a".into()], 3), vec!["a", "", ""]);
        assert_eq!(fit_answers(vec![], 1), vec![""]);
    }

    #[test]
    fn fit_answers_truncates_a_long_list() {
        assert_eq!(fit_answers(vec!["a".into(), "b".into()], 1), vec!["a"]);
    }

    // --- push_tail: the raw exec's bounded stderr tail (BVA on the cap) ---------

    #[test]
    fn push_tail_below_the_cap_keeps_everything_in_order() {
        let mut tail = Vec::new();
        push_tail(&mut tail, b"ab", 4);
        push_tail(&mut tail, b"c", 4);
        assert_eq!(tail, b"abc");
    }

    #[test]
    fn push_tail_exactly_at_the_cap_keeps_everything() {
        let mut tail = b"ab".to_vec();
        push_tail(&mut tail, b"cd", 4);
        assert_eq!(tail, b"abcd");
    }

    #[test]
    fn push_tail_one_past_the_cap_drops_the_oldest_byte() {
        let mut tail = b"abcd".to_vec();
        push_tail(&mut tail, b"e", 4);
        assert_eq!(tail, b"bcde");
    }

    #[test]
    fn push_tail_chunk_of_exactly_the_cap_replaces_the_tail() {
        let mut tail = b"xy".to_vec();
        push_tail(&mut tail, b"abcd", 4);
        assert_eq!(tail, b"abcd");
    }

    #[test]
    fn push_tail_chunk_longer_than_the_cap_keeps_its_last_bytes() {
        let mut tail = b"xy".to_vec();
        push_tail(&mut tail, b"abcdef", 4);
        assert_eq!(tail, b"cdef");
    }

    // --- classify_msg: stderr apart and a refused exec on raw channels ---------

    #[test]
    fn raw_exec_stderr_goes_to_the_tail_not_the_output() {
        let msg = russh::ChannelMsg::ExtendedData {
            data: b"usage: attach-session".to_vec().into(),
            ext: 1,
        };
        assert_eq!(
            classify_msg(ChannelKind::RawExec, msg),
            MsgAction::StderrTail(b"usage: attach-session".to_vec())
        );
    }

    #[test]
    fn pty_stderr_is_still_output() {
        let msg = russh::ChannelMsg::ExtendedData {
            data: b"err".to_vec().into(),
            ext: 1,
        };
        assert_eq!(
            classify_msg(ChannelKind::Pty, msg),
            MsgAction::Output(b"err".to_vec())
        );
    }

    #[test]
    fn stdout_is_output_on_both_kinds() {
        for kind in [ChannelKind::Pty, ChannelKind::RawExec] {
            let msg = russh::ChannelMsg::Data {
                data: b"%begin 1 2 1".to_vec().into(),
            };
            assert_eq!(
                classify_msg(kind, msg),
                MsgAction::Output(b"%begin 1 2 1".to_vec())
            );
        }
    }

    #[test]
    fn a_failure_reply_on_a_raw_exec_means_the_exec_was_refused() {
        assert_eq!(
            classify_msg(ChannelKind::RawExec, russh::ChannelMsg::Failure),
            MsgAction::ExecRefused
        );
    }

    #[test]
    fn a_failure_reply_on_a_pty_channel_is_not_acted_on() {
        // A PTY channel sends two want-reply requests (pty-req, then shell/exec), so a
        // Failure there does not say the command never started.
        assert_eq!(
            classify_msg(ChannelKind::Pty, russh::ChannelMsg::Failure),
            MsgAction::Ignore
        );
    }

    #[test]
    fn a_success_reply_on_a_raw_exec_is_ignored() {
        assert_eq!(
            classify_msg(ChannelKind::RawExec, russh::ChannelMsg::Success),
            MsgAction::Ignore
        );
    }

    #[test]
    fn eof_close_and_exit_status_classify_the_same_on_both_kinds() {
        for kind in [ChannelKind::Pty, ChannelKind::RawExec] {
            assert_eq!(classify_msg(kind, russh::ChannelMsg::Eof), MsgAction::End);
            assert_eq!(classify_msg(kind, russh::ChannelMsg::Close), MsgAction::End);
            assert_eq!(
                classify_msg(kind, russh::ChannelMsg::ExitStatus { exit_status: 1 }),
                MsgAction::ExitStatus(1)
            );
        }
    }

    // --- PumpState: what `on_closed` reports ---------------------------------

    /// Records `on_output` chunks so a test can prove stderr never reaches it.
    #[derive(Default)]
    struct OutputLog(std::sync::Mutex<Vec<Vec<u8>>>);
    impl ShellOutput for OutputLog {
        fn on_output(&self, data: Vec<u8>) {
            self.0.lock().unwrap().push(data);
        }
        fn on_closed(&self, _exit: ShellExit) {}
    }

    #[test]
    fn stderr_tail_is_reported_apart_from_the_output() {
        let out = OutputLog::default();
        let mut state = PumpState::default();
        assert!(!state.apply(MsgAction::Output(b"out\n".to_vec()), &out));
        assert!(!state.apply(MsgAction::StderrTail(b"usage: ".to_vec()), &out));
        assert!(!state.apply(MsgAction::StderrTail(b"attach-session\n".to_vec()), &out));
        assert!(!state.apply(MsgAction::ExitStatus(1), &out));
        let exit = state.finish();
        assert_eq!(*out.0.lock().unwrap(), vec![b"out\n".to_vec()]);
        assert_eq!(exit.stderr_tail.as_deref(), Some("usage: attach-session\n"));
        assert_eq!(exit.exit_status, Some(1));
        assert_eq!(exit.error, None);
    }

    #[test]
    fn no_stderr_reports_no_tail() {
        let out = OutputLog::default();
        let mut state = PumpState::default();
        state.apply(MsgAction::Output(b"x".to_vec()), &out);
        assert_eq!(state.finish().stderr_tail, None);
    }

    #[test]
    fn stderr_tail_keeps_only_the_last_cap_bytes() {
        let out = OutputLog::default();
        let mut state = PumpState::default();
        let mut long = vec![b'a'; STDERR_TAIL_BYTES];
        long.extend_from_slice(b"END");
        state.apply(MsgAction::StderrTail(long), &out);
        let tail = state.finish().stderr_tail.expect("a tail");
        assert_eq!(tail.len(), STDERR_TAIL_BYTES);
        assert!(tail.ends_with("aaEND"), "{tail}");
    }

    #[test]
    fn end_ends_the_channel_and_refused_is_left_to_the_caller() {
        let out = OutputLog::default();
        let mut state = PumpState::default();
        assert!(state.apply(MsgAction::End, &out));
        assert!(!state.apply(MsgAction::ExecRefused, &out));
        assert_eq!(state.finish().error, None);
    }
}
