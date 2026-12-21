//! The receiving side: an HTTPS server that asks its user before accepting any file.

use std::collections::HashMap;
use std::convert::Infallible;
use std::net::{IpAddr, SocketAddr};
use std::path::PathBuf;
use std::sync::{Arc, Mutex, MutexGuard, PoisonError};
use std::time::{Duration, Instant};

use aws_lc_rs::digest;
use bytes::Bytes;
use http_body_util::{BodyExt, Full, Limited};
use hyper::body::Incoming;
use hyper::header::{CONTENT_TYPE, HeaderValue};
use hyper::server::conn::http1;
use hyper::service::service_fn;
use hyper::{Method, Request, Response, StatusCode};
use hyper_util::rt::{TokioIo, TokioTimer};
use serde::Serialize;
use serde::de::DeserializeOwned;
use tokio::io::{AsyncWriteExt, BufWriter};
use tokio::net::{TcpListener, TcpStream};
use tokio::sync::{Semaphore, mpsc, oneshot};
use tokio::task::JoinHandle;
use tokio_rustls::TlsAcceptor;
use tokio_util::sync::CancellationToken;

use super::paths::{
    SafePath, check_collisions, create_dirs, create_unique, persist_no_replace, remove_stale_parts,
};
use super::protocol::{
    CompleteRequest, ErrorBody, FileOffer, InfoResponse, MAX_FILE_ID_LEN, MAX_FILES_PER_OFFER,
    OfferRequest, OfferResponse,
};
use crate::channel::{Authenticated, SUITE, authenticate_server};
use crate::device::{DeviceInfo, clean_name};
use crate::error::{Error, Result};
use crate::identity::{Fingerprint, Identity};
use crate::tls::{SessionCertificate, server_config};

/// Time allowed for the TLS handshake and channel binding of a new connection.
const HANDSHAKE_TIMEOUT: Duration = Duration::from_secs(15);
/// An upload that sends nothing for this long is abandoned.
const UPLOAD_IDLE_TIMEOUT: Duration = Duration::from_secs(30);
/// An accepted session with no upload activity for this long is dropped.
const SESSION_IDLE_TIMEOUT: Duration = Duration::from_secs(120);
/// Largest offer body.
const MAX_OFFER_BYTES: usize = 4 << 20;
/// Largest body of a small JSON request.
const MAX_SMALL_BODY: usize = 4 << 10;
/// Write buffer for incoming files.
const WRITE_BUFFER: usize = 1 << 20;
/// Progress events are sent at most once per this many bytes.
const PROGRESS_STEP: u64 = 1 << 20;
/// Wrong PINs from one address before offers from it are refused for a while.
const MAX_PIN_FAILURES: u32 = 5;
/// How long offers are refused after too many wrong PINs.
const PIN_LOCKOUT: Duration = Duration::from_secs(60);
/// Most bytes of a refused upload read before answering, see [`discard_small_body`].
const REFUSED_BODY_LIMIT: usize = 64 * 1024;
/// Name suffix of files still being received.
pub(crate) const PART_SUFFIX: &str = ".way2go-part";
/// Partial files untouched for this long are left over from a crash and deleted when the
/// receiver starts. Far longer than any live upload or resume window, so a second Way2Go
/// instance saving into the same folder never loses a file it is still receiving.
const STALE_PART_AGE: Duration = Duration::from_secs(60 * 60);
/// Free space kept on the save folder's volume on top of the offered bytes, so a transfer never
/// fills the disk to the last byte (which can break the operating system or other apps).
const SPACE_MARGIN: u64 = 32 << 20;
/// Allowance per file for file system overhead: a partly used cluster and metadata.
const SPACE_PER_FILE: u64 = 64 << 10;

/// Receiver settings.
#[derive(Debug, Clone)]
pub struct ReceiverConfig {
    /// How this device describes itself.
    pub device: DeviceInfo,
    /// Folder that received files go in, such as `Downloads/Way2Go`.
    pub save_dir: PathBuf,
    /// If set, senders must include this PIN in their offer.
    pub pin: Option<String>,
    /// How long the user has to accept an offer before it counts as declined.
    pub decision_timeout: Duration,
    /// Most connections served at once.
    pub max_connections: usize,
}

impl ReceiverConfig {
    /// Default settings for `device`, saving into `save_dir`.
    #[must_use]
    pub fn new(device: DeviceInfo, save_dir: impl Into<PathBuf>) -> Self {
        Self {
            device,
            save_dir: save_dir.into(),
            pin: None,
            decision_timeout: Duration::from_secs(120),
            max_connections: 32,
        }
    }
}

/// Things the receiving app shows or decides.
#[derive(Debug)]
pub enum ReceiverEvent {
    /// Someone wants to send files. Call [`IncomingOffer::accept`] or
    /// [`IncomingOffer::decline`]; dropping it declines.
    Offer(IncomingOffer),
    /// Bytes have arrived for a file.
    Progress {
        /// Session id.
        session: String,
        /// File id from the offer.
        file_id: String,
        /// Bytes received so far.
        received: u64,
        /// File size.
        size: u64,
    },
    /// A file arrived intact and was saved.
    FileReceived {
        /// Session id.
        session: String,
        /// File id from the offer.
        file_id: String,
        /// Where it was saved.
        path: PathBuf,
    },
    /// A file failed (interrupted, wrong size or hash mismatch); its partial data was deleted.
    FileFailed {
        /// Session id.
        session: String,
        /// File id from the offer.
        file_id: String,
        /// What went wrong, for logs.
        error: String,
    },
    /// Every file of the session has been received or has failed.
    Finished {
        /// Session id.
        session: String,
    },
    /// The session was cancelled and partial files were deleted.
    Cancelled {
        /// Session id.
        session: String,
        /// `true` if the sender cancelled or went away, `false` if this device did.
        by_peer: bool,
    },
}

/// An offer waiting for the user's decision.
#[derive(Debug)]
pub struct IncomingOffer {
    /// Session id, used by later events.
    pub session: String,
    /// The sender's proven fingerprint.
    pub peer: Fingerprint,
    /// The code both screens show; on first contact the user compares it.
    pub verification_code: String,
    /// How the sender describes itself. Only the fingerprint is proven.
    pub sender: DeviceInfo,
    /// Files on offer, with checked names.
    pub files: Vec<FileOffer>,
    reply: oneshot::Sender<bool>,
}

impl IncomingOffer {
    /// Sum of all file sizes. The receiver checked that it does not overflow.
    #[must_use]
    pub fn total_size(&self) -> u64 {
        self.files
            .iter()
            .fold(0u64, |sum, f| sum.saturating_add(f.size))
    }

    /// Accepts the offer; the sender starts uploading.
    pub fn accept(self) {
        let _ = self.reply.send(true);
    }

    /// Declines the offer; the sender gets `403`.
    pub fn decline(self) {
        let _ = self.reply.send(false);
    }
}

/// A running receiver. Dropping it stops the server.
pub struct Receiver {
    local_addr: SocketAddr,
    state: Arc<State>,
    shutdown: CancellationToken,
    task: JoinHandle<()>,
}

impl std::fmt::Debug for Receiver {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("Receiver")
            .field("local_addr", &self.local_addr)
            .finish_non_exhaustive()
    }
}

impl Drop for Receiver {
    fn drop(&mut self) {
        self.shutdown.cancel();
        self.task.abort();
    }
}

impl Receiver {
    /// Starts listening on `addr`, such as `0.0.0.0:52020`. Must be called inside a Tokio
    /// runtime.
    pub async fn bind(
        identity: Arc<Identity>,
        config: ReceiverConfig,
        addr: SocketAddr,
    ) -> Result<(Self, mpsc::UnboundedReceiver<ReceiverEvent>)> {
        std::fs::create_dir_all(&config.save_dir)?;
        let runtime = tokio::runtime::Handle::current();
        sweep_stale_parts(&runtime, config.save_dir.clone());
        let listener = TcpListener::bind(addr).await?;
        let local_addr = listener.local_addr()?;
        let acceptor = TlsAcceptor::from(server_config(&SessionCertificate::generate()?)?);
        let (events, event_rx) = mpsc::unbounded_channel();
        let limit = Arc::new(Semaphore::new(config.max_connections.max(1)));
        let state = Arc::new(State {
            runtime,
            identity,
            config: Mutex::new(config),
            events,
            inner: Mutex::new(Inner::default()),
        });
        let shutdown = CancellationToken::new();
        let task = tokio::spawn(accept_loop(
            listener,
            acceptor,
            state.clone(),
            limit,
            shutdown.clone(),
        ));
        Ok((
            Self {
                local_addr,
                state,
                shutdown,
                task,
            },
            event_rx,
        ))
    }

    /// The address actually bound (useful when the configured port was 0).
    #[must_use]
    pub fn local_addr(&self) -> SocketAddr {
        self.local_addr
    }

    /// Cancels a session from this side and deletes its partial files. Returns `false` if no
    /// such session is running.
    #[allow(clippy::must_use_candidate)] // Callers may not care whether it was running.
    pub fn cancel(&self, session: &str) -> bool {
        self.state.cancel_session(session, None, false)
    }

    /// Changes the name, save folder and PIN while running, for the app's settings. A transfer
    /// already under way keeps saving into the folder it started with.
    pub fn update(
        &self,
        device: DeviceInfo,
        save_dir: impl Into<PathBuf>,
        pin: Option<String>,
    ) -> Result<()> {
        let save_dir = save_dir.into();
        std::fs::create_dir_all(&save_dir)?;
        let mut config = self
            .state
            .config
            .lock()
            .unwrap_or_else(PoisonError::into_inner);
        if config.save_dir != save_dir {
            sweep_stale_parts(&self.state.runtime, save_dir.clone());
        }
        config.device = device;
        config.save_dir = save_dir;
        config.pin = pin;
        Ok(())
    }
}

struct State {
    /// The runtime the receiver runs on, for work started from outside it (settings changes).
    runtime: tokio::runtime::Handle,
    identity: Arc<Identity>,
    config: Mutex<ReceiverConfig>,
    events: mpsc::UnboundedSender<ReceiverEvent>,
    inner: Mutex<Inner>,
}

#[derive(Default)]
struct Inner {
    /// Way2Go receives one session at a time; others get `409 Busy`.
    session: Option<Session>,
    pin_failures: HashMap<IpAddr, (u32, Instant)>,
}

struct Session {
    id: String,
    peer: Fingerprint,
    /// The save folder when the offer arrived, so a settings change mid-transfer does not
    /// split one transfer across two folders.
    save_dir: PathBuf,
    accepted: bool,
    last_activity: Instant,
    cancel: CancellationToken,
    files: HashMap<String, FileSlot>,
}

struct FileSlot {
    offer: FileOffer,
    path: SafePath,
    token: String,
    state: FileState,
}

enum FileState {
    Pending,
    Uploading,
    Uploaded { part: PathBuf, sha256: [u8; 32] },
    Done,
    Failed,
}

impl State {
    fn lock(&self) -> MutexGuard<'_, Inner> {
        self.inner.lock().unwrap_or_else(PoisonError::into_inner)
    }

    /// The current settings. A copy, so the lock is never held across an await.
    fn config(&self) -> ReceiverConfig {
        self.config
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .clone()
    }

    fn emit(&self, event: ReceiverEvent) {
        let _ = self.events.send(event);
    }

    /// Removes a session, stops its uploads and deletes its partial files. With `peer`, only
    /// that peer's session is cancelled.
    fn cancel_session(&self, id: &str, peer: Option<Fingerprint>, by_peer: bool) -> bool {
        let session = {
            let mut inner = self.lock();
            match &inner.session {
                Some(s) if s.id == id && peer.is_none_or(|p| p == s.peer) => inner.session.take(),
                _ => None,
            }
        };
        let Some(session) = session else {
            return false;
        };
        discard(&session);
        self.emit(ReceiverEvent::Cancelled {
            session: session.id,
            by_peer,
        });
        true
    }

    /// Drops an accepted session whose sender has gone quiet.
    fn expire_idle_session(&self) {
        let expired = {
            let mut inner = self.lock();
            let idle = inner.session.as_ref().is_some_and(|s| {
                s.accepted
                    && s.last_activity.elapsed() > SESSION_IDLE_TIMEOUT
                    && !s
                        .files
                        .values()
                        .any(|f| matches!(f.state, FileState::Uploading))
            });
            if idle { inner.session.take() } else { None }
        };
        if let Some(session) = expired {
            discard(&session);
            self.emit(ReceiverEvent::Cancelled {
                session: session.id,
                by_peer: true,
            });
        }
    }

    /// Marks a file's outcome and ends the session once every file has one.
    fn set_file_state(&self, session_id: &str, file_id: &str, state: FileState) {
        let finished = {
            let mut inner = self.lock();
            let Some(session) = inner.session.as_mut().filter(|s| s.id == session_id) else {
                return;
            };
            session.last_activity = Instant::now();
            if let Some(slot) = session.files.get_mut(file_id) {
                slot.state = state;
            }
            let done = session
                .files
                .values()
                .all(|f| matches!(f.state, FileState::Done | FileState::Failed));
            if done {
                inner.session = None;
            }
            done
        };
        if finished {
            self.emit(ReceiverEvent::Finished {
                session: session_id.to_owned(),
            });
        }
    }

    fn fail_file(&self, session_id: &str, file_id: &str, error: &Error) {
        let live = self
            .lock()
            .session
            .as_ref()
            .is_some_and(|s| s.id == session_id);
        if !live {
            return;
        }
        self.emit(ReceiverEvent::FileFailed {
            session: session_id.to_owned(),
            file_id: file_id.to_owned(),
            error: error.to_string(),
        });
        self.set_file_state(session_id, file_id, FileState::Failed);
    }
}

/// Deletes partial files a crash left in `dir`, in the background.
fn sweep_stale_parts(runtime: &tokio::runtime::Handle, dir: PathBuf) {
    runtime.spawn_blocking(move || remove_stale_parts(&dir, PART_SUFFIX, STALE_PART_AGE));
}

fn discard(session: &Session) {
    session.cancel.cancel();
    for slot in session.files.values() {
        if let FileState::Uploaded { part, .. } = &slot.state {
            let _ = std::fs::remove_file(part);
        }
    }
}

async fn accept_loop(
    listener: TcpListener,
    acceptor: TlsAcceptor,
    state: Arc<State>,
    limit: Arc<Semaphore>,
    shutdown: CancellationToken,
) {
    let mut sweep = tokio::time::interval(Duration::from_secs(5));
    loop {
        let accepted = tokio::select! {
            () = shutdown.cancelled() => return,
            _ = sweep.tick() => {
                state.expire_idle_session();
                continue;
            }
            accepted = listener.accept() => accepted,
        };
        let Ok((tcp, remote)) = accepted else {
            // Usually "too many open files"; back off briefly instead of spinning.
            tokio::time::sleep(Duration::from_millis(50)).await;
            continue;
        };
        let Ok(permit) = limit.clone().try_acquire_owned() else {
            continue; // At the connection limit: drop it.
        };
        let acceptor = acceptor.clone();
        let state = state.clone();
        let shutdown = shutdown.clone();
        tokio::spawn(async move {
            tokio::select! {
                () = shutdown.cancelled() => {}
                _ = serve_connection(tcp, remote, acceptor, state) => {}
            }
            drop(permit);
        });
    }
}

async fn serve_connection(
    tcp: TcpStream,
    remote: SocketAddr,
    acceptor: TlsAcceptor,
    state: Arc<State>,
) -> Result<()> {
    tcp.set_nodelay(true)?;
    let (tls, peer) = tokio::time::timeout(HANDSHAKE_TIMEOUT, async {
        let mut tls = acceptor.accept(tcp).await?;
        let peer = authenticate_server(&mut tls, &state.identity, None).await?;
        Ok::<_, Error>((tls, peer))
    })
    .await??;
    let peer = Arc::new(peer);
    let service = service_fn(move |req| {
        let state = state.clone();
        let peer = peer.clone();
        async move { Ok::<_, Infallible>(route(&state, &peer, remote, req).await) }
    });
    http1::Builder::new()
        .timer(TokioTimer::new())
        .header_read_timeout(Duration::from_secs(30))
        .serve_connection(TokioIo::new(tls), service)
        .await?;
    Ok(())
}

type Reply = Response<Full<Bytes>>;

fn json<T: Serialize>(status: StatusCode, body: &T) -> Reply {
    let bytes = serde_json::to_vec(body).unwrap_or_default();
    let mut response = Response::new(Full::new(Bytes::from(bytes)));
    *response.status_mut() = status;
    response
        .headers_mut()
        .insert(CONTENT_TYPE, HeaderValue::from_static("application/json"));
    response
}

fn error(status: StatusCode, message: impl Into<String>) -> Reply {
    json(
        status,
        &ErrorBody {
            error: message.into(),
        },
    )
}

fn no_content() -> Reply {
    let mut response = Response::new(Full::new(Bytes::new()));
    *response.status_mut() = StatusCode::NO_CONTENT;
    response
}

async fn route(
    state: &State,
    peer: &Authenticated,
    remote: SocketAddr,
    req: Request<Incoming>,
) -> Reply {
    let path = req.uri().path().to_owned();
    let segments: Vec<&str> = path
        .strip_prefix("/api/v1/")
        .map(|p| p.split('/').collect())
        .unwrap_or_default();
    match (req.method().clone(), segments.as_slice()) {
        (Method::GET, ["info"]) => info(state),
        (Method::POST, ["transfers"]) => offer(state, peer, remote.ip(), req).await,
        (Method::PUT, ["transfers", session, "files", file]) => {
            let token = query_param(req.uri().query(), "token").unwrap_or_default();
            let (session, file) = ((*session).to_owned(), (*file).to_owned());
            upload(state, peer, &session, &file, &token, req.into_body()).await
        }
        (Method::POST, ["transfers", session, "files", file, "complete"]) => {
            let (session, file) = ((*session).to_owned(), (*file).to_owned());
            complete(state, peer, &session, &file, req.into_body()).await
        }
        (Method::DELETE, ["transfers", session]) => {
            if state.cancel_session(session, Some(peer.peer_fingerprint), true) {
                no_content()
            } else {
                error(StatusCode::NOT_FOUND, "no such session")
            }
        }
        _ => error(StatusCode::NOT_FOUND, "not found"),
    }
}

fn query_param(query: Option<&str>, key: &str) -> Option<String> {
    query?
        .split('&')
        .filter_map(|pair| pair.split_once('='))
        .find(|(k, _)| *k == key)
        .map(|(_, v)| v.to_owned())
}

fn info(state: &State) -> Reply {
    json(
        StatusCode::OK,
        &InfoResponse {
            v: crate::PROTOCOL_VERSION,
            suite: SUITE.to_owned(),
            device: state.config().device,
            fingerprint: state.identity.fingerprint(),
            version: env!("CARGO_PKG_VERSION").to_owned(),
        },
    )
}

async fn read_json<T: DeserializeOwned>(
    body: Incoming,
    limit: usize,
) -> std::result::Result<T, Reply> {
    let bytes = Limited::new(body, limit)
        .collect()
        .await
        .map_err(|_| error(StatusCode::PAYLOAD_TOO_LARGE, "body too large or broken"))?
        .to_bytes();
    serde_json::from_slice(&bytes).map_err(|e| error(StatusCode::BAD_REQUEST, e.to_string()))
}

fn random_hex() -> String {
    let mut bytes = [0u8; 16];
    // AWS-LC's generator only fails if the OS has no randomness, which Way2Go cannot run without.
    aws_lc_rs::rand::fill(&mut bytes).expect("system random generator failed");
    crate::identity::hex_encode(&bytes)
}

fn equal_secret(a: &str, b: &str) -> bool {
    aws_lc_rs::constant_time::verify_slices_are_equal(a.as_bytes(), b.as_bytes()).is_ok()
}

/// Checks every file in an offer and pairs it with its safe path.
fn check_offer(files: &[FileOffer]) -> Result<Vec<(FileOffer, SafePath)>> {
    if files.is_empty() || files.len() > MAX_FILES_PER_OFFER {
        return Err(Error::Protocol("offer must list 1 to 10000 files".into()));
    }
    let mut seen = std::collections::HashSet::new();
    let mut total = 0u64;
    let mut out = Vec::with_capacity(files.len());
    for file in files {
        let id_ok = !file.id.is_empty()
            && file.id.len() <= MAX_FILE_ID_LEN
            && file
                .id
                .bytes()
                .all(|b| b.is_ascii_alphanumeric() || b == b'-' || b == b'_');
        if !id_ok || !seen.insert(file.id.clone()) {
            return Err(Error::Protocol(format!(
                "bad or repeated file id {:?}",
                file.id
            )));
        }
        total = total.checked_add(file.size).ok_or_else(|| {
            Error::Protocol("offered sizes add up to more than 2^64 bytes".into())
        })?;
        let path = SafePath::new(&file.name, file.path.as_deref())?;
        out.push((file.clone(), path));
    }
    // Two files with the same target would race for one name; refuse such offers.
    check_collisions(out.iter().map(|(_, path)| path))?;
    Ok(out)
}

/// Bytes the save folder's volume must have free to take `files`.
fn space_needed(files: &[FileOffer]) -> u64 {
    files.iter().fold(SPACE_MARGIN, |sum, f| {
        sum.saturating_add(f.size).saturating_add(SPACE_PER_FILE)
    })
}

/// Refuses an offer the save folder's volume has no room for, before the user is asked. Also
/// recreates the save folder if it went missing, and refuses the offer if it cannot.
async fn check_free_space(dir: PathBuf, files: &[FileOffer]) -> std::result::Result<(), Reply> {
    let needed = space_needed(files);
    let available = tokio::task::spawn_blocking(move || -> std::io::Result<u64> {
        std::fs::create_dir_all(&dir)?;
        fs4::available_space(&dir)
    })
    .await;
    match available {
        Ok(Ok(available)) if available >= needed => Ok(()),
        Ok(Ok(_)) => Err(error(
            StatusCode::INSUFFICIENT_STORAGE,
            Error::InsufficientStorage.to_string(),
        )),
        _ => Err(error(
            StatusCode::INTERNAL_SERVER_ERROR,
            "the save folder is not available",
        )),
    }
}

/// Returns an error reply if the PIN is missing or wrong, and counts failures per address.
fn check_pin(state: &State, ip: IpAddr, given: Option<&str>) -> Option<Reply> {
    let expected = state.config().pin?;
    let expected = expected.as_str();
    let mut inner = state.lock();
    let now = Instant::now();
    inner
        .pin_failures
        .retain(|_, (_, last)| now.duration_since(*last) < PIN_LOCKOUT);
    if inner
        .pin_failures
        .get(&ip)
        .is_some_and(|(count, _)| *count >= MAX_PIN_FAILURES)
    {
        return Some(error(StatusCode::TOO_MANY_REQUESTS, "too many wrong PINs"));
    }
    match given {
        Some(pin) if equal_secret(pin, expected) => {
            inner.pin_failures.remove(&ip);
            None
        }
        Some(_) => {
            let entry = inner.pin_failures.entry(ip).or_insert((0, now));
            entry.0 += 1;
            entry.1 = now;
            Some(error(StatusCode::UNAUTHORIZED, "wrong PIN"))
        }
        None => Some(error(StatusCode::UNAUTHORIZED, "PIN required")),
    }
}

async fn offer(state: &State, peer: &Authenticated, ip: IpAddr, req: Request<Incoming>) -> Reply {
    let request: OfferRequest = match read_json(req.into_body(), MAX_OFFER_BYTES).await {
        Ok(r) => r,
        Err(reply) => return reply,
    };
    if let Some(reply) = check_pin(state, ip, request.pin.as_deref()) {
        return reply;
    }
    let files = match check_offer(&request.files) {
        Ok(files) => files,
        Err(e) => return error(StatusCode::BAD_REQUEST, e.to_string()),
    };
    let save_dir = state.config().save_dir;
    if let Err(reply) = check_free_space(save_dir.clone(), &request.files).await {
        return reply;
    }
    state.expire_idle_session();

    let id = random_hex();
    {
        let mut inner = state.lock();
        if inner.session.is_some() {
            return error(StatusCode::CONFLICT, "busy with another transfer");
        }
        inner.session = Some(Session {
            id: id.clone(),
            peer: peer.peer_fingerprint,
            save_dir,
            accepted: false,
            last_activity: Instant::now(),
            cancel: CancellationToken::new(),
            files: files
                .iter()
                .map(|(offer, path)| {
                    (
                        offer.id.clone(),
                        FileSlot {
                            offer: offer.clone(),
                            path: path.clone(),
                            token: random_hex(),
                            state: FileState::Pending,
                        },
                    )
                })
                .collect(),
        });
    }

    let mut guard = OfferGuard {
        state,
        id: &id,
        settled: false,
    };
    let (reply, decision) = oneshot::channel();
    state.emit(ReceiverEvent::Offer(IncomingOffer {
        session: id.clone(),
        peer: peer.peer_fingerprint,
        verification_code: peer.verification_code.clone(),
        sender: DeviceInfo {
            name: clean_name(&request.sender.name),
            device_type: request.sender.device_type,
        },
        files: files.into_iter().map(|(offer, _)| offer).collect(),
        reply,
    }));
    let outcome = tokio::time::timeout(state.config().decision_timeout, decision).await;
    let accepted = matches!(outcome, Ok(Ok(true)));
    guard.settled = true;

    let mut inner = state.lock();
    let Some(session) = inner.session.as_mut().filter(|s| s.id == id) else {
        return error(StatusCode::GONE, "cancelled");
    };
    if !accepted {
        inner.session = None;
        drop(inner);
        if outcome.is_err() {
            // Nobody answered; tell the app to take the prompt down.
            state.emit(ReceiverEvent::Cancelled {
                session: id.clone(),
                by_peer: false,
            });
        }
        return error(StatusCode::FORBIDDEN, "declined");
    }
    session.accepted = true;
    session.last_activity = Instant::now();
    let tokens = session
        .files
        .iter()
        .map(|(file_id, slot)| (file_id.clone(), slot.token.clone()))
        .collect();
    json(
        StatusCode::OK,
        &OfferResponse {
            session: id.clone(),
            tokens,
        },
    )
}

/// Looks up an accepted session of `peer` and runs `f` on one of its files.
fn with_slot<T>(
    state: &State,
    peer: &Authenticated,
    session_id: &str,
    file_id: &str,
    f: impl FnOnce(&mut Session, &str) -> std::result::Result<T, Reply>,
) -> std::result::Result<T, Reply> {
    let mut inner = state.lock();
    let session = inner
        .session
        .as_mut()
        .filter(|s| s.id == session_id && s.accepted)
        .ok_or_else(|| error(StatusCode::GONE, "no such session"))?;
    if session.peer != peer.peer_fingerprint {
        // Tokens alone are not enough: uploads must come from the device that made the offer.
        return Err(error(
            StatusCode::FORBIDDEN,
            "session belongs to another device",
        ));
    }
    if !session.files.contains_key(file_id) {
        return Err(error(StatusCode::NOT_FOUND, "no such file"));
    }
    session.last_activity = Instant::now();
    f(session, file_id)
}

async fn upload(
    state: &State,
    peer: &Authenticated,
    session_id: &str,
    file_id: &str,
    token: &str,
    body: Incoming,
) -> Reply {
    let started = with_slot(state, peer, session_id, file_id, |session, file_id| {
        let slot = session
            .files
            .get_mut(file_id)
            .expect("checked by with_slot");
        if !equal_secret(token, &slot.token) {
            return Err(error(StatusCode::FORBIDDEN, "wrong token"));
        }
        if !matches!(slot.state, FileState::Pending) {
            return Err(error(StatusCode::CONFLICT, "file already uploaded"));
        }
        slot.state = FileState::Uploading;
        Ok((
            slot.path.clone(),
            slot.offer.size,
            session.cancel.clone(),
            session.save_dir.clone(),
        ))
    });
    let (path, size, cancel, save_dir) = match started {
        Ok(v) => v,
        Err(reply) => {
            discard_small_body(body).await;
            return reply;
        }
    };

    let mut guard = UploadGuard {
        state,
        session_id,
        file_id,
        part: None,
        settled: false,
    };
    let result = async {
        let dirs = path.dirs.clone();
        let name = path.name.clone();
        let (part, file) = tokio::task::spawn_blocking(move || {
            let dir = create_dirs(&save_dir, &dirs)?;
            create_unique(&dir, &name, PART_SUFFIX)
        })
        .await
        .map_err(|_| Error::Cancelled)??;
        guard.part = Some(part.clone());
        let file = tokio::fs::File::from_std(file);
        let sha256 = write_body(state, session_id, file_id, file, size, &cancel, body).await?;
        Ok::<_, Error>((part, sha256))
    }
    .await;
    guard.settled = true;

    match result {
        Ok((part, sha256)) => {
            state.set_file_state(session_id, file_id, FileState::Uploaded { part, sha256 });
            no_content()
        }
        Err(e) => {
            if let Some(part) = &guard.part {
                let _ = tokio::fs::remove_file(part).await;
            }
            let status = match e {
                Error::Cancelled => StatusCode::GONE,
                Error::MessageTooLarge => StatusCode::PAYLOAD_TOO_LARGE,
                Error::Protocol(_) | Error::InvalidPath(_) => StatusCode::BAD_REQUEST,
                Error::Timeout => StatusCode::REQUEST_TIMEOUT,
                _ => StatusCode::INTERNAL_SERVER_ERROR,
            };
            if !matches!(e, Error::Cancelled) {
                state.fail_file(session_id, file_id, &e);
            }
            error(status, e.to_string())
        }
    }
}

/// Cleans up if an upload's handler is dropped midway, for example because the sender's
/// connection closed: deletes the partial file and marks the file failed.
struct UploadGuard<'a> {
    state: &'a State,
    session_id: &'a str,
    file_id: &'a str,
    part: Option<PathBuf>,
    settled: bool,
}

impl Drop for UploadGuard<'_> {
    fn drop(&mut self) {
        if self.settled {
            return;
        }
        if let Some(part) = &self.part {
            let _ = std::fs::remove_file(part);
        }
        self.state.fail_file(
            self.session_id,
            self.file_id,
            &Error::Protocol("connection closed during upload".into()),
        );
    }
}

/// Withdraws a pending offer if its handler is dropped before the user decides, for example
/// because the sender went away, so the receiver does not stay busy.
struct OfferGuard<'a> {
    state: &'a State,
    id: &'a str,
    settled: bool,
}

impl Drop for OfferGuard<'_> {
    fn drop(&mut self) {
        if self.settled {
            return;
        }
        let withdrawn = {
            let mut inner = self.state.lock();
            let pending = inner
                .session
                .as_ref()
                .is_some_and(|s| s.id == self.id && !s.accepted);
            if pending {
                inner.session = None;
            }
            pending
        };
        if withdrawn {
            self.state.emit(ReceiverEvent::Cancelled {
                session: self.id.to_owned(),
                by_peer: true,
            });
        }
    }
}

/// Reads and throws away the start of a refused upload before answering.
///
/// Closing a connection with unread request data makes the operating system reset it, and on
/// Windows that reset can reach the sender before the refusal does, so it sees "connection
/// aborted" instead of the real answer. Reading up to [`REFUSED_BODY_LIMIT`] lets small refused
/// uploads get a clean reply; anything larger is cut off as before.
async fn discard_small_body(mut body: Incoming) {
    let drain = async {
        let mut seen = 0usize;
        while let Some(Ok(frame)) = body.frame().await {
            seen += frame.data_ref().map_or(0, Bytes::len);
            if seen > REFUSED_BODY_LIMIT {
                break;
            }
        }
    };
    let _ = tokio::time::timeout(Duration::from_secs(2), drain).await;
}

async fn write_body(
    state: &State,
    session_id: &str,
    file_id: &str,
    file: tokio::fs::File,
    size: u64,
    cancel: &CancellationToken,
    mut body: Incoming,
) -> Result<[u8; 32]> {
    let mut out = BufWriter::with_capacity(WRITE_BUFFER, file);
    let mut hash = digest::Context::new(&digest::SHA256);
    let mut received = 0u64;
    let mut reported = 0u64;
    loop {
        let frame = tokio::select! {
            () = cancel.cancelled() => return Err(Error::Cancelled),
            frame = tokio::time::timeout(UPLOAD_IDLE_TIMEOUT, body.frame()) => frame?,
        };
        let Some(frame) = frame else { break };
        let Ok(data) = frame?.into_data() else {
            continue; // Trailers carry nothing Way2Go uses.
        };
        received += data.len() as u64;
        if received > size {
            return Err(Error::MessageTooLarge);
        }
        hash.update(&data);
        out.write_all(&data).await?;
        if received - reported >= PROGRESS_STEP || received == size {
            reported = received;
            state.emit(ReceiverEvent::Progress {
                session: session_id.to_owned(),
                file_id: file_id.to_owned(),
                received,
                size,
            });
        }
    }
    if received != size {
        return Err(Error::Protocol(format!(
            "expected {size} bytes, got {received}"
        )));
    }
    out.flush().await?;
    out.get_mut().sync_all().await?;
    let mut sha = [0u8; 32];
    sha.copy_from_slice(hash.finish().as_ref());
    Ok(sha)
}

async fn complete(
    state: &State,
    peer: &Authenticated,
    session_id: &str,
    file_id: &str,
    body: Incoming,
) -> Reply {
    let request: CompleteRequest = match read_json(body, MAX_SMALL_BODY).await {
        Ok(r) => r,
        Err(reply) => return reply,
    };
    let uploaded = with_slot(state, peer, session_id, file_id, |session, file_id| {
        let save_dir = session.save_dir.clone();
        let slot = session
            .files
            .get_mut(file_id)
            .expect("checked by with_slot");
        match std::mem::replace(&mut slot.state, FileState::Uploading) {
            FileState::Uploaded { part, sha256 } => Ok((part, sha256, slot.path.clone(), save_dir)),
            other => {
                slot.state = other;
                Err(error(StatusCode::CONFLICT, "file is not uploaded yet"))
            }
        }
    });
    let (part, sha256, path, save_dir) = match uploaded {
        Ok(v) => v,
        Err(reply) => return reply,
    };

    if !equal_secret_bytes(&sha256, &request.sha256) {
        let _ = tokio::fs::remove_file(&part).await;
        state.fail_file(session_id, file_id, &Error::HashMismatch);
        return error(StatusCode::UNPROCESSABLE_ENTITY, "hash mismatch");
    }

    let moved = tokio::task::spawn_blocking(move || -> Result<PathBuf> {
        let dir = create_dirs(&save_dir, &path.dirs)?;
        persist_no_replace(&part, &dir, &path.name).inspect_err(|_| {
            let _ = std::fs::remove_file(&part);
        })
    })
    .await
    .map_err(|_| Error::Cancelled)
    .and_then(|r| r);

    match moved {
        Ok(target) => {
            state.emit(ReceiverEvent::FileReceived {
                session: session_id.to_owned(),
                file_id: file_id.to_owned(),
                path: target,
            });
            state.set_file_state(session_id, file_id, FileState::Done);
            no_content()
        }
        Err(e) => {
            state.fail_file(session_id, file_id, &e);
            error(StatusCode::INTERNAL_SERVER_ERROR, e.to_string())
        }
    }
}

fn equal_secret_bytes(a: &[u8], b: &[u8]) -> bool {
    aws_lc_rs::constant_time::verify_slices_are_equal(a, b).is_ok()
}
