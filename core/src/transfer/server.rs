//! The receiving side: an HTTPS server that asks its user before accepting any file.

use std::collections::{HashMap, HashSet, VecDeque};
use std::io::{Read, Seek, SeekFrom};
use std::net::{IpAddr, SocketAddr};
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex, MutexGuard, PoisonError};
use std::time::{Duration, Instant};

use aws_lc_rs::digest;
use bytes::Bytes;
use http_body_util::{BodyExt, Full, Limited};
use hyper::body::Incoming;
use hyper::header::{CONTENT_LENGTH, CONTENT_TYPE, HeaderMap, HeaderValue};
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

use super::paths::{SafePath, check_collisions, create_dirs, create_unique, remove_stale_parts};
use super::place::{Others, Received, SEARCH_TIME, Saved};
use super::protocol::{
    CompleteRequest, ErrorBody, FEATURE_BATCH, FEATURE_RESUME, FEATURE_SKIP, FEATURE_TEXT,
    FEATURE_VERIFY, FileOffer, InfoResponse, MAX_FILE_ID_LEN, MAX_FILES_PER_OFFER, OfferRequest,
    OfferResponse, OfferText, UPLOAD_COMPLETE, UPLOAD_OFFSET, VerifyRequest, has_feature,
};
use crate::channel::{AUTH_TIMEOUT, Authenticated, SUITE, authenticate_server_within};
use crate::device::{DeviceInfo, clean_name};
use crate::error::{Error, Result};
use crate::identity::{Fingerprint, Identity};
use crate::tls::receiver_config;

mod batch;
mod same;

/// Default for [`ReceiverConfig::handshake_timeout`]. A phone's post-quantum handshake over a
/// busy hotspot takes well under a second; ten is generous and still frees a slot held by a
/// client that connects and says nothing.
pub const HANDSHAKE_TIMEOUT: Duration = Duration::from_secs(10);
/// Default for [`ReceiverConfig::idle_timeout`]. Senders send their next request at once, and
/// keep a connection alive while they hash a large file (see the client).
pub const IDLE_TIMEOUT: Duration = Duration::from_secs(20);
/// Default for [`ReceiverConfig::max_connections_per_ip`]. One sender uses at most 3 upload
/// connections, plus one for the offer or a cancel, plus up to 3 replacements for uploads
/// whose old connections this side has not yet noticed are dead; a scan adds one more.
pub const MAX_CONNECTIONS_PER_IP: usize = 8;
/// Default for [`ReceiverConfig::body_timeout`]. The largest offer (4 MiB) arrives in this time
/// at about 2.3 Mbit/s, slower than any network worth sending files over.
pub const BODY_TIMEOUT: Duration = Duration::from_secs(15);
/// An upload that sends nothing for this long is abandoned.
const UPLOAD_IDLE_TIMEOUT: Duration = Duration::from_secs(30);
/// An accepted session with no upload activity for this long is dropped, unless its sender can
/// resume (see [`ReceiverConfig::resume_window`]). A resumable session idle this long may be
/// replaced by another sender's offer.
const SESSION_IDLE_TIMEOUT: Duration = Duration::from_secs(120);
/// Default for [`ReceiverConfig::resume_window`].
///
/// Ten minutes covers a phone that roams between access points, a hotspot that restarts, or a
/// sending app the system paused in the background, while bounding how long an abandoned
/// session keeps partial files on disk and keeps other senders waiting (they may take over
/// after [`SESSION_IDLE_TIMEOUT`]).
pub const RESUME_WINDOW: Duration = Duration::from_secs(10 * 60);
/// How long a resume check waits for a stalled upload of the same file to stop.
const SUPERSEDE_WAIT: Duration = Duration::from_secs(10);
/// Read size when re-hashing a partial file.
const REHASH_CHUNK: usize = 1 << 20;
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
/// Wrong PINs from all addresses together, within one [`LOCKOUT`] window, before every
/// PIN offer is refused until the window ends. Stops an attacker who rotates addresses from
/// guessing faster than this, at the cost of locking out real senders for up to a minute
/// while an attack goes on.
const MAX_GLOBAL_PIN_FAILURES: u32 = 20;
/// Prompts one address may put on this device's screen without any being accepted, before more
/// are refused for a while. Stops a device from asking over and over until the user gives in or
/// taps the wrong button.
const MAX_PROMPTS: u32 = 5;
/// The same for all addresses together, within one [`LOCKOUT`] window.
const MAX_GLOBAL_PROMPTS: u32 = 20;
/// How long offers are refused after too many wrong PINs or unanswered prompts.
const LOCKOUT: Duration = Duration::from_secs(60);
/// Most addresses an [`AttemptGuard`] remembers; the oldest is forgotten first.
const MAX_GUARD_ENTRIES: usize = 256;
/// Most bytes of a refused upload read before answering, see [`discard_small_body`].
const REFUSED_BODY_LIMIT: usize = 64 * 1024;
/// How long a device that this one is hidden from can still ask what became of its transfer, in case
/// the last answer was lost. A sender tries again for about two minutes, and then some for
/// connecting.
const RECENT_TIME: Duration = Duration::from_secs(3 * 60);
/// Most devices that this applies to at once. There is one transfer and one question at a time.
const MAX_RECENT: usize = 8;
/// Name suffix of files still being received.
pub(crate) const PART_SUFFIX: &str = ".way2go-part";
/// Partial files untouched for this long are left over from a crash and deleted when the
/// receiver starts. Far longer than any live upload or resume window, so a second Way2Go
/// instance saving into the same folder never loses a file it is still receiving.
const STALE_PART_AGE: Duration = Duration::from_secs(60 * 60);
/// Free space kept on the save folder's volume on top of the offered bytes, so a transfer never
/// fills the disk to the last byte (which can break the operating system or other apps).
const SPACE_MARGIN: u64 = 32 << 20;
/// Free space left after a transfer for [`IncomingOffer::ample_space`]. Systems and other apps
/// start to misbehave well before the last [`SPACE_MARGIN`].
const AMPLE_SPACE: u64 = 1 << 30;
/// Allowance per file for file system overhead: a partly used cluster and metadata.
const SPACE_PER_FILE: u64 = 64 << 10;

/// Receiver settings.
#[derive(Clone)]
pub struct ReceiverConfig {
    /// How this device describes itself.
    pub device: DeviceInfo,
    /// Folder that received files go in, such as `Downloads/Way2Go`.
    pub save_dir: PathBuf,
    /// Folders no received file may go in, nor anywhere inside them, even if the save folder is
    /// or holds one: above all the folder the program itself runs from. A save folder further
    /// inside one is allowed. Empty by default.
    pub protected_dirs: Vec<PathBuf>,
    /// If set, senders must include this PIN in their offer.
    pub pin: Option<String>,
    /// If set, only these devices may ask to send files. Every other device is refused before
    /// its offer is read or anything about this device is checked, and without a prompt.
    pub only_from: Option<HashSet<Fingerprint>>,
    /// If set, this device is hidden: only these devices get an answer at all. Every other
    /// connection is closed before this device has said who it is. See
    /// [`Receiver::set_visible_to`] for transfers under way.
    pub visible_to: Option<HashSet<Fingerprint>>,
    /// How long the user has to accept an offer before it counts as declined. Also how long
    /// the sender's user has to compare codes before that.
    pub decision_timeout: Duration,
    /// Most connections served at once.
    pub max_connections: usize,
    /// Most connections served at once for one IP address, so one device cannot take every
    /// slot. Connections over the limit are closed straight away.
    pub max_connections_per_ip: usize,
    /// Time a new connection has for the TLS handshake, and then again for channel binding.
    pub handshake_timeout: Duration,
    /// A connection that sends no new request for this long after its last answer is closed.
    pub idle_timeout: Duration,
    /// Time the whole body of a JSON request (an offer, a file's hash) has to arrive. Uploads
    /// have their own limit.
    pub body_timeout: Duration,
    /// Offer resume to senders that support it: an interrupted upload is kept so the same
    /// sender can continue it. On by default.
    pub resume: bool,
    /// How long after its last activity an interrupted session waits for its sender to resume
    /// before it is dropped and its partial files deleted.
    pub resume_window: Duration,
    /// Offer to take many small files in one request to senders that support it. On by default.
    pub batch: bool,
    /// Tell senders the user has verified ([`IncomingOffer::accept_trusted`]) which files need not
    /// be sent because they are here already. On by default.
    pub skip: bool,
    /// How long to look for a copy of a file that a sender the user has not verified has sent, on
    /// top of the time to read it. Such a sender always waits that long, so that the wait does not
    /// tell what is here. A disk that is slower gives the file a numbered copy.
    pub search_time: Duration,
}

/// Leaves the PIN out, so that no log can hold it.
impl std::fmt::Debug for ReceiverConfig {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("ReceiverConfig")
            .field("device", &self.device)
            .field("save_dir", &self.save_dir)
            .field("pin_set", &self.pin.is_some())
            .finish_non_exhaustive()
    }
}

impl ReceiverConfig {
    /// Default settings for `device`, saving into `save_dir`.
    #[must_use]
    pub fn new(device: DeviceInfo, save_dir: impl Into<PathBuf>) -> Self {
        Self {
            device,
            save_dir: save_dir.into(),
            protected_dirs: Vec::new(),
            pin: None,
            only_from: None,
            visible_to: None,
            decision_timeout: Duration::from_secs(120),
            max_connections: 32,
            max_connections_per_ip: MAX_CONNECTIONS_PER_IP,
            handshake_timeout: HANDSHAKE_TIMEOUT,
            idle_timeout: IDLE_TIMEOUT,
            body_timeout: BODY_TIMEOUT,
            resume: true,
            resume_window: RESUME_WINDOW,
            batch: true,
            skip: true,
            search_time: SEARCH_TIME,
        }
    }
}

/// Things the receiving app shows or decides.
#[derive(Debug)]
pub enum ReceiverEvent {
    /// Someone wants to send files, and their user is comparing codes first. Show the code: the
    /// sender's user confirms that it matches before the file list is sent. An
    /// [`ReceiverEvent::Offer`] with the same session id follows, or
    /// [`ReceiverEvent::Cancelled`]. [`Receiver::decline`] refuses it.
    Verifying {
        /// Session id.
        session: String,
        /// The sender's proven fingerprint.
        peer: Fingerprint,
        /// The code both screens show.
        verification_code: String,
        /// How the sender describes itself. Only the fingerprint is proven.
        sender: DeviceInfo,
    },
    /// Someone wants to send files or text. Call [`IncomingOffer::accept`] or
    /// [`IncomingOffer::decline`]; dropping it declines.
    Offer(IncomingOffer),
    /// The text of an offer the user accepted. It was all there was to send: no other event follows
    /// for this session, and the receiver is free again.
    TextReceived {
        /// Session id.
        session: String,
        /// The text as it was sent. Make it safe to show with [`crate::plain_text::readable`].
        text: OfferText,
    },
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
        /// This device had the very same file under that name already, so there is no second copy.
        already_there: bool,
    },
    /// The sender's connection dropped during a file. Its data so far is kept for the resume
    /// window; progress continues if the sender comes back, otherwise the session ends with
    /// [`ReceiverEvent::Cancelled`]. Only for senders that can resume.
    Interrupted {
        /// Session id.
        session: String,
        /// File id from the offer.
        file_id: String,
    },
    /// The sender came back for an [`ReceiverEvent::Interrupted`] file and is continuing it
    /// where it stopped. Progress follows once the kept data has been checked.
    Resumed {
        /// Session id.
        session: String,
        /// File id from the offer.
        file_id: String,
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
    /// Files on offer, with checked names. Empty if this offers text.
    pub files: Vec<FileOffer>,
    /// If this offers text, how many characters it has. The text itself follows once the user has
    /// accepted ([`ReceiverEvent::TextReceived`]), so it cannot end up on screen before.
    pub text_chars: Option<usize>,
    /// Whether the save folder has room for the files. If not, accepting cannot work: either
    /// answer tells the sender that there is not enough space. The sender learns that only from
    /// the user's answer, so it cannot measure free space on its own.
    pub enough_space: bool,
    /// Whether plenty of room (1 GiB) is left after the files. If not, nobody should accept without
    /// the user: a device could otherwise fill this one up while nobody is looking.
    pub ample_space: bool,
    reply: oneshot::Sender<Answer>,
}

/// The user's answer to an offer.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Answer {
    Accept { trusted: bool },
    Decline,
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
    ///
    /// The sender counts as a stranger: on Windows its files get the Mark of the Web, and it does
    /// not learn which of them this device has already. See [`IncomingOffer::accept_trusted`].
    pub fn accept(self) {
        let _ = self.reply.send(Answer::Accept { trusted: false });
    }

    /// Accepts the offer of a device the user has verified, whose fingerprint is
    /// [`IncomingOffer::peer`].
    pub fn accept_trusted(self) {
        let _ = self.reply.send(Answer::Accept { trusted: true });
    }

    /// Declines the offer; the sender gets `403`.
    pub fn decline(self) {
        let _ = self.reply.send(Answer::Decline);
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
        // A session cannot go on, or be resumed, once the server is gone: delete its partial
        // files (an upload still running deletes its own when it sees the cancel) and tell the
        // app, which would otherwise show the transfer as running.
        let (session, prompt) = {
            let mut inner = self.state.lock();
            (inner.session.take(), inner.prompt.take())
        };
        let ended = session.map(discard).into_iter().chain(prompt.map(|p| p.id));
        for session in ended {
            self.state.emit(ReceiverEvent::Cancelled {
                session,
                by_peer: false,
            });
        }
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
        let acceptor = TlsAcceptor::from(receiver_config()?);
        let (events, event_rx) = mpsc::unbounded_channel();
        let limits = Limits {
            total: Arc::new(Semaphore::new(config.max_connections.max(1))),
            per_ip: Arc::default(),
            max_per_ip: config.max_connections_per_ip.max(1),
            handshake: config.handshake_timeout,
            idle: config.idle_timeout,
        };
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
            limits,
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

    /// Refuses a sender whose user is still comparing codes ([`ReceiverEvent::Verifying`]). Its
    /// next request is told "declined". Returns `false` if it is no longer at that step.
    #[allow(clippy::must_use_candidate)] // Callers may not care whether it was waiting.
    pub fn decline(&self, session: &str) -> bool {
        self.state
            .lock()
            .end_prompt(|p| p.id == session && p.verifying)
            .is_some()
    }

    /// Changes which devices may ask to send files; see [`ReceiverConfig::only_from`]. A
    /// transfer already accepted goes on.
    pub fn set_only_from(&self, only_from: Option<HashSet<Fingerprint>>) {
        self.state
            .config
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .only_from = only_from;
    }

    /// Changes who this device answers; see [`ReceiverConfig::visible_to`]. This holds for every
    /// connection from now on, and for the next request on those already open, which is cut off
    /// without an answer.
    ///
    /// A device that has a transfer running, or a question on this device's screen, is not cut off
    /// until that has ended: it knows this device already, and its user is waiting. For three
    /// minutes after that it can still ask what became of it, and nothing else, because the last
    /// answer may have been lost.
    pub fn set_visible_to(&self, visible_to: Option<HashSet<Fingerprint>>) {
        self.state
            .config
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .visible_to = visible_to;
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

struct Inner {
    /// The accepted transfer. Way2Go receives one at a time; other senders get `409 Busy`.
    session: Option<Session>,
    /// The sender this device's user is being asked about, if any. Also one at a time. It can
    /// stand next to a stalled `session`, which it replaces only once the user accepts.
    prompt: Option<Prompt>,
    /// The last session that finished, so a sender whose final `complete` answer was lost can
    /// still learn that its file was saved.
    finished: Option<Finished>,
    /// Whose session or prompt ended lately, the last one at the back.
    recent: VecDeque<(Fingerprint, Instant)>,
    /// How many connections each device has open. Not more devices than connections.
    connected: HashMap<Fingerprint, usize>,
    /// Wrong PINs.
    pins: AttemptGuard,
    /// Prompts shown and not accepted.
    prompts: AttemptGuard,
}

impl Default for Inner {
    fn default() -> Self {
        Self {
            session: None,
            prompt: None,
            finished: None,
            recent: VecDeque::new(),
            connected: HashMap::new(),
            pins: AttemptGuard::new(MAX_PIN_FAILURES, MAX_GLOBAL_PIN_FAILURES),
            prompts: AttemptGuard::new(MAX_PROMPTS, MAX_GLOBAL_PROMPTS),
        }
    }
}

impl Inner {
    /// Takes the prompt down if it is one that `ended` picks. Its sender may still ask what became
    /// of it.
    fn end_prompt(&mut self, ended: impl FnOnce(&Prompt) -> bool) -> Option<Prompt> {
        let prompt = self.prompt.take_if(|p| ended(p))?;
        self.remember(prompt.peer);
        Some(prompt)
    }

    /// The same for the session.
    fn end_session(&mut self, ended: impl FnOnce(&Session) -> bool) -> Option<Session> {
        let session = self.session.take_if(|s| ended(s))?;
        self.remember(session.peer);
        Some(session)
    }

    fn remember(&mut self, peer: Fingerprint) {
        self.recent.retain(|(known, _)| *known != peer);
        if self.recent.len() >= MAX_RECENT {
            self.recent.pop_front();
        }
        self.recent.push_back((peer, Instant::now()));
    }

    fn is_recent(&self, peer: &Fingerprint) -> bool {
        self.recent
            .iter()
            .any(|(known, at)| known == peer && at.elapsed() < RECENT_TIME)
    }
}

/// How this device treats another one while it is hidden.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Standing {
    /// It gets every answer: this device is not hidden from it, or they have something under way.
    Known,
    /// They had something under way a moment ago. It is told what became of that, and nothing else.
    Recent,
}

/// A question on this device's screen: a sender comparing codes, then its offer.
struct Prompt {
    /// Becomes the session id if the user accepts.
    id: String,
    /// Whose question it is.
    peer: Fingerprint,
    /// When this step started.
    since: Instant,
    /// The sender's user is still comparing codes; no offer has arrived.
    verifying: bool,
}

struct Session {
    id: String,
    peer: Fingerprint,
    /// The save folder when the offer arrived, so a settings change mid-transfer does not
    /// split one transfer across two folders.
    save_dir: PathBuf,
    resume_window: Duration,
    agreed: Agreed,
    /// The user has verified this sender.
    trusted: bool,
    last_activity: Instant,
    cancel: CancellationToken,
    files: HashMap<String, FileSlot>,
    others: Arc<Others>,
    /// Files that are neither saved nor failed. Counted, because looking through all of them
    /// after each one takes ever longer the more there are.
    open_files: usize,
    /// The sender may have given up: the connection dropped during a request, or no connection of
    /// its is left, and there was no request about this session since. Needed because not every
    /// request that breaks off leaves a file [`FileState::Interrupted`].
    sender_lost: bool,
}

impl Session {
    /// Whether an upload or resume check is running for any file. One that was told to stop, or
    /// whose sender is gone, does not count: it only has what it received left to save.
    fn busy(&self) -> bool {
        self.files
            .values()
            .any(|f| matches!(&f.state, FileState::Busy { stop } if !stop.is_cancelled()))
    }

    /// How long this session may sit idle before it is dropped.
    fn idle_limit(&self) -> Duration {
        if self.agreed.resumable {
            self.resume_window
        } else {
            SESSION_IDLE_TIMEOUT
        }
    }
}

/// A finished session, kept for the resume window. Holds no files.
struct Finished {
    id: String,
    peer: Fingerprint,
    at: Instant,
    window: Duration,
    /// Token, size and SHA-256 of each saved file, by file id.
    saved: HashMap<String, (String, u64, [u8; 32])>,
}

struct FileSlot {
    offer: FileOffer,
    path: SafePath,
    token: String,
    state: FileState,
    /// The sender was told that this file may be here already, and has not asked about it yet.
    have: bool,
}

enum FileState {
    Pending,
    /// An upload or a resume check is running. Cancelling `stop` makes a running upload end as
    /// interrupted, so a sender that reconnects need not wait for the old connection to time out.
    Busy {
        stop: CancellationToken,
    },
    /// The connection dropped mid-upload; waiting for the sender to resume.
    Interrupted(Partial),
    /// Every byte arrived; waiting for the sender's hash.
    Uploaded {
        part: PathBuf,
        sha256: [u8; 32],
    },
    /// Saved.
    Done {
        sha256: [u8; 32],
    },
    Failed,
}

impl FileState {
    /// The file has its outcome: saved or failed.
    fn settled(&self) -> bool {
        matches!(self, Self::Done { .. } | Self::Failed)
    }
}

/// The bytes of an interrupted upload. The file stays open so it is never reopened by path.
struct Partial {
    part: PathBuf,
    file: std::fs::File,
}

/// Deletes the partial file a file state holds, if any.
fn remove_part(state: FileState) {
    match state {
        FileState::Interrupted(partial) => {
            drop(partial.file);
            let _ = std::fs::remove_file(&partial.part);
        }
        FileState::Uploaded { part, .. } => {
            let _ = std::fs::remove_file(&part);
        }
        _ => {}
    }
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
    /// that peer's session is cancelled. Without, `id` may also be a prompt, which is taken down.
    fn cancel_session(&self, id: &str, peer: Option<Fingerprint>, by_peer: bool) -> bool {
        let session = {
            let mut inner = self.lock();
            if peer.is_none() && inner.end_prompt(|p| p.id == id).is_some() {
                None
            } else if let Some(session) =
                inner.end_session(|s| s.id == id && peer.is_none_or(|p| p == s.peer))
            {
                Some(session)
            } else {
                return false;
            }
        };
        session.map(discard);
        self.emit(ReceiverEvent::Cancelled {
            session: id.to_owned(),
            by_peer,
        });
        true
    }

    /// Takes down the prompt `id` because its sender is gone, unless it was answered already.
    fn withdraw_prompt(&self, id: &str) {
        let withdrawn = self.lock().end_prompt(|p| p.id == id).is_some();
        if withdrawn {
            self.emit(ReceiverEvent::Cancelled {
                session: id.to_owned(),
                by_peer: true,
            });
        }
    }

    /// Whether `peer` may ask to send files at all.
    fn allows(&self, peer: &Fingerprint) -> bool {
        self.config
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .only_from
            .as_ref()
            .is_none_or(|allowed| allowed.contains(peer))
    }

    /// Refuses `peer` if this device is hidden from it; see [`Receiver::set_visible_to`]. `peer`
    /// must be proven, and `None` is a client that cannot prove anything. One that is refused must
    /// not get any answer, not even an error.
    fn standing(&self, peer: Option<&Fingerprint>) -> Result<Standing> {
        let visible = self
            .config
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .visible_to
            .as_ref()
            .is_none_or(|visible_to| peer.is_some_and(|peer| visible_to.contains(peer)));
        if visible {
            return Ok(Standing::Known);
        }
        let hidden = || Error::Protocol("hidden from this device".into());
        let peer = peer.ok_or_else(hidden)?;
        let inner = self.lock();
        if inner.session.as_ref().is_some_and(|s| s.peer == *peer)
            || inner.prompt.as_ref().is_some_and(|p| p.peer == *peer)
        {
            Ok(Standing::Known)
        } else if inner.is_recent(peer) {
            Ok(Standing::Recent)
        } else {
            Err(hidden())
        }
    }

    /// Takes down a code comparison that nobody finished in time.
    fn expire_prompt(&self) {
        let limit = self
            .config
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .decision_timeout;
        let expired = self
            .lock()
            .end_prompt(|p| p.verifying && p.since.elapsed() > limit);
        if let Some(prompt) = expired {
            self.emit(ReceiverEvent::Cancelled {
                session: prompt.id,
                by_peer: false,
            });
        }
    }

    /// Drops a session whose sender has gone quiet for longer than it may, and forgets an old
    /// finished session.
    fn expire_idle_session(&self) {
        let expired = {
            let mut inner = self.lock();
            if inner
                .finished
                .as_ref()
                .is_some_and(|f| f.at.elapsed() > f.window)
            {
                inner.finished = None;
            }
            // The time first: this runs for every request, and `busy` looks at every file.
            inner.end_session(|s| s.last_activity.elapsed() > s.idle_limit() && !s.busy())
        };
        if let Some(session) = expired {
            let id = discard(session);
            self.emit(ReceiverEvent::Cancelled {
                session: id,
                by_peer: true,
            });
        }
    }

    /// Stores a file's new state, updates activity and ends the session once every file has
    /// an outcome. If the session is gone, hands the state back so the caller can delete its
    /// partial file.
    fn set_file_state(
        &self,
        session_id: &str,
        file_id: &str,
        state: FileState,
    ) -> std::result::Result<(), FileState> {
        let finished = {
            let mut inner = self.lock();
            let Some(session) = inner.session.as_mut().filter(|s| s.id == session_id) else {
                return Err(state);
            };
            session.last_activity = Instant::now();
            let Some(slot) = session.files.get_mut(file_id) else {
                return Err(state);
            };
            if state.settled() && !slot.state.settled() {
                session.open_files -= 1;
            }
            slot.state = state;
            let done = session.open_files == 0;
            if done {
                let session = inner.end_session(|_| true).expect("checked above");
                inner.finished = session.agreed.resumable.then(|| Finished {
                    peer: session.peer,
                    at: Instant::now(),
                    window: session.resume_window,
                    saved: session
                        .files
                        .into_iter()
                        .filter_map(|(id, slot)| match slot.state {
                            FileState::Done { sha256 } => {
                                Some((id, (slot.token, slot.offer.size, sha256)))
                            }
                            _ => None,
                        })
                        .collect(),
                    id: session.id,
                });
            }
            done
        };
        if finished {
            self.emit(ReceiverEvent::Finished {
                session: session_id.to_owned(),
            });
        }
        Ok(())
    }

    /// Like [`State::set_file_state`], but deletes the partial file if the session is gone.
    fn settle(&self, session_id: &str, file_id: &str, state: FileState) {
        if let Err(state) = self.set_file_state(session_id, file_id, state) {
            remove_part(state);
        }
    }

    /// Reports a file as received and marks it saved.
    fn file_saved(&self, session_id: &str, file_id: &str, saved: Saved, sha256: [u8; 32]) {
        self.emit(ReceiverEvent::FileReceived {
            session: session_id.to_owned(),
            file_id: file_id.to_owned(),
            path: saved.path,
            already_there: saved.already_there,
        });
        self.settle(session_id, file_id, FileState::Done { sha256 });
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
        self.settle(session_id, file_id, FileState::Failed);
    }
}

/// Deletes partial files left behind by a crash in `dir`, in the background.
fn sweep_stale_parts(runtime: &tokio::runtime::Handle, dir: PathBuf) {
    runtime.spawn_blocking(move || remove_stale_parts(&dir, PART_SUFFIX, STALE_PART_AGE));
}

/// Stops a session's uploads and deletes the partial files it holds. Uploads still running
/// delete their own files when they notice. Returns the session id.
fn discard(session: Session) -> String {
    session.cancel.cancel();
    for (_, slot) in session.files {
        remove_part(slot.state);
    }
    session.id
}

/// Connection limits and timeouts, fixed when the receiver starts.
pub(crate) struct Limits {
    pub(crate) total: Arc<Semaphore>,
    pub(crate) per_ip: Arc<Mutex<HashMap<IpAddr, usize>>>,
    pub(crate) max_per_ip: usize,
    pub(crate) handshake: Duration,
    pub(crate) idle: Duration,
}

/// One connection counted against its address; the count drops when this does.
pub(crate) struct IpSlot {
    per_ip: Arc<Mutex<HashMap<IpAddr, usize>>>,
    ip: IpAddr,
}

impl Limits {
    /// Takes a slot for a connection from `ip`, or `None` if that address has too many.
    pub(crate) fn take(&self, ip: IpAddr) -> Option<IpSlot> {
        let mut counts = self.per_ip.lock().unwrap_or_else(PoisonError::into_inner);
        let count = counts.entry(ip).or_insert(0);
        if *count >= self.max_per_ip {
            return None;
        }
        *count += 1;
        Some(IpSlot {
            per_ip: self.per_ip.clone(),
            ip,
        })
    }
}

impl Drop for IpSlot {
    fn drop(&mut self) {
        let mut counts = self.per_ip.lock().unwrap_or_else(PoisonError::into_inner);
        if let Some(count) = counts.get_mut(&self.ip) {
            *count = count.saturating_sub(1);
            if *count == 0 {
                counts.remove(&self.ip);
            }
        }
    }
}

async fn accept_loop(
    listener: TcpListener,
    acceptor: TlsAcceptor,
    state: Arc<State>,
    limits: Limits,
    shutdown: CancellationToken,
) {
    let mut sweep = tokio::time::interval(Duration::from_secs(5));
    loop {
        let accepted = tokio::select! {
            () = shutdown.cancelled() => return,
            _ = sweep.tick() => {
                state.expire_idle_session();
                state.expire_prompt();
                continue;
            }
            accepted = listener.accept() => accepted,
        };
        let Ok((tcp, remote)) = accepted else {
            // Usually "too many open files"; back off briefly instead of spinning.
            tokio::time::sleep(Duration::from_millis(50)).await;
            continue;
        };
        // Over either limit: close it at once. The address limit comes first, so one device
        // at its limit does not use up global slots.
        let Some(slot) = limits.take(remote.ip()) else {
            continue;
        };
        let Ok(permit) = limits.total.clone().try_acquire_owned() else {
            continue;
        };
        let acceptor = acceptor.clone();
        let state = state.clone();
        let shutdown = shutdown.clone();
        let timeouts = (limits.handshake, limits.idle);
        tokio::spawn(async move {
            // Way2Go is for nearby devices. A phone on mobile data or a PC without a router can be
            // reachable from the whole internet; nobody there learns anything about this device.
            if !crate::net::is_nearby(remote.ip()) {
                return;
            }
            tokio::select! {
                () = shutdown.cancelled() => {}
                _ = serve_connection(tcp, remote, acceptor, state, timeouts) => {}
            }
            drop(permit);
            drop(slot);
        });
    }
}

/// One authenticated connection.
struct Client {
    peer: Authenticated,
    ip: IpAddr,
    /// The prompt this connection's `verify` request opened, until its offer takes it over. If
    /// that prompt is gone, the user refused this connection.
    verifying: Mutex<Option<String>>,
}

impl Client {
    fn verifying(&self) -> MutexGuard<'_, Option<String>> {
        self.verifying
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
    }
}

/// Counts a connection while it is open. When it ends, takes down its code comparison and, if it was
/// the last one of the device that is sending, notes that the sender may have given up.
struct ClientGuard {
    state: Arc<State>,
    client: Arc<Client>,
}

impl ClientGuard {
    fn new(state: Arc<State>, client: Arc<Client>) -> Self {
        let peer = client.peer.peer_fingerprint;
        *state.lock().connected.entry(peer).or_insert(0) += 1;
        Self { state, client }
    }
}

impl Drop for ClientGuard {
    fn drop(&mut self) {
        let verifying = self.client.verifying().take();
        if let Some(id) = verifying {
            self.state.withdraw_prompt(&id);
        }
        let peer = self.client.peer.peer_fingerprint;
        let mut inner = self.state.lock();
        if let Some(count) = inner.connected.get_mut(&peer) {
            *count -= 1;
            if *count > 0 {
                return;
            }
        }
        inner.connected.remove(&peer);
        if let Some(session) = inner.session.as_mut().filter(|s| s.peer == peer) {
            session.sender_lost = true;
        }
    }
}

/// Serves one connection: TLS within `handshake`, channel binding within `handshake` again
/// (and never longer than the channel's own limit), then requests until the client goes quiet
/// for `idle`.
async fn serve_connection(
    tcp: TcpStream,
    remote: SocketAddr,
    acceptor: TlsAcceptor,
    state: Arc<State>,
    (handshake, idle): (Duration, Duration),
) -> Result<()> {
    tcp.set_nodelay(true)?;
    let mut tls = tokio::time::timeout(handshake, acceptor.accept(tcp)).await??;
    let peer = authenticate_server_within(
        &mut tls,
        &state.identity,
        |peer| state.standing(peer).map(drop),
        handshake.min(AUTH_TIMEOUT),
    )
    .await?;
    let client = Arc::new(Client {
        peer,
        ip: remote.ip(),
        verifying: Mutex::new(None),
    });
    let _guard = ClientGuard::new(state.clone(), client.clone());
    let service = service_fn(move |req| {
        let state = state.clone();
        let client = client.clone();
        async move {
            // Again for every request: this device may have been hidden since. An error closes the
            // connection without an answer.
            if state.standing(Some(&client.peer.peer_fingerprint))? == Standing::Recent {
                return after_the_end(&state, &client, req).await;
            }
            Ok::<_, Error>(route(&state, &client, req).await)
        }
    });
    // hyper starts this timer whenever it waits for a request head, so it bounds both a slow
    // request head and the idle time between requests on a kept-alive connection.
    http1::Builder::new()
        .timer(TokioTimer::new())
        .header_read_timeout(idle)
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

/// Adds `Upload-Offset: offset` to a reply.
fn with_offset(mut reply: Reply, offset: u64) -> Reply {
    reply
        .headers_mut()
        .insert(UPLOAD_OFFSET, HeaderValue::from(offset));
    reply
}

/// `200` with `Upload-Offset`, the answer to a resume check, and `Upload-Complete: ?1` once
/// every byte is held and only the hash is missing.
fn offset_reply(offset: u64, complete: bool) -> Reply {
    let mut response = Response::new(Full::new(Bytes::new()));
    *response.status_mut() = StatusCode::OK;
    response.headers_mut().insert(
        UPLOAD_COMPLETE,
        HeaderValue::from_static(if complete { "?1" } else { "?0" }),
    );
    with_offset(response, offset)
}

/// `416`: an upload must start exactly where the receiver's data ends.
fn offset_mismatch(have: u64) -> Reply {
    with_offset(
        error(
            StatusCode::RANGE_NOT_SATISFIABLE,
            "upload must start at the received length",
        ),
        have,
    )
}

async fn route(state: &Arc<State>, client: &Client, req: Request<Incoming>) -> Reply {
    let peer = &client.peer;
    let path = req.uri().path().to_owned();
    let segments: Vec<&str> = path
        .strip_prefix("/api/v1/")
        .map(|p| p.split('/').collect())
        .unwrap_or_default();
    match (req.method().clone(), segments.as_slice()) {
        (Method::GET, ["info"]) => info(state),
        (Method::POST, ["verify"]) => verify(state, client, req).await,
        (Method::POST, ["transfers"]) => offer(state, client, req).await,
        (Method::PUT, ["transfers", session, "files", file]) => {
            let token = query_param(req.uri().query(), "token").unwrap_or_default();
            let (session, file) = ((*session).to_owned(), (*file).to_owned());
            let start = match upload_start(req.headers()) {
                Ok(start) => start,
                Err(reply) => {
                    discard_small_body(req.into_body()).await;
                    return reply;
                }
            };
            upload(state, peer, &session, &file, &token, start, req.into_body()).await
        }
        (Method::HEAD, ["transfers", session, "files", file]) => {
            let token = query_param(req.uri().query(), "token").unwrap_or_default();
            received(state, peer, session, file, &token).await
        }
        (Method::POST, ["transfers", session, "files", file, "complete"]) => {
            let (session, file) = ((*session).to_owned(), (*file).to_owned());
            complete(state, peer, &session, &file, req.into_body()).await
        }
        (Method::POST, ["transfers", session, "batch"]) => {
            let session = (*session).to_owned();
            batch::batch(state, peer, &session, req).await
        }
        (Method::POST, ["transfers", session, "same"]) => {
            let session = (*session).to_owned();
            same::same(state, peer, &session, req.into_body()).await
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

/// Answers a device that this one is hidden from and that had a transfer or a question here until a
/// moment ago. It can ask about that, and is cut off if it wants anything else.
async fn after_the_end(
    state: &Arc<State>,
    client: &Client,
    req: Request<Incoming>,
) -> Result<Reply> {
    let path = req.uri().path();
    if path.starts_with("/api/v1/transfers/") {
        return Ok(route(state, client, req).await);
    }
    // The question that this connection opened is gone, so its answer was no. Anything else, such
    // as a new offer, comes from someone who should find nobody here.
    let refused =
        client.verifying().is_some() && matches!(path, "/api/v1/verify" | "/api/v1/transfers");
    if !refused {
        return Err(Error::Protocol("hidden from this device".into()));
    }
    discard_small_body(req.into_body()).await;
    Ok(declined())
}

fn query_param(query: Option<&str>, key: &str) -> Option<String> {
    query?
        .split('&')
        .filter_map(|pair| pair.split_once('='))
        .find(|(k, _)| *k == key)
        .map(|(_, v)| v.to_owned())
}

/// Where an upload starts and how long its body says it is.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
struct UploadStart {
    /// `Upload-Offset`, if given (resuming senders only).
    offset: Option<u64>,
    /// `Content-Length`, if given.
    length: Option<u64>,
}

/// Parses a header holding a decimal byte count. Missing is `None`; repeated, empty, signed,
/// overlong or non-numeric values are refused.
fn count_header(headers: &HeaderMap, name: &str) -> std::result::Result<Option<u64>, Reply> {
    let mut values = headers.get_all(name).iter();
    let Some(value) = values.next() else {
        return Ok(None);
    };
    let bad = || error(StatusCode::BAD_REQUEST, format!("bad {name} header"));
    if values.next().is_some() {
        return Err(bad());
    }
    let bytes = value.as_bytes();
    if bytes.is_empty() || bytes.len() > 20 || !bytes.iter().all(u8::is_ascii_digit) {
        return Err(bad());
    }
    std::str::from_utf8(bytes)
        .ok()
        .and_then(|s| s.parse().ok())
        .map(Some)
        .ok_or_else(bad)
}

fn upload_start(headers: &HeaderMap) -> std::result::Result<UploadStart, Reply> {
    Ok(UploadStart {
        offset: count_header(headers, UPLOAD_OFFSET)?,
        length: count_header(headers, CONTENT_LENGTH.as_str())?,
    })
}

/// Features this receiver supports.
fn features(config: &ReceiverConfig) -> Vec<String> {
    let mut features = vec![FEATURE_VERIFY.to_owned(), FEATURE_TEXT.to_owned()];
    if config.resume {
        features.push(FEATURE_RESUME.to_owned());
    }
    if config.batch {
        features.push(FEATURE_BATCH.to_owned());
    }
    if config.skip {
        features.push(FEATURE_SKIP.to_owned());
    }
    features
}

fn info(state: &State) -> Reply {
    let config = state.config();
    json(
        StatusCode::OK,
        &InfoResponse {
            v: crate::PROTOCOL_VERSION,
            suite: SUITE.to_owned(),
            features: features(&config),
            device: config.device,
            fingerprint: state.identity.fingerprint(),
            version: env!("CARGO_PKG_VERSION").to_owned(),
        },
    )
}

/// Reads a JSON body of at most `limit` bytes that must arrive completely within `time`, so a
/// client that trickles it in cannot hold the connection's slot.
async fn read_json<T: DeserializeOwned>(
    body: Incoming,
    limit: usize,
    time: Duration,
) -> std::result::Result<T, Reply> {
    let bytes = tokio::time::timeout(time, Limited::new(body, limit).collect())
        .await
        .map_err(|_| error(StatusCode::REQUEST_TIMEOUT, "body took too long"))?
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

/// Compares two secrets (a PIN, a token) in constant time. Both are hashed first, so neither
/// the comparison's time nor its early exit on a length difference reveals the secret's length.
pub(crate) fn equal_secret(a: &str, b: &str) -> bool {
    let a = digest::digest(&digest::SHA256, a.as_bytes());
    let b = digest::digest(&digest::SHA256, b.as_bytes());
    aws_lc_rs::constant_time::verify_slices_are_equal(a.as_ref(), b.as_ref()).is_ok()
}

/// The files of an offer that passed every check.
#[derive(Default)]
struct CheckedFiles {
    files: Vec<(FileOffer, SafePath)>,
    others: Others,
}

/// Checks every file in an offer and pairs it with its safe path. An offer of text, which was
/// checked while reading it, must have none.
fn check_offer(files: &[FileOffer], is_text: bool) -> Result<CheckedFiles> {
    if is_text {
        return if files.is_empty() {
            Ok(CheckedFiles::default())
        } else {
            Err(Error::Protocol(
                "offer must be files or text, not both".into(),
            ))
        };
    }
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
    Ok(CheckedFiles {
        others: Others::new(out.iter().map(|(_, path)| path)),
        files: out,
    })
}

/// Bytes the save folder's volume must have free to take `files`.
fn space_needed<'a>(files: impl Iterator<Item = &'a FileOffer>) -> u64 {
    files.fold(SPACE_MARGIN, |sum, f| {
        sum.saturating_add(f.size).saturating_add(SPACE_PER_FILE)
    })
}

/// How much room the save folder's volume has for the files of an offer.
#[derive(Debug, Clone, Copy)]
struct Room {
    /// See [`IncomingOffer::enough_space`].
    enough: bool,
    /// See [`IncomingOffer::ample_space`].
    ample: bool,
}

/// Whether the save folder's volume has room for `needed` bytes. Also recreates the save folder
/// if it went missing, and refuses the offer if it cannot.
async fn check_free_space(dir: PathBuf, needed: u64) -> std::result::Result<Room, Reply> {
    let available = tokio::task::spawn_blocking(move || -> std::io::Result<u64> {
        std::fs::create_dir_all(&dir)?;
        fs4::available_space(&dir)
    })
    .await;
    match available {
        Ok(Ok(available)) => Ok(Room {
            enough: available >= needed,
            ample: available >= needed.saturating_add(AMPLE_SPACE),
        }),
        _ => Err(error(
            StatusCode::INTERNAL_SERVER_ERROR,
            "the save folder is not available",
        )),
    }
}

/// Returns an error reply if the PIN is missing or wrong, and counts failures.
fn check_pin(state: &State, ip: IpAddr, given: Option<&str>) -> Option<Reply> {
    let expected = state.config().pin?;
    let mut inner = state.lock();
    let now = Instant::now();
    if inner.pins.locked(ip, now) {
        return Some(error(StatusCode::TOO_MANY_REQUESTS, "too many wrong PINs"));
    }
    match given {
        Some(pin) if equal_secret(pin, &expected) => {
            inner.pins.succeeded(ip);
            None
        }
        Some(_) => {
            inner.pins.count(ip, now);
            Some(error(StatusCode::UNAUTHORIZED, "wrong PIN"))
        }
        None => Some(error(StatusCode::UNAUTHORIZED, "PIN required")),
    }
}

/// Counts unwelcome attempts (wrong PINs, prompts nobody accepted) per address and overall, with
/// bounded memory.
pub(crate) struct AttemptGuard {
    /// Attempts from one address before it is locked out.
    max_per_ip: u32,
    /// Attempts from all addresses together before everyone is.
    max_global: u32,
    /// Attempts and the time of the last one, per address. At most [`MAX_GUARD_ENTRIES`].
    by_ip: HashMap<IpAddr, (u32, Instant)>,
    /// Attempts from every address since the time the first of them arrived.
    global: Option<(u32, Instant)>,
}

impl AttemptGuard {
    pub(crate) fn new(max_per_ip: u32, max_global: u32) -> Self {
        Self {
            max_per_ip,
            max_global,
            by_ip: HashMap::new(),
            global: None,
        }
    }

    /// Whether `ip` is locked out now. Also forgets expired attempts.
    pub(crate) fn locked(&mut self, ip: IpAddr, now: Instant) -> bool {
        self.by_ip
            .retain(|_, (_, last)| now.duration_since(*last) < LOCKOUT);
        if self
            .global
            .is_some_and(|(_, since)| now.duration_since(since) >= LOCKOUT)
        {
            self.global = None;
        }
        self.global
            .is_some_and(|(count, _)| count >= self.max_global)
            || self
                .by_ip
                .get(&ip)
                .is_some_and(|(count, _)| *count >= self.max_per_ip)
    }

    /// Counts an attempt from `ip`.
    pub(crate) fn count(&mut self, ip: IpAddr, now: Instant) {
        let global = self.global.get_or_insert((0, now));
        global.0 = global.0.saturating_add(1);
        if !self.by_ip.contains_key(&ip) && self.by_ip.len() >= MAX_GUARD_ENTRIES {
            // Forgetting the oldest address only helps an attacker who already spread out over
            // hundreds of addresses, and the global count still holds them back.
            let oldest = self
                .by_ip
                .iter()
                .min_by_key(|(_, (_, last))| *last)
                .map(|(ip, _)| *ip);
            if let Some(oldest) = oldest {
                self.by_ip.remove(&oldest);
            }
        }
        let entry = self.by_ip.entry(ip).or_insert((0, now));
        entry.0 = entry.0.saturating_add(1);
        entry.1 = now;
    }

    /// Clears `ip`'s count after a right PIN. The global count stays: one success among many
    /// failures does not make the others less suspicious.
    pub(crate) fn succeeded(&mut self, ip: IpAddr) {
        self.by_ip.remove(&ip);
    }

    /// Clears `ip`'s count after an offer the user accepted, and takes back that offer's part of the
    /// global count: twenty welcome transfers in a minute must not lock everyone out.
    fn accepted(&mut self, ip: IpAddr) {
        self.by_ip.remove(&ip);
        if let Some((count, _)) = &mut self.global {
            *count = count.saturating_sub(1);
        }
    }
}

/// `403` for a sender the user, or their settings, turned away.
fn declined() -> Reply {
    error(StatusCode::FORBIDDEN, "declined")
}

/// Opens a prompt for `client`, or says why not: `409` while another prompt or a live transfer
/// is on, `429` if its address asked too often.
fn open_prompt(
    state: &State,
    client: &Client,
    id: &str,
    verifying: bool,
) -> std::result::Result<(), Reply> {
    let mut inner = state.lock();
    let busy = inner.prompt.is_some()
        || inner
            .session
            .as_ref()
            .is_some_and(|s| !may_replace(s, client.peer.peer_fingerprint));
    if busy {
        return Err(error(StatusCode::CONFLICT, "busy with another transfer"));
    }
    let now = Instant::now();
    if inner.prompts.locked(client.ip, now) {
        return Err(error(
            StatusCode::TOO_MANY_REQUESTS,
            "too many offers, try again later",
        ));
    }
    inner.prompts.count(client.ip, now);
    inner.prompt = Some(Prompt {
        id: id.to_owned(),
        peer: client.peer.peer_fingerprint,
        since: now,
        verifying,
    });
    Ok(())
}

/// `POST /verify`: the sender's user wants to compare codes before anything about the files is
/// sent. The first request on a connection shows the code on this device; repeating it keeps the
/// connection alive and says whether this device's user has refused meanwhile.
async fn verify(state: &State, client: &Client, req: Request<Incoming>) -> Reply {
    if !state.allows(&client.peer.peer_fingerprint) {
        return declined();
    }
    let time = state.config().body_timeout;
    let request: VerifyRequest = match read_json(req.into_body(), MAX_SMALL_BODY, time).await {
        Ok(r) => r,
        Err(reply) => return reply,
    };
    state.expire_idle_session();
    state.expire_prompt();
    let shown = client.verifying().clone();
    if let Some(id) = shown {
        let waiting = state.lock().prompt.as_ref().is_some_and(|p| p.id == id);
        return if waiting { no_content() } else { declined() };
    }
    let id = random_hex();
    if let Err(reply) = open_prompt(state, client, &id, true) {
        return reply;
    }
    *client.verifying() = Some(id.clone());
    state.emit(ReceiverEvent::Verifying {
        session: id,
        peer: client.peer.peer_fingerprint,
        verification_code: client.peer.verification_code.clone(),
        sender: DeviceInfo {
            name: clean_name(&request.sender.name),
            device_type: request.sender.device_type,
        },
    });
    no_content()
}

/// Turns the prompt of this connection's code comparison into the prompt for its offer, or opens
/// a new one if it did not compare codes. Returns the prompt's id.
fn prompt_for_offer(state: &State, client: &Client) -> std::result::Result<String, Reply> {
    let compared = client.verifying().clone();
    let Some(id) = compared else {
        let id = random_hex();
        open_prompt(state, client, &id, false)?;
        return Ok(id);
    };
    {
        let mut inner = state.lock();
        let prompt = inner
            .prompt
            .as_mut()
            .filter(|p| p.id == id)
            .ok_or_else(declined)?;
        prompt.verifying = false;
        prompt.since = Instant::now();
    }
    // From here on the offer's own guard looks after the prompt.
    client.verifying().take();
    Ok(id)
}

/// Runs [`check_offer`] and tells whether the save folder has room for the files. Checking
/// thousands of names takes a moment of computing, so that happens apart from the async threads.
async fn checked_files(
    config: &ReceiverConfig,
    files: Vec<FileOffer>,
    is_text: bool,
) -> std::result::Result<(CheckedFiles, Room), Reply> {
    let files = match tokio::task::spawn_blocking(move || check_offer(&files, is_text)).await {
        Ok(Ok(files)) => files,
        Ok(Err(e)) => return Err(error(StatusCode::BAD_REQUEST, e.to_string())),
        Err(_) => {
            return Err(error(
                StatusCode::INTERNAL_SERVER_ERROR,
                "offer check failed",
            ));
        }
    };
    if is_text {
        // Never saved, so it needs no room.
        let room = Room {
            enough: true,
            ample: true,
        };
        return Ok((files, room));
    }
    let needed = space_needed(files.files.iter().map(|(offer, _)| offer));
    let room = check_free_space(config.save_dir.clone(), needed).await?;
    Ok((files, room))
}

/// Hands the text the user just accepted to the app. Nothing more follows, so there is no session,
/// and one that waits for its sender to come back can go on.
fn deliver_text(state: &State, client: &Client, session: String, text: OfferText) -> Reply {
    state.lock().prompts.accepted(client.ip);
    let reply = json(
        StatusCode::OK,
        &OfferResponse {
            session: session.clone(),
            tokens: HashMap::new(),
            features: Vec::new(),
            have: Vec::new(),
        },
    );
    state.emit(ReceiverEvent::TextReceived { session, text });
    reply
}

async fn offer(state: &State, client: &Client, req: Request<Incoming>) -> Reply {
    let peer = &client.peer;
    // First of all, so a device that may not send learns nothing else from this one.
    if !state.allows(&peer.peer_fingerprint) {
        return declined();
    }
    let config = state.config();
    let mut request: OfferRequest =
        match read_json(req.into_body(), MAX_OFFER_BYTES, config.body_timeout).await {
            Ok(r) => r,
            Err(reply) => return reply,
        };
    if let Some(reply) = check_pin(state, client.ip, request.pin.as_deref()) {
        return reply;
    }
    let text = request.text.take();
    let is_text = text.is_some();
    let (files, room) = match checked_files(&config, request.files, is_text).await {
        Ok(checked) => checked,
        Err(reply) => return reply,
    };
    let agreed = Agreed::new(&config, &request.features);
    state.expire_idle_session();
    state.expire_prompt();

    let id = match prompt_for_offer(state, client) {
        Ok(id) => id,
        Err(reply) => return reply,
    };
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
        files: files.files.iter().map(|(offer, _)| offer.clone()).collect(),
        text_chars: text.as_ref().map(OfferText::chars),
        enough_space: room.enough,
        ample_space: room.ample,
        reply,
    }));
    let outcome = tokio::time::timeout(config.decision_timeout, decision).await;
    guard.settled = true;

    if state.lock().end_prompt(|p| p.id == id).is_none() {
        // A decline can race with the receiver stopping (the app declines waiting offers, then
        // drops the receiver). The user's explicit answer wins, so the sender is told "declined"
        // rather than "cancelled".
        if matches!(outcome, Ok(Ok(Answer::Decline))) {
            return declined();
        }
        return error(StatusCode::GONE, "cancelled");
    }
    let trusted = match outcome {
        Ok(Ok(_)) if !room.enough => {
            return error(
                StatusCode::INSUFFICIENT_STORAGE,
                Error::InsufficientStorage.to_string(),
            );
        }
        Ok(Ok(Answer::Accept { trusted })) => trusted,
        Ok(_) => return declined(),
        Err(_) => {
            // Nobody answered; tell the app to take the prompt down.
            state.emit(ReceiverEvent::Cancelled {
                session: id.clone(),
                by_peer: false,
            });
            return declined();
        }
    };
    if let Some(text) = text {
        return deliver_text(state, client, id.clone(), text);
    }
    let tokens = match start_session(state, &id, client, &config, files, (agreed, trusted)) {
        Ok(tokens) => tokens,
        Err(reply) => {
            state.emit(ReceiverEvent::Cancelled {
                session: id.clone(),
                by_peer: false,
            });
            return reply;
        }
    };
    // Someone the user has not verified gets the answer an empty save folder would give, and as
    // soon: nothing is even looked at.
    let have = if agreed.skip && trusted {
        same::note_existing(state, &id, &config.protected_dirs).await
    } else {
        Vec::new()
    };
    json(
        StatusCode::OK,
        &OfferResponse {
            session: id.clone(),
            tokens,
            features: agreed.features(),
            have,
        },
    )
}

/// Features that both sides support, and that a session therefore uses.
#[derive(Clone, Copy)]
struct Agreed {
    /// Interrupted uploads are kept for the resume window.
    resumable: bool,
    /// Small files may arrive in batches.
    batch: bool,
    /// Files that are here already may be left out.
    skip: bool,
}

impl Agreed {
    /// `offered` is what the sender supports.
    fn new(config: &ReceiverConfig, offered: &[String]) -> Self {
        Self {
            resumable: config.resume && has_feature(offered, FEATURE_RESUME),
            batch: config.batch && has_feature(offered, FEATURE_BATCH),
            skip: config.skip && has_feature(offered, FEATURE_SKIP),
        }
    }

    /// Their names, for the answer to the offer.
    fn features(self) -> Vec<String> {
        [
            (self.resumable, FEATURE_RESUME),
            (self.batch, FEATURE_BATCH),
            (self.skip, FEATURE_SKIP),
        ]
        .into_iter()
        .filter(|(used, _)| *used)
        .map(|(_, feature)| feature.to_owned())
        .collect()
    }
}

/// Registers the session the user just accepted and returns its upload tokens. Only now is a
/// stalled session it takes the place of given up (see [`may_replace`]). If that one came back
/// to life while the user was deciding, it keeps going and the new sender gets `409`.
fn start_session(
    state: &State,
    id: &str,
    client: &Client,
    config: &ReceiverConfig,
    CheckedFiles { files, others }: CheckedFiles,
    (agreed, trusted): (Agreed, bool),
) -> std::result::Result<HashMap<String, String>, Reply> {
    let peer = client.peer.peer_fingerprint;
    let files: HashMap<String, FileSlot> = files
        .into_iter()
        .map(|(offer, path)| {
            (
                offer.id.clone(),
                FileSlot {
                    offer,
                    path,
                    token: random_hex(),
                    state: FileState::Pending,
                    have: false,
                },
            )
        })
        .collect();
    let tokens = files
        .iter()
        .map(|(file_id, slot)| (file_id.clone(), slot.token.clone()))
        .collect();
    let replaced = {
        let mut inner = state.lock();
        if inner
            .session
            .as_ref()
            .is_some_and(|s| !may_replace(s, peer))
        {
            return Err(error(StatusCode::CONFLICT, "busy with another transfer"));
        }
        inner.prompts.accepted(client.ip);
        let old = inner.end_session(|_| true);
        inner.session = Some(Session {
            id: id.to_owned(),
            peer,
            save_dir: config.save_dir.clone(),
            resume_window: config.resume_window,
            agreed,
            trusted,
            last_activity: Instant::now(),
            cancel: CancellationToken::new(),
            open_files: files.len(),
            sender_lost: false,
            files,
            others: Arc::new(others),
        });
        old
    };
    if let Some(old) = replaced {
        let old = discard(old);
        state.emit(ReceiverEvent::Cancelled {
            session: old,
            by_peer: true,
        });
    }
    Ok(tokens)
}

/// Whether an offer from `peer` may take the place of `current`, a resumable session with no
/// upload running, if the user accepts it: when the same sender offers again it has given up on
/// the old session, and anyone may take over once it has been idle for [`SESSION_IDLE_TIMEOUT`].
/// Other sessions keep the receiver busy as in v0.1.
fn may_replace(current: &Session, peer: Fingerprint) -> bool {
    current.agreed.resumable
        && !current.busy()
        && ((current.peer == peer
            && (current.sender_lost
                || current
                    .files
                    .values()
                    .any(|f| matches!(f.state, FileState::Interrupted(_)))))
            || current.last_activity.elapsed() > SESSION_IDLE_TIMEOUT)
}

/// The session `session_id`, if it is still on and belongs to `peer`.
fn own_session<'a>(
    inner: &'a mut Inner,
    peer: &Authenticated,
    session_id: &str,
) -> std::result::Result<&'a mut Session, Reply> {
    let session = inner
        .session
        .as_mut()
        .filter(|s| s.id == session_id)
        .ok_or_else(|| error(StatusCode::GONE, "no such session"))?;
    if session.peer != peer.peer_fingerprint {
        // Tokens alone are not enough: uploads must come from the device that made the offer.
        return Err(error(
            StatusCode::FORBIDDEN,
            "session belongs to another device",
        ));
    }
    Ok(session)
}

/// Looks up a session of `peer` and runs `f` on one of its files.
fn with_slot<T>(
    state: &State,
    peer: &Authenticated,
    session_id: &str,
    file_id: &str,
    f: impl FnOnce(&mut Session, &str) -> std::result::Result<T, Reply>,
) -> std::result::Result<T, Reply> {
    state.expire_idle_session();
    let mut inner = state.lock();
    let session = own_session(&mut inner, peer, session_id)?;
    if !session.files.contains_key(file_id) {
        return Err(error(StatusCode::NOT_FOUND, "no such file"));
    }
    session.last_activity = Instant::now();
    session.sender_lost = false;
    f(session, file_id)
}

/// Size and SHA-256 of a file saved in the last finished session, if `peer` sent it and, when
/// given, `token` is its token.
fn finished_file(
    state: &State,
    peer: &Authenticated,
    session_id: &str,
    file_id: &str,
    token: Option<&str>,
) -> Option<(u64, [u8; 32])> {
    let inner = state.lock();
    let finished = inner.finished.as_ref().filter(|f| {
        f.id == session_id && f.peer == peer.peer_fingerprint && f.at.elapsed() <= f.window
    })?;
    let (expected, size, sha256) = finished.saved.get(file_id)?;
    if token.is_some_and(|t| !equal_secret(t, expected)) {
        return None;
    }
    Some((*size, *sha256))
}

/// Moves an interrupted file's data out of its slot and marks the slot busy.
fn take_partial(state: &mut FileState, stop: CancellationToken) -> Option<Partial> {
    match std::mem::replace(state, FileState::Busy { stop }) {
        FileState::Interrupted(partial) => Some(partial),
        other => {
            *state = other;
            None
        }
    }
}

/// One upload being written to disk.
struct Job {
    state: Arc<State>,
    session_id: String,
    file_id: String,
    path: SafePath,
    save_dir: PathBuf,
    size: u64,
    /// Where this upload starts: `0`, or the bytes already held when resuming.
    offset: u64,
    resumable: bool,
    /// The session's cancel token.
    cancel: CancellationToken,
    /// Interrupts this upload so the sender can resume on a new connection.
    stop: CancellationToken,
}

async fn upload(
    state: &Arc<State>,
    peer: &Authenticated,
    session_id: &str,
    file_id: &str,
    token: &str,
    start: UploadStart,
    body: Incoming,
) -> Reply {
    let claimed = with_slot(state, peer, session_id, file_id, |session, file_id| {
        let resumable = session.agreed.resumable;
        let slot = session
            .files
            .get_mut(file_id)
            .expect("checked by with_slot");
        if !equal_secret(token, &slot.token) {
            return Err(error(StatusCode::FORBIDDEN, "wrong token"));
        }
        let size = slot.offer.size;
        let offset = start.offset.unwrap_or(0);
        let Some(rest) = size.checked_sub(offset) else {
            return Err(error(
                StatusCode::RANGE_NOT_SATISFIABLE,
                "upload starts past the end of the file",
            ));
        };
        if start.length.is_some_and(|length| length != rest) {
            return Err(error(
                StatusCode::BAD_REQUEST,
                "Content-Length does not match the rest of the file",
            ));
        }
        let stop = CancellationToken::new();
        let resume = match &slot.state {
            FileState::Pending if offset == 0 => None,
            FileState::Pending => return Err(offset_mismatch(0)),
            FileState::Interrupted(_) if resumable && start.offset.is_some() => {
                take_partial(&mut slot.state, stop.clone())
            }
            _ => return Err(error(StatusCode::CONFLICT, "file already uploaded")),
        };
        slot.state = FileState::Busy { stop: stop.clone() };
        Ok((
            Job {
                state: state.clone(),
                session_id: session.id.clone(),
                file_id: file_id.to_owned(),
                path: slot.path.clone(),
                save_dir: session.save_dir.clone(),
                size,
                offset,
                resumable,
                cancel: session.cancel.clone(),
                stop,
            },
            resume,
        ))
    });
    let (job, resume) = match claimed {
        Ok(v) => v,
        Err(reply) => {
            discard_small_body(body).await;
            return reply;
        }
    };
    if resume.is_some() {
        state.emit(ReceiverEvent::Resumed {
            session: job.session_id.clone(),
            file_id: job.file_id.clone(),
        });
    }
    // The upload runs on its own task, so that if this connection drops midway the upload
    // still ends properly: it keeps the data for a resume, or deletes it, and never leaves the
    // file marked busy.
    tokio::spawn(receive(job, resume, body))
        .await
        .unwrap_or_else(|_| error(StatusCode::INTERNAL_SERVER_ERROR, "upload failed"))
}

/// A partial file opened for writing, with the hash of what it already holds.
struct Opened {
    part: PathBuf,
    file: std::fs::File,
    hash: digest::Context,
}

/// Outcome of reopening an interrupted upload.
enum Reopened {
    Ready(Opened),
    /// The sender's offset is not the length held; the data is untouched.
    WrongOffset(Partial, u64),
    Failed(PathBuf, Error),
}

/// Creates the folders of `path` and a new partial file in the innermost one.
fn create_part(
    save_dir: &Path,
    path: &SafePath,
    protected: &[PathBuf],
) -> Result<(PathBuf, std::fs::File)> {
    let dir = create_dirs(save_dir, &path.dirs, protected)?;
    create_unique(&dir, &path.name, PART_SUFFIX)
}

/// Creates the folders and a new partial file for a fresh upload.
async fn open_new(job: &Job) -> Result<Opened> {
    let save_dir = job.save_dir.clone();
    let path = job.path.clone();
    let protected = job.state.config().protected_dirs;
    let (part, file) =
        tokio::task::spawn_blocking(move || create_part(&save_dir, &path, &protected))
            .await
            .map_err(|_| Error::Cancelled)??;
    Ok(Opened {
        part,
        file,
        hash: digest::Context::new(&digest::SHA256),
    })
}

/// Hashes the first `len` bytes of `file` by reading them back from disk.
fn rehash(file: &std::fs::File, len: u64) -> std::io::Result<digest::Context> {
    let mut reader = file;
    reader.seek(SeekFrom::Start(0))?;
    let mut limited = reader.take(len);
    let mut hash = digest::Context::new(&digest::SHA256);
    let mut buf = vec![0u8; REHASH_CHUNK];
    let mut read = 0u64;
    loop {
        let n = limited.read(&mut buf)?;
        if n == 0 {
            break;
        }
        hash.update(&buf[..n]);
        read += n as u64;
    }
    if read != len {
        return Err(std::io::Error::new(
            std::io::ErrorKind::UnexpectedEof,
            "partial file got shorter",
        ));
    }
    Ok(hash)
}

/// Checks that a resume starts at `offset`, the length held, and rebuilds the hash of those
/// bytes by reading them back from disk: neither the sender nor an earlier check is trusted, so
/// data that changed on disk while waiting fails the final hash check.
fn reopen(partial: Partial, offset: u64) -> Reopened {
    let len = match partial.file.metadata() {
        Ok(meta) => meta.len(),
        Err(e) => return Reopened::Failed(partial.part, e.into()),
    };
    if len != offset {
        return Reopened::WrongOffset(partial, len);
    }
    let Partial { part, file } = partial;
    let hash = match rehash(&file, len) {
        Ok(hash) => hash,
        Err(e) => return Reopened::Failed(part, e.into()),
    };
    if let Err(e) = (&file).seek(SeekFrom::Start(len)) {
        return Reopened::Failed(part, e.into());
    }
    Reopened::Ready(Opened { part, file, hash })
}

/// How the body of an upload ended.
enum Ended {
    /// Exactly the offered size arrived.
    Complete,
    /// The body broke off, stalled, ended short, or a resume check stopped it. The bytes so far
    /// came from the proven sender, in order, so they can be kept for a resume.
    Interrupted(Error),
    /// The upload can never succeed (too many bytes, disk error).
    Failed(Error),
    /// The session was cancelled.
    Cancelled,
}

/// Receives one upload: opens or reopens the partial file, writes the body, and records the
/// outcome in the file's state.
async fn receive(job: Job, resume: Option<Partial>, body: Incoming) -> Reply {
    let mut guard = ReceiveGuard {
        job: &job,
        part: None,
        settled: false,
    };
    let opened = match resume {
        None => open_new(&job).await,
        Some(partial) => {
            let offset = job.offset;
            match tokio::task::spawn_blocking(move || reopen(partial, offset)).await {
                Ok(Reopened::Ready(opened)) => Ok(opened),
                Ok(Reopened::WrongOffset(partial, have)) => {
                    guard.settled = true;
                    job.state.settle(
                        &job.session_id,
                        &job.file_id,
                        FileState::Interrupted(partial),
                    );
                    discard_small_body(body).await;
                    return offset_mismatch(have);
                }
                Ok(Reopened::Failed(part, e)) => {
                    guard.part = Some(part);
                    Err(e)
                }
                Err(_) => Err(Error::Protocol("resume check failed".into())),
            }
        }
    };
    let Opened {
        part,
        file,
        mut hash,
    } = match opened {
        Ok(opened) => opened,
        Err(e) => {
            guard.settled = true;
            return fail(&job, guard.part.as_deref(), e);
        }
    };
    guard.part = Some(part.clone());
    let mut out = BufWriter::with_capacity(WRITE_BUFFER, tokio::fs::File::from_std(file));
    let mut received = job.offset;
    let ended = write_body(&job, &mut out, &mut hash, &mut received, body).await;
    let reply = finish(&job, part, out, hash, ended).await;
    guard.settled = true;
    reply
}

/// Marks a file failed, deletes its partial data and builds the reply.
#[allow(clippy::needless_pass_by_value)] // Takes the error over, as its last use.
fn fail(job: &Job, part: Option<&Path>, e: Error) -> Reply {
    if let Some(part) = part {
        let _ = std::fs::remove_file(part);
    }
    if !matches!(e, Error::Cancelled) {
        job.state.fail_file(&job.session_id, &job.file_id, &e);
    }
    error(failure_status(&e), e.to_string())
}

/// The status that tells the sender why an upload failed.
fn failure_status(e: &Error) -> StatusCode {
    match e {
        Error::Cancelled => StatusCode::GONE,
        Error::MessageTooLarge => StatusCode::PAYLOAD_TOO_LARGE,
        Error::Protocol(_) | Error::InvalidPath(_) => StatusCode::BAD_REQUEST,
        Error::Timeout => StatusCode::REQUEST_TIMEOUT,
        Error::HashMismatch => StatusCode::UNPROCESSABLE_ENTITY,
        _ => StatusCode::INTERNAL_SERVER_ERROR,
    }
}

/// Records how an upload ended.
async fn finish(
    job: &Job,
    part: PathBuf,
    mut out: BufWriter<tokio::fs::File>,
    hash: digest::Context,
    ended: Ended,
) -> Reply {
    let ended = match ended {
        // Senders that cannot resume get the v0.1 behaviour: the file fails at once.
        Ended::Interrupted(e) if !job.resumable => Ended::Failed(e),
        other => other,
    };
    match ended {
        Ended::Complete => {
            let synced = async {
                out.flush().await?;
                out.get_mut().sync_all().await
            }
            .await;
            // Closed before the file is renamed.
            drop(out);
            if let Err(e) = synced {
                return fail(job, Some(&part), e.into());
            }
            let mut sha256 = [0u8; 32];
            sha256.copy_from_slice(hash.finish().as_ref());
            job.state.settle(
                &job.session_id,
                &job.file_id,
                FileState::Uploaded { part, sha256 },
            );
            no_content()
        }
        Ended::Cancelled => {
            drop(out);
            let _ = tokio::fs::remove_file(&part).await;
            error(StatusCode::GONE, "cancelled")
        }
        Ended::Failed(e) => {
            drop(out);
            fail(job, Some(&part), e)
        }
        Ended::Interrupted(e) => {
            if let Err(flush) = out.flush().await {
                drop(out);
                return fail(job, Some(&part), flush.into());
            }
            let file = out.into_inner().into_std().await;
            let partial = Partial { part, file };
            match job.state.set_file_state(
                &job.session_id,
                &job.file_id,
                FileState::Interrupted(partial),
            ) {
                Ok(()) => job.state.emit(ReceiverEvent::Interrupted {
                    session: job.session_id.clone(),
                    file_id: job.file_id.clone(),
                }),
                Err(state) => remove_part(state),
            }
            let status = if matches!(e, Error::Timeout) {
                StatusCode::REQUEST_TIMEOUT
            } else {
                StatusCode::BAD_REQUEST
            };
            error(status, e.to_string())
        }
    }
}

/// Settles a file whose upload task was dropped before it finished (the runtime shutting down):
/// deletes the partial data and marks the file failed.
struct ReceiveGuard<'a> {
    job: &'a Job,
    part: Option<PathBuf>,
    settled: bool,
}

impl Drop for ReceiveGuard<'_> {
    fn drop(&mut self) {
        if self.settled {
            return;
        }
        if let Some(part) = &self.part {
            let _ = std::fs::remove_file(part);
        }
        self.job.state.fail_file(
            &self.job.session_id,
            &self.job.file_id,
            &Error::Protocol("upload stopped".into()),
        );
    }
}

/// Writes an upload's body after the `received` bytes already held, hashing as it goes.
async fn write_body(
    job: &Job,
    out: &mut BufWriter<tokio::fs::File>,
    hash: &mut digest::Context,
    received: &mut u64,
    mut body: Incoming,
) -> Ended {
    let mut reported = *received;
    loop {
        let frame = tokio::select! {
            () = job.cancel.cancelled() => return Ended::Cancelled,
            () = job.stop.cancelled() => {
                return Ended::Interrupted(Error::Protocol("replaced by a resumed upload".into()));
            }
            frame = tokio::time::timeout(UPLOAD_IDLE_TIMEOUT, body.frame()) => frame,
        };
        let frame = match frame {
            Err(_) => return Ended::Interrupted(Error::Timeout),
            Ok(None) => break,
            Ok(Some(Err(e))) => return Ended::Interrupted(e.into()),
            Ok(Some(Ok(frame))) => frame,
        };
        let Ok(data) = frame.into_data() else {
            continue; // Trailers carry nothing Way2Go uses.
        };
        // Never write past the offered size.
        if data.len() as u64 > job.size - *received {
            return Ended::Failed(Error::MessageTooLarge);
        }
        if let Err(e) = out.write_all(&data).await {
            return Ended::Failed(e.into());
        }
        hash.update(&data);
        *received += data.len() as u64;
        if *received - reported >= PROGRESS_STEP || *received == job.size {
            reported = *received;
            job.state.emit(ReceiverEvent::Progress {
                session: job.session_id.clone(),
                file_id: job.file_id.clone(),
                received: *received,
                size: job.size,
            });
        }
    }
    if *received == job.size {
        Ended::Complete
    } else {
        Ended::Interrupted(Error::Protocol(format!(
            "expected {} bytes, got {}",
            job.size, *received
        )))
    }
}

/// What a resume check found under the lock.
enum Check {
    Answer(Reply),
    /// An upload of this file is still running; it was asked to stop.
    Wait,
}

/// `HEAD .../files/{id}`: how many bytes of a file the receiver holds, so the sender can resume
/// from there. If an upload of the file still runs (this side has not yet noticed that its
/// connection died), it is stopped first.
async fn received(
    state: &Arc<State>,
    peer: &Authenticated,
    session_id: &str,
    file_id: &str,
    token: &str,
) -> Reply {
    let deadline = Instant::now() + SUPERSEDE_WAIT;
    loop {
        let check = with_slot(state, peer, session_id, file_id, |session, file_id| {
            let resumable = session.agreed.resumable;
            let slot = session
                .files
                .get_mut(file_id)
                .expect("checked by with_slot");
            if !equal_secret(token, &slot.token) {
                return Err(error(StatusCode::FORBIDDEN, "wrong token"));
            }
            let size = slot.offer.size;
            Ok(match &slot.state {
                FileState::Pending => Check::Answer(offset_reply(0, false)),
                FileState::Uploaded { .. } | FileState::Done { .. } => {
                    Check::Answer(offset_reply(size, true))
                }
                FileState::Failed => Check::Answer(error(StatusCode::GONE, "file failed")),
                // The length of a file this receiver holds open: a quick `fstat`.
                FileState::Interrupted(partial) => match partial.file.metadata() {
                    Ok(meta) => Check::Answer(offset_reply(meta.len(), false)),
                    Err(e) => Check::Answer(error(
                        StatusCode::INTERNAL_SERVER_ERROR,
                        Error::from(e).to_string(),
                    )),
                },
                FileState::Busy { stop } => {
                    // The sender is back, so the old connection is dead even if this side has
                    // not noticed yet.
                    if resumable {
                        stop.cancel();
                    }
                    Check::Wait
                }
            })
        });
        match check {
            Ok(Check::Answer(reply)) => return reply,
            Ok(Check::Wait) if Instant::now() < deadline => {
                tokio::time::sleep(Duration::from_millis(50)).await;
            }
            Ok(Check::Wait) => return error(StatusCode::CONFLICT, "upload still running"),
            Err(reply) => {
                return match finished_file(state, peer, session_id, file_id, Some(token)) {
                    Some((size, _)) => offset_reply(size, true),
                    None => reply,
                };
            }
        }
    }
}

/// What `complete` found under the lock.
enum Saving {
    /// Check the hash and move the file into place.
    Move { part: PathBuf, file: Received },
    /// Already saved, with this hash: a repeated `complete` whose first answer was lost.
    Saved([u8; 32]),
}

async fn complete(
    state: &Arc<State>,
    peer: &Authenticated,
    session_id: &str,
    file_id: &str,
    body: Incoming,
) -> Reply {
    let ReceiverConfig {
        body_timeout,
        protected_dirs,
        search_time,
        ..
    } = state.config();
    let request: CompleteRequest = match read_json(body, MAX_SMALL_BODY, body_timeout).await {
        Ok(r) => r,
        Err(reply) => return reply,
    };
    let found = with_slot(state, peer, session_id, file_id, |session, file_id| {
        let (save_dir, cancel) = (session.save_dir.clone(), session.cancel.clone());
        let (trusted, others) = (session.trusted, session.others.clone());
        let slot = session
            .files
            .get_mut(file_id)
            .expect("checked by with_slot");
        let stop = CancellationToken::new();
        match std::mem::replace(&mut slot.state, FileState::Busy { stop }) {
            FileState::Uploaded { part, sha256 } => Ok(Saving::Move {
                part,
                file: Received {
                    save_dir,
                    path: slot.path.clone(),
                    protected: protected_dirs,
                    size: slot.offer.size,
                    sha256,
                    modified: slot.offer.modified,
                    trusted,
                    search_time,
                    others,
                    cancel,
                },
            }),
            other => {
                let saved = match &other {
                    FileState::Done { sha256 } => Some(*sha256),
                    _ => None,
                };
                slot.state = other;
                saved
                    .map(Saving::Saved)
                    .ok_or_else(|| error(StatusCode::CONFLICT, "file is not uploaded yet"))
            }
        }
    });
    let (part, file) = match found {
        Ok(Saving::Move { part, file }) => (part, file),
        Ok(Saving::Saved(sha256)) => return repeated_complete(sha256, &request),
        Err(reply) => {
            return match finished_file(state, peer, session_id, file_id, None) {
                Some((_, sha256)) => repeated_complete(sha256, &request),
                None => reply,
            };
        }
    };

    if !equal_secret_bytes(&file.sha256, &request.sha256) {
        // Without an await: if the connection dropped meanwhile, the file would stay marked busy, and
        // nobody else could send until this device's user cancelled.
        let _ = std::fs::remove_file(&part);
        state.fail_file(session_id, file_id, &Error::HashMismatch);
        return error(StatusCode::UNPROCESSABLE_ENTITY, "hash mismatch");
    }
    // On its own task, like an upload: looking for a copy of a large file takes a while, and if the
    // connection drops meanwhile, the file must not stay marked busy.
    tokio::spawn(save_upload(
        state.clone(),
        session_id.to_owned(),
        file_id.to_owned(),
        part,
        file,
    ))
    .await
    .unwrap_or_else(|_| error(StatusCode::INTERNAL_SERVER_ERROR, "could not be saved"))
}

/// Moves an uploaded file into place and records the outcome.
async fn save_upload(
    state: Arc<State>,
    session_id: String,
    file_id: String,
    part: PathBuf,
    file: Received,
) -> Reply {
    let (sha256, cancel) = (file.sha256, file.cancel.clone());
    let saved = tokio::task::spawn_blocking(move || file.begin().save(&part, None))
        .await
        .map_err(|_| Error::Protocol("the file could not be saved".into()))
        .and_then(|r| r);
    match saved {
        Ok(saved) => {
            state.file_saved(&session_id, &file_id, saved, sha256);
            no_content()
        }
        Err(_) if cancel.is_cancelled() => error(StatusCode::GONE, "cancelled"),
        Err(e) => {
            state.fail_file(&session_id, &file_id, &e);
            error(StatusCode::INTERNAL_SERVER_ERROR, e.to_string())
        }
    }
}

/// Answers a `complete` for a file that is already saved.
fn repeated_complete(saved: [u8; 32], request: &CompleteRequest) -> Reply {
    if equal_secret_bytes(&saved, &request.sha256) {
        no_content()
    } else {
        error(StatusCode::CONFLICT, "file was already saved")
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
        if !self.settled {
            self.state.withdraw_prompt(self.id);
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

fn equal_secret_bytes(a: &[u8], b: &[u8]) -> bool {
    aws_lc_rs::constant_time::verify_slices_are_equal(a, b).is_ok()
}

#[cfg(test)]
mod tests {
    use std::net::Ipv4Addr;

    use super::*;

    fn ip(n: u32) -> IpAddr {
        IpAddr::V4(Ipv4Addr::from(0x0a00_0000 + n))
    }

    #[test]
    fn one_address_is_locked_out_after_a_few_wrong_pins() {
        let mut pins = AttemptGuard::new(MAX_PIN_FAILURES, MAX_GLOBAL_PIN_FAILURES);
        let now = Instant::now();
        for _ in 0..MAX_PIN_FAILURES {
            assert!(!pins.locked(ip(1), now));
            pins.count(ip(1), now);
        }
        assert!(pins.locked(ip(1), now));
        assert!(!pins.locked(ip(2), now), "other addresses are not punished");
        assert!(!pins.locked(ip(1), now + LOCKOUT), "the lockout ends");
    }

    #[test]
    fn rotating_addresses_hits_the_global_limit() {
        let mut pins = AttemptGuard::new(MAX_PIN_FAILURES, MAX_GLOBAL_PIN_FAILURES);
        let now = Instant::now();
        // One wrong PIN from each of many addresses never trips the per-address limit...
        for n in 0..MAX_GLOBAL_PIN_FAILURES {
            assert!(!pins.locked(ip(n), now));
            pins.count(ip(n), now);
        }
        // ...but the total does, for every address, including new ones.
        assert!(pins.locked(ip(10_000), now));
        assert!(pins.locked(ip(10_000), now + LOCKOUT / 2));
        assert!(!pins.locked(ip(10_000), now + LOCKOUT));
        // A right PIN clears its own address but not the total.
        pins.count(ip(1), now + LOCKOUT);
        pins.succeeded(ip(1));
        assert!(pins.global.is_some());
    }

    #[test]
    fn remembered_addresses_are_capped_oldest_first() {
        let mut pins = AttemptGuard::new(MAX_PIN_FAILURES, MAX_GLOBAL_PIN_FAILURES);
        let start = Instant::now();
        let total = u32::try_from(MAX_GUARD_ENTRIES).unwrap() + 10;
        for n in 0..total {
            pins.count(ip(n), start + Duration::from_millis(u64::from(n)));
        }
        assert_eq!(pins.by_ip.len(), MAX_GUARD_ENTRIES);
        assert!(!pins.by_ip.contains_key(&ip(0)), "the oldest was kept");
        assert!(pins.by_ip.contains_key(&ip(total - 1)));
    }

    #[test]
    fn secrets_compare_by_value_whatever_their_length() {
        assert!(equal_secret("1234", "1234"));
        assert!(!equal_secret("1234", "1235"));
        assert!(!equal_secret("1234", "12345"));
        assert!(!equal_secret("", "1234"));
        assert!(equal_secret("", ""));
    }
}
