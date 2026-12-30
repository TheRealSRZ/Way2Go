//! The sending side: connects to a receiver, offers files and uploads them.

use std::collections::HashSet;
use std::net::SocketAddr;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, Mutex, PoisonError};
use std::time::{Duration, Instant};

use aws_lc_rs::digest;
use bytes::{Bytes, BytesMut};
use futures_util::future::try_join_all;
use http_body_util::combinators::BoxBody;
use http_body_util::{BodyExt, Full, Limited, StreamBody};
use hyper::body::{Frame, Incoming};
use hyper::client::conn::http1;
use hyper::header::{CONTENT_LENGTH, CONTENT_TYPE, HOST, HeaderMap};
use hyper::{Method, Request, Response, StatusCode};
use hyper_util::rt::TokioIo;
use serde::Serialize;
use serde::de::DeserializeOwned;
use tokio::io::AsyncReadExt;
use tokio::net::TcpStream;
use tokio::sync::{mpsc, oneshot};
use tokio::task::JoinHandle;
use tokio_rustls::TlsConnector;
use tokio_util::sync::CancellationToken;

use super::MAX_PARALLEL_UPLOADS;
use super::place::modified_ms;
use super::protocol::{
    CompleteRequest, ErrorBody, FEATURE_BATCH, FEATURE_RESUME, FEATURE_SKIP, FEATURE_VERIFY,
    FileOffer, InfoResponse, OfferRequest, OfferResponse, UPLOAD_COMPLETE, UPLOAD_OFFSET,
    VerifyRequest, has_feature,
};
use crate::channel::{Authenticated, authenticate_client};
use crate::device::{DeviceInfo, clean_name, clean_text};
use crate::error::{Error, Result};
use crate::identity::{Fingerprint, Identity};
use crate::tls::{SERVER_NAME, client_config, server_name};

mod batch;
mod same;

use batch::{Queue, Queued, Work};

/// Time allowed for TCP connect, TLS handshake and channel binding.
const CONNECT_TIMEOUT: Duration = Duration::from_secs(10);
/// Read size while uploading.
const CHUNK: usize = 256 << 10;
/// Largest response body the client reads.
const MAX_RESPONSE: usize = 4 << 20;
/// Largest body of an error response the client reads.
const MAX_ERROR_RESPONSE: usize = 16 << 10;
/// Most characters of the receiver's own error text that are passed on.
const MAX_ERROR_CHARS: usize = 200;
/// Default for [`SendOptions::stall_timeout`]. Generous, because the receiver flushes the whole
/// file to disk after the last byte before it answers.
pub const STALL_TIMEOUT: Duration = Duration::from_secs(60);
/// How often the stall watchdog looks at an upload's progress.
const STALL_CHECK: Duration = Duration::from_secs(1);
/// Longest wait for a resume check; the receiver may first wait up to 10 seconds for a stale
/// upload of the file to stop.
const RESUME_CHECK_TIMEOUT: Duration = Duration::from_secs(30);
/// Slowest rate at which a receiver is assumed to re-read the bytes it holds when an upload
/// resumes. The stall timeout of a resumed upload grows by that time, since no byte is taken
/// while the receiver reads.
const REHASH_RATE: u64 = 50 << 20;
/// While hashing a large file between two requests, the sender asks the receiver what it holds of it
/// this often, so the receiver does not close the connection as idle (it allows
/// [`super::server::IDLE_TIMEOUT`], Way2Go 0.1 allowed 30 seconds).
const KEEPALIVE_PING: Duration = Duration::from_secs(5);
/// Bytes hashed between two checks of the time since the last request.
const KEEPALIVE_STEP: u64 = 16 << 20;
/// While this device's user compares codes, the receiver is asked this often whether it still
/// shows them. Keeps the connection open, and notices soon when its user declines.
const VERIFY_POLL: Duration = Duration::from_secs(2);
/// Longest wait for the answer to one such question.
pub(super) const VERIFY_TIMEOUT: Duration = Duration::from_secs(10);
/// Longest wait for the answer to an offer. Receivers give their user two minutes; one that has not
/// answered well after that is gone.
pub(super) const OFFER_TIMEOUT: Duration = Duration::from_secs(180);
/// Longest wait for the receiver to confirm a file's hash and save it.
const COMPLETE_TIMEOUT: Duration = Duration::from_secs(60);
/// Default for [`SendOptions::retries`]. With the backoff below, retries span about two
/// minutes plus connection attempts, well inside the receiver's ten-minute resume window.
pub const DEFAULT_RETRIES: u32 = 8;
/// Wait before the first retry; doubled for each further one, up to [`MAX_BACKOFF`].
const FIRST_BACKOFF: Duration = Duration::from_secs(1);
/// Longest wait between two retries.
const MAX_BACKOFF: Duration = Duration::from_secs(30);

type Body = BoxBody<Bytes, std::io::Error>;

/// One authenticated HTTP connection to a receiver.
pub struct Connection {
    sender: http1::SendRequest<Body>,
    peer: Authenticated,
    task: JoinHandle<()>,
}

impl std::fmt::Debug for Connection {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("Connection")
            .field("peer", &self.peer.peer_fingerprint)
            .finish_non_exhaustive()
    }
}

impl Drop for Connection {
    fn drop(&mut self) {
        self.task.abort();
    }
}

/// Connects to the receiver at `addr` over post-quantum TLS and proves both identities.
/// With `expected`, the receiver must prove exactly that fingerprint.
///
/// Fails without connecting if `addr` is not [nearby](crate::net::is_nearby). A pairing link could
/// name any address, and connecting tells the other side who this device is. Receivers turn away
/// connections from such addresses too.
pub async fn connect(
    identity: &Identity,
    addr: SocketAddr,
    expected: Option<Fingerprint>,
) -> Result<Connection> {
    if !crate::net::is_nearby(addr.ip()) {
        return Err(std::io::Error::new(
            std::io::ErrorKind::HostUnreachable,
            "this address is not on a local network",
        )
        .into());
    }
    tokio::time::timeout(CONNECT_TIMEOUT, async {
        let tcp = TcpStream::connect(addr).await?;
        tcp.set_nodelay(true)?;
        let mut tls = TlsConnector::from(client_config()?)
            .connect(server_name(), tcp)
            .await?;
        let peer = authenticate_client(&mut tls, identity, expected).await?;
        let (sender, conn) = http1::handshake(TokioIo::new(tls)).await?;
        let task = tokio::spawn(async move {
            let _ = conn.await;
        });
        Ok(Connection { sender, peer, task })
    })
    .await?
}

impl Connection {
    /// The receiver's proven identity and the verification code for this pair.
    #[must_use]
    pub fn peer(&self) -> &Authenticated {
        &self.peer
    }

    /// `GET /api/v1/info`. The device's name is cleaned like every other name.
    pub async fn info(&mut self) -> Result<InfoResponse> {
        let response = self
            .send(Method::GET, "/api/v1/info", empty(), None, None)
            .await?;
        let mut info: InfoResponse = read_json(response).await?;
        info.device.name = clean_name(&info.device.name);
        Ok(info)
    }

    /// Asks the receiver to show this connection's verification code, so both users can compare
    /// it before anything about the files is sent. Repeating it keeps the connection open and
    /// fails with [`Error::Declined`] once the receiver's user has refused, or nobody has
    /// answered in time. Needs a receiver with the `"verify"` feature.
    pub async fn verify(&mut self, sender: &DeviceInfo) -> Result<()> {
        let body = json_body(&VerifyRequest {
            sender: sender.clone(),
        })?;
        let response = self
            .send(Method::POST, "/api/v1/verify", body, None, None)
            .await?;
        expect_success(response).await
    }

    /// Offers files and waits until the receiver's user decides.
    pub async fn offer(&mut self, offer: &OfferRequest) -> Result<OfferResponse> {
        let response = self
            .send(
                Method::POST,
                "/api/v1/transfers",
                json_body(offer)?,
                None,
                None,
            )
            .await?;
        read_json(response).await
    }

    /// Uploads `size` bytes from `source` and returns their SHA-256. `progress` gets the
    /// running byte count. This is the v0.1 request, without resume.
    pub async fn upload(
        &mut self,
        session: &str,
        file_id: &str,
        token: &str,
        source: &Path,
        size: u64,
        progress: Arc<dyn Fn(u64) + Send + Sync>,
    ) -> Result<[u8; 32]> {
        let target = Target {
            session,
            file_id,
            token,
        };
        self.put(target, source, size, None, STALL_TIMEOUT, progress)
            .await
    }

    /// Uploads bytes `offset..size` of `source` and returns the SHA-256 of all `size` bytes
    /// (the first `offset` are read back from `source` and hashed first). `progress` gets the
    /// running byte count, counted from the start of the file. Sends `Upload-Offset`, so it
    /// needs a receiver that supports resume; `offset` must be what
    /// [`Connection::upload_status`] reported.
    ///
    /// Fails with [`Error::Timeout`] if the upload makes no progress for 60 seconds.
    #[allow(clippy::too_many_arguments)] // Mirrors the request: ids, token, file and range.
    pub async fn upload_from(
        &mut self,
        session: &str,
        file_id: &str,
        token: &str,
        source: &Path,
        size: u64,
        offset: u64,
        progress: Arc<dyn Fn(u64) + Send + Sync>,
    ) -> Result<[u8; 32]> {
        let target = Target {
            session,
            file_id,
            token,
        };
        self.put(target, source, size, Some(offset), STALL_TIMEOUT, progress)
            .await
    }

    /// `PUT` of `source` from `offset` (with `Upload-Offset` if given) to `size`.
    async fn put(
        &mut self,
        target: Target<'_>,
        source: &Path,
        size: u64,
        resume_at: Option<u64>,
        stall: Duration,
        progress: Arc<dyn Fn(u64) + Send + Sync>,
    ) -> Result<[u8; 32]> {
        let Target {
            session,
            file_id,
            token,
        } = target;
        let offset = resume_at.unwrap_or(0);
        if offset > size {
            return Err(Error::Protocol("upload offset is past the end".into()));
        }
        let mut file = tokio::fs::File::open(source).await?;
        let mut hash = digest::Context::new(&digest::SHA256);
        self.hash_keeping_alive(target, &mut file, offset, &mut hash)
            .await?;
        let (hash_tx, hash_rx) = oneshot::channel();
        let sent = Arc::new(AtomicU64::new(offset));
        let body = file_body(file, offset, size, hash, hash_tx, progress, sent.clone());
        let path = format!("/api/v1/transfers/{session}/files/{file_id}?token={token}");
        let request = async {
            let response = self
                .send(Method::PUT, &path, body, Some(size - offset), resume_at)
                .await?;
            expect_success(response).await
        };
        tokio::select! {
            result = request => result?,
            e = stalled(&sent, stall) => return Err(e),
        }
        hash_rx
            .await
            .map_err(|_| Error::Protocol("upload ended early".into()))
    }

    /// Hashes the first `len` bytes of `file` into `hash`, leaving it positioned after them.
    /// Reading back gigabytes can take longer than the receiver keeps an idle connection open, or
    /// an idle session, so a cheap request goes out every [`KEEPALIVE_PING`] meanwhile.
    async fn hash_keeping_alive(
        &mut self,
        target: Target<'_>,
        file: &mut tokio::fs::File,
        len: u64,
        hash: &mut digest::Context,
    ) -> Result<()> {
        let mut left = len;
        let mut last_request = Instant::now();
        while left > 0 {
            let step = left.min(KEEPALIVE_STEP);
            hash_prefix(file, step, hash).await?;
            left -= step;
            if left > 0 && last_request.elapsed() >= KEEPALIVE_PING {
                self.ping(target).await?;
                last_request = Instant::now();
            }
        }
        Ok(())
    }

    /// SHA-256 of the first `size` bytes of `source`, keeping this connection open meanwhile.
    async fn hash_file(
        &mut self,
        target: Target<'_>,
        source: &Path,
        size: u64,
    ) -> Result<[u8; 32]> {
        let mut file = tokio::fs::File::open(source).await?;
        let mut hash = digest::Context::new(&digest::SHA256);
        self.hash_keeping_alive(target, &mut file, size, &mut hash)
            .await?;
        let mut out = [0u8; 32];
        out.copy_from_slice(hash.finish().as_ref());
        Ok(out)
    }

    /// Asks how many bytes of a file the receiver already holds (`HEAD`), to resume an
    /// interrupted upload. Only receivers that support resume answer it.
    pub async fn upload_status(
        &mut self,
        session: &str,
        file_id: &str,
        token: &str,
    ) -> Result<UploadStatus> {
        let path = format!("/api/v1/transfers/{session}/files/{file_id}?token={token}");
        let response = self.send(Method::HEAD, &path, empty(), None, None).await?;
        let headers = response.headers().clone();
        let (status, body) = read_body(response).await?;
        if !status.is_success() {
            return Err(status_error(status, &body));
        }
        let bytes = offset_header(&headers)
            .ok_or_else(|| Error::Protocol("resume check without a valid offset".into()))?;
        let complete = headers
            .get(UPLOAD_COMPLETE)
            .is_some_and(|v| v.as_bytes() == b"?1");
        Ok(UploadStatus { bytes, complete })
    }

    /// Reports a file's SHA-256 so the receiver can check and save it.
    pub async fn complete(&mut self, session: &str, file_id: &str, sha256: [u8; 32]) -> Result<()> {
        let path = format!("/api/v1/transfers/{session}/files/{file_id}/complete");
        let body = json_body(&CompleteRequest { sha256 })?;
        let response = self.send(Method::POST, &path, body, None, None).await?;
        expect_success(response).await
    }

    /// Cancels a session; the receiver deletes partial files.
    pub async fn cancel(&mut self, session: &str) -> Result<()> {
        let path = format!("/api/v1/transfers/{session}");
        let response = self
            .send(Method::DELETE, &path, empty(), None, None)
            .await?;
        expect_success(response).await
    }

    async fn send(
        &mut self,
        method: Method,
        path: &str,
        body: Body,
        length: Option<u64>,
        offset: Option<u64>,
    ) -> Result<Response<Incoming>> {
        let mut request = Request::builder()
            .method(method)
            .uri(path)
            .header(HOST, SERVER_NAME);
        if let Some(length) = length {
            request = request.header(CONTENT_LENGTH, length);
        }
        // Sent only when resuming, so a fresh upload is byte for byte the v0.1 request.
        if let Some(offset) = offset {
            request = request.header(UPLOAD_OFFSET, offset);
        }
        let request = request
            .body(body)
            .map_err(|e| Error::Protocol(e.to_string()))?;
        self.sender.ready().await?;
        Ok(self.sender.send_request(request).await?)
    }
}

/// The file an upload request is for.
#[derive(Clone, Copy)]
struct Target<'a> {
    session: &'a str,
    file_id: &'a str,
    token: &'a str,
}

/// What a receiver holds of a file, from [`Connection::upload_status`].
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct UploadStatus {
    /// Bytes received and kept; an upload resumes from here.
    pub bytes: u64,
    /// Every byte is held and only the hash is missing: send it with
    /// [`Connection::complete`] instead of uploading.
    pub complete: bool,
}

/// Parses `Upload-Offset`: one decimal number.
fn offset_header(headers: &HeaderMap) -> Option<u64> {
    let mut values = headers.get_all(UPLOAD_OFFSET).iter();
    let value = values.next()?;
    if values.next().is_some() {
        return None;
    }
    let text = value.to_str().ok()?;
    if text.is_empty() || text.len() > 20 || !text.bytes().all(|b| b.is_ascii_digit()) {
        return None;
    }
    text.parse().ok()
}

/// Reads the first `len` bytes of `file` into `hash`, leaving it positioned after them.
async fn hash_prefix(
    file: &mut tokio::fs::File,
    len: u64,
    hash: &mut digest::Context,
) -> Result<()> {
    let mut left = len;
    let mut buf = vec![0u8; CHUNK];
    while left > 0 {
        let want = usize::try_from(left).unwrap_or(CHUNK).min(CHUNK);
        let n = file.read(&mut buf[..want]).await?;
        if n == 0 {
            return Err(Error::Io(std::io::Error::new(
                std::io::ErrorKind::UnexpectedEof,
                "file got shorter while sending",
            )));
        }
        hash.update(&buf[..n]);
        left -= n as u64;
    }
    Ok(())
}

/// Resolves with [`Error::Timeout`] once `sent` has not moved for `limit`. A connection that
/// silently died (Wi-Fi gone) otherwise blocks a write for many minutes.
async fn stalled(sent: &AtomicU64, limit: Duration) -> Error {
    let mut last = sent.load(Ordering::Relaxed);
    let mut since = Instant::now();
    loop {
        tokio::time::sleep(STALL_CHECK).await;
        let now = sent.load(Ordering::Relaxed);
        if now != last {
            last = now;
            since = Instant::now();
        } else if since.elapsed() >= limit {
            return Error::Timeout;
        }
    }
}

fn empty() -> Body {
    Full::new(Bytes::new())
        .map_err(|never| match never {})
        .boxed()
}

fn json_body<T: Serialize>(value: &T) -> Result<Body> {
    Ok(Full::new(Bytes::from(serde_json::to_vec(value)?))
        .map_err(|never| match never {})
        .boxed())
}

/// Streams `file` from its current position, `offset`, up to exactly `size` bytes, adding them
/// to `hash`, and sends the hash once the last byte is read. A file that shrank meanwhile ends
/// the stream with an error. `sent` follows the bytes handed to the connection.
fn file_body(
    file: tokio::fs::File,
    offset: u64,
    size: u64,
    hash: digest::Context,
    hash_tx: oneshot::Sender<[u8; 32]>,
    progress: Arc<dyn Fn(u64) + Send + Sync>,
    sent: Arc<AtomicU64>,
) -> Body {
    struct Reader {
        file: tokio::fs::File,
        size: u64,
        sent: u64,
        hash: Option<digest::Context>,
        hash_tx: Option<oneshot::Sender<[u8; 32]>>,
        progress: Arc<dyn Fn(u64) + Send + Sync>,
        counter: Arc<AtomicU64>,
    }

    impl Drop for Reader {
        // HTTP may never poll an empty body, so a complete read is also settled here.
        fn drop(&mut self) {
            if self.sent >= self.size {
                self.finish();
            }
        }
    }

    impl Reader {
        fn finish(&mut self) {
            if let (Some(ctx), Some(tx)) = (self.hash.take(), self.hash_tx.take()) {
                let mut out = [0u8; 32];
                out.copy_from_slice(ctx.finish().as_ref());
                let _ = tx.send(out);
            }
        }
    }

    let reader = Reader {
        file,
        size,
        sent: offset,
        hash: Some(hash),
        hash_tx: Some(hash_tx),
        progress,
        counter: sent,
    };
    let stream = futures_util::stream::unfold(reader, |mut r| async move {
        if r.sent >= r.size {
            r.finish();
            return None;
        }
        r.hash.as_ref()?;
        let want = usize::try_from(r.size - r.sent).unwrap_or(CHUNK).min(CHUNK);
        let mut buf = BytesMut::zeroed(want);
        match r.file.read(&mut buf).await {
            Ok(0) => {
                r.hash = None; // Stop after this error.
                Some((
                    Err(std::io::Error::new(
                        std::io::ErrorKind::UnexpectedEof,
                        "file got shorter while sending",
                    )),
                    r,
                ))
            }
            Ok(n) => {
                buf.truncate(n);
                if let Some(ctx) = r.hash.as_mut() {
                    ctx.update(&buf);
                }
                r.sent += n as u64;
                r.counter.store(r.sent, Ordering::Relaxed);
                (r.progress)(r.sent);
                if r.sent >= r.size {
                    r.finish();
                }
                Some((Ok(Frame::data(buf.freeze())), r))
            }
            Err(e) => {
                r.hash = None;
                Some((Err(e), r))
            }
        }
    });
    StreamBody::new(stream).boxed()
}

async fn read_body(response: Response<Incoming>) -> Result<(StatusCode, Bytes)> {
    let status = response.status();
    let limit = if status.is_success() {
        MAX_RESPONSE
    } else {
        MAX_ERROR_RESPONSE
    };
    let bytes = Limited::new(response.into_body(), limit)
        .collect()
        .await
        .map_err(|e| Error::Protocol(e.to_string()))?
        .to_bytes();
    Ok((status, bytes))
}

fn status_error(status: StatusCode, body: &[u8]) -> Error {
    refusal(status, || {
        serde_json::from_slice::<ErrorBody>(body)
            .map(|b| b.error)
            .unwrap_or_default()
    })
}

/// What a status other than success means. `message` is the receiver's own text.
fn refusal(status: StatusCode, message: impl FnOnce() -> String) -> Error {
    match status {
        StatusCode::UNAUTHORIZED => Error::PinRequired,
        StatusCode::FORBIDDEN => Error::Declined,
        StatusCode::CONFLICT => Error::Busy,
        StatusCode::GONE => Error::Cancelled,
        StatusCode::UNPROCESSABLE_ENTITY => Error::HashMismatch,
        StatusCode::TOO_MANY_REQUESTS => Error::RateLimited,
        StatusCode::INSUFFICIENT_STORAGE => Error::InsufficientStorage,
        StatusCode::REQUEST_TIMEOUT => Error::Timeout,
        _ => {
            let message = clean_text(&message(), MAX_ERROR_CHARS);
            Error::Protocol(format!("HTTP {status}: {message}"))
        }
    }
}

async fn read_json<T: DeserializeOwned>(response: Response<Incoming>) -> Result<T> {
    let is_json = response
        .headers()
        .get(CONTENT_TYPE)
        .is_some_and(|v| v.as_bytes().starts_with(b"application/json"));
    let (status, body) = read_body(response).await?;
    if !status.is_success() {
        return Err(status_error(status, &body));
    }
    if !is_json {
        return Err(Error::Protocol("expected a JSON response".into()));
    }
    // The parser's messages quote what the other device sent, and this one can end up on screen.
    serde_json::from_slice(&body)
        .map_err(|e| Error::Protocol(clean_text(&e.to_string(), MAX_ERROR_CHARS)))
}

async fn expect_success(response: Response<Incoming>) -> Result<()> {
    let (status, body) = read_body(response).await?;
    if status.is_success() {
        Ok(())
    } else {
        Err(status_error(status, &body))
    }
}

/// A file to send.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct OutgoingFile {
    /// Where it is on this device.
    pub source: PathBuf,
    /// Name the receiver saves it as.
    pub name: String,
    /// Relative folder on the receiver, such as `Trip/Day 1/`, for folder transfers.
    pub folder: Option<String>,
    /// Size in bytes.
    pub size: u64,
    /// When it was last changed, in Unix milliseconds, if known. The receiver gives its copy the
    /// same date.
    pub modified: Option<i64>,
}

/// Expands files and folders into the list of files to send. A folder keeps its name and
/// structure on the receiver. Symbolic links and special files are skipped.
pub fn collect_files(paths: &[PathBuf]) -> Result<Vec<OutgoingFile>> {
    let mut out = Vec::new();
    for path in paths {
        let meta = std::fs::metadata(path)?;
        let name = utf8_name(path)?;
        if meta.is_dir() {
            walk(path, &format!("{name}/"), &mut out)?;
        } else if meta.is_file() {
            out.push(OutgoingFile {
                source: path.clone(),
                name,
                folder: None,
                size: meta.len(),
                modified: modified_ms(&meta),
            });
        }
    }
    Ok(out)
}

fn walk(dir: &Path, folder: &str, out: &mut Vec<OutgoingFile>) -> Result<()> {
    let mut entries: Vec<_> = std::fs::read_dir(dir)?.collect::<std::io::Result<_>>()?;
    entries.sort_by_key(std::fs::DirEntry::file_name);
    for entry in entries {
        let path = entry.path();
        let meta = std::fs::symlink_metadata(&path)?;
        let name = utf8_name(&path)?;
        if meta.is_dir() {
            walk(&path, &format!("{folder}{name}/"), out)?;
        } else if meta.is_file() {
            out.push(OutgoingFile {
                source: path,
                name,
                folder: Some(folder.to_owned()),
                size: meta.len(),
                modified: modified_ms(&meta),
            });
        }
    }
    Ok(())
}

fn utf8_name(path: &Path) -> Result<String> {
    path.file_name()
        .and_then(|n| n.to_str())
        .map(str::to_owned)
        .ok_or_else(|| Error::InvalidPath(path.display().to_string()))
}

/// Options for [`send_files`] and [`super::send_text`], which uses only the first two.
#[derive(Clone)]
pub struct SendOptions {
    /// How this device describes itself to the receiver.
    pub sender: DeviceInfo,
    /// The receiver's PIN, if it has one.
    pub pin: Option<String>,
    /// Files uploaded at once, 1 to [`MAX_PARALLEL_UPLOADS`].
    pub parallel: usize,
    /// How many times a file whose connection dropped is resumed before the transfer fails,
    /// with growing pauses between attempts. Used only with receivers that support resume;
    /// `0` turns resume off.
    pub retries: u32,
    /// An upload that makes no progress for this long counts as a dropped connection.
    pub stall_timeout: Duration,
    /// Send small files many at a time to receivers that support it. On by default.
    pub batch: bool,
    /// Do not send files that the receiver has already, if it says which. On by default.
    pub skip: bool,
}

/// Leaves the PIN out, so that no log can hold it.
impl std::fmt::Debug for SendOptions {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("SendOptions")
            .field("sender", &self.sender)
            .field("pin_set", &self.pin.is_some())
            .finish_non_exhaustive()
    }
}

impl SendOptions {
    /// Default options for `sender`.
    #[must_use]
    pub fn new(sender: DeviceInfo) -> Self {
        Self {
            sender,
            pin: None,
            parallel: MAX_PARALLEL_UPLOADS,
            retries: DEFAULT_RETRIES,
            stall_timeout: STALL_TIMEOUT,
            batch: true,
            skip: true,
        }
    }
}

/// The user's word that both screens show the same verification code. Clones share one answer.
#[derive(Debug, Clone, Default)]
pub struct CodeConfirmation(CancellationToken);

impl CodeConfirmation {
    /// Not confirmed yet.
    #[must_use]
    pub fn new() -> Self {
        Self::default()
    }

    /// Records that the user compared the codes and they match. Call it only for that: it is
    /// what lets the file list, the PIN and the files go to a device nothing else vouches for.
    pub fn confirm(&self) {
        self.0.cancel();
    }

    async fn confirmed(&self) {
        self.0.cancelled().await;
    }
}

/// Who [`send_files`] sends to, and how this device knows that it is them.
#[derive(Debug, Clone)]
pub enum Recipient {
    /// The user has checked this fingerprint before: a trusted device, or one whose QR code or
    /// link they scanned. The receiver must prove it; no code needs comparing.
    ///
    /// Never use this for a fingerprint that came from discovery or a subnet scan alone. Those
    /// show which device answered, not whose it is.
    Verified(Fingerprint),
    /// Anything else. Before the file list goes out, both screens show the verification code
    /// ([`SendEvent::ConfirmCode`]) and `confirmation` must be given.
    Unverified {
        /// The fingerprint discovery listed, if any. The receiver must prove it too, so that a
        /// device which changed address is not mixed up with another.
        listed: Option<Fingerprint>,
        /// Where the user's answer arrives.
        confirmation: CodeConfirmation,
    },
}

impl Recipient {
    pub(super) fn fingerprint(&self) -> Option<Fingerprint> {
        match self {
            Self::Verified(fingerprint) => Some(*fingerprint),
            Self::Unverified { listed, .. } => *listed,
        }
    }
}

/// What the sending app shows.
#[derive(Debug, Clone)]
pub enum SendEvent {
    /// Only for [`Recipient::Unverified`]: the secure channel is up and both screens show the
    /// verification code. Nothing about the files has been sent, and nothing will be until the
    /// user confirms that the codes match.
    ConfirmCode(Authenticated),
    /// The receiver is the device the user meant, and the offer is on its way. Show the
    /// verification code while waiting for the receiver.
    Connected(Authenticated),
    /// The receiver accepted; uploads are starting.
    Accepted {
        /// Session id.
        session: String,
    },
    /// Bytes sent for one file. File ids are `"1"`, `"2"`, ... in the order given.
    Progress {
        /// File id.
        file_id: String,
        /// Bytes sent so far.
        sent: u64,
        /// File size.
        size: u64,
    },
    /// The receiver confirmed a file arrived intact.
    FileSent {
        /// File id.
        file_id: String,
        /// The receiver had the very same file already, so it was not sent.
        already_there: bool,
    },
    /// The connection dropped during a file; reconnecting to resume it where it stopped.
    Reconnecting {
        /// File id.
        file_id: String,
        /// 1 for the first retry, up to [`SendOptions::retries`].
        attempt: u32,
    },
}

/// Shows the code on both screens and waits for this device's user to confirm that it matches.
async fn confirm_code(
    conn: &mut Connection,
    sender: &DeviceInfo,
    confirmation: &CodeConfirmation,
    info: Option<InfoResponse>,
    events: &mpsc::UnboundedSender<SendEvent>,
) -> Result<()> {
    let info = match info {
        Some(info) => info,
        None => tokio::time::timeout(VERIFY_TIMEOUT, conn.info()).await??,
    };
    if !has_feature(&info.features, FEATURE_VERIFY) {
        // No fallback: a device in the middle could claim to be old to skip the check.
        return Err(Error::CannotVerify);
    }
    tokio::time::timeout(VERIFY_TIMEOUT, conn.verify(sender)).await??;
    let _ = events.send(SendEvent::ConfirmCode(conn.peer().clone()));
    loop {
        let confirmed = tokio::time::timeout(VERIFY_POLL, confirmation.confirmed()).await;
        // Asked once more after the answer too, so a refusal in the last moment still counts.
        tokio::time::timeout(VERIFY_TIMEOUT, conn.verify(sender)).await??;
        if confirmed.is_ok() {
            return Ok(());
        }
    }
}

/// Makes sure that `conn` leads to the device the user means, comparing codes if nothing else
/// vouches for it. Until this has succeeded, nothing about what is being sent may go out. `info` is
/// what the device says about itself, if it was asked already: asking twice would stand out.
pub(super) async fn check_recipient(
    conn: &mut Connection,
    recipient: &Recipient,
    sender: &DeviceInfo,
    info: Option<InfoResponse>,
    events: &mpsc::UnboundedSender<SendEvent>,
    cancel: &CancellationToken,
) -> Result<()> {
    if let Recipient::Unverified { confirmation, .. } = recipient {
        tokio::select! {
            () = cancel.cancelled() => return Err(Error::Cancelled),
            result = confirm_code(conn, sender, confirmation, info, events) => result?,
        }
    }
    let _ = events.send(SendEvent::Connected(conn.peer().clone()));
    Ok(())
}

/// Sends `files` to the receiver at `addr`: connect, check who it is, offer, wait for Accept,
/// upload with up to [`SendOptions::parallel`] connections, and confirm each file's hash.
/// `recipient` says how the receiver's identity is checked; until that has succeeded it learns
/// nothing about the files or the PIN.
///
/// Cancelling `cancel` stops the uploads and tells the receiver to delete partial files.
/// Returns the receiver's proven identity.
pub async fn send_files(
    identity: Arc<Identity>,
    addr: SocketAddr,
    recipient: Recipient,
    files: Vec<OutgoingFile>,
    options: SendOptions,
    events: mpsc::UnboundedSender<SendEvent>,
    cancel: CancellationToken,
) -> Result<Authenticated> {
    if files.is_empty() {
        return Err(Error::Protocol("nothing to send".into()));
    }
    let mut first = tokio::select! {
        () = cancel.cancelled() => return Err(Error::Cancelled),
        conn = connect(&identity, addr, recipient.fingerprint()) => conn?,
    };
    let peer = first.peer().clone();
    check_recipient(
        &mut first,
        &recipient,
        &options.sender,
        None,
        &events,
        &cancel,
    )
    .await?;

    let offer = OfferRequest {
        sender: options.sender.clone(),
        files: files
            .iter()
            .enumerate()
            .map(|(i, f)| FileOffer {
                id: (i + 1).to_string(),
                name: f.name.clone(),
                size: f.size,
                mime: None,
                path: f.folder.clone(),
                modified: f.modified,
            })
            .collect(),
        text: None,
        pin: options.pin.clone(),
        features: [
            (options.retries > 0, FEATURE_RESUME),
            (options.batch, FEATURE_BATCH),
            (options.skip, FEATURE_SKIP),
        ]
        .into_iter()
        .filter(|(on, _)| *on)
        .map(|(_, feature)| feature.to_owned())
        .collect(),
    };
    let accepted = tokio::select! {
        () = cancel.cancelled() => return Err(Error::Cancelled),
        accepted = tokio::time::timeout(OFFER_TIMEOUT, first.offer(&offer)) => accepted??,
    };
    let session = accepted.session.clone();
    let _ = events.send(SendEvent::Accepted {
        session: session.clone(),
    });

    let queue = queued(files, &offer, &accepted, &options)?;
    let workers = options
        .parallel
        .clamp(1, MAX_PARALLEL_UPLOADS)
        .min(queue.requests());
    let queue = Arc::new(Mutex::new(queue));
    let job = Upload {
        identity: identity.clone(),
        addr,
        peer: peer.peer_fingerprint,
        session: session.clone(),
        queue,
        events,
        // Only a receiver that agreed to resume keeps interrupted files; with any other, a
        // dropped connection fails the transfer as in v0.1.
        retries: if has_feature(&accepted.features, FEATURE_RESUME) {
            options.retries
        } else {
            0
        },
        stall_timeout: options.stall_timeout.max(Duration::from_secs(1)),
    };

    let mut first = Some(first);
    let mut uploads = Box::pin(try_join_all(
        (0..workers).map(|lane| job.clone().run(lane, first.take())),
    ));
    let outcome = tokio::select! {
        () = cancel.cancelled() => Err(Error::Cancelled),
        result = &mut uploads => result.map(drop),
    };
    if let Err(e) = outcome {
        // Best effort: ask the receiver to drop the session and its partial files. The upload
        // connections stay open until then, so the receiver sees a cancel rather than a
        // dropped connection.
        let _ = tokio::time::timeout(Duration::from_secs(5), async {
            let mut conn = connect(&identity, addr, Some(peer.peer_fingerprint)).await?;
            conn.cancel(&session).await
        })
        .await;
        drop(uploads);
        return Err(e);
    }
    Ok(peer)
}

/// The accepted files with their tokens, ready to be sent.
fn queued(
    files: Vec<OutgoingFile>,
    offer: &OfferRequest,
    accepted: &OfferResponse,
    options: &SendOptions,
) -> Result<Queue> {
    let mut queue = Queue::new(options.batch && has_feature(&accepted.features, FEATURE_BATCH));
    let maybe: HashSet<&str> = if options.skip && has_feature(&accepted.features, FEATURE_SKIP) {
        accepted.have.iter().map(String::as_str).collect()
    } else {
        HashSet::new()
    };
    for (file, offered) in files.into_iter().zip(&offer.files) {
        let token = accepted
            .tokens
            .get(&offered.id)
            .ok_or_else(|| Error::Protocol("receiver sent no token for a file".into()))?
            .clone();
        let file = Queued {
            id: offered.id.clone(),
            file,
            token,
        };
        if maybe.contains(offered.id.as_str()) {
            queue.push_maybe(file);
        } else {
            queue.push(file);
        }
    }
    Ok(queue)
}

#[derive(Clone)]
struct Upload {
    identity: Arc<Identity>,
    addr: SocketAddr,
    peer: Fingerprint,
    session: String,
    queue: Arc<Mutex<Queue>>,
    events: mpsc::UnboundedSender<SendEvent>,
    /// Resume attempts per file; `0` if the receiver cannot resume.
    retries: u32,
    stall_timeout: Duration,
}

/// Errors after which a resume may succeed: the connection broke, stalled or could not be made,
/// or the receiver is still finishing the old upload.
fn is_retryable(e: &Error) -> bool {
    matches!(
        e,
        Error::Io(_) | Error::Http(_) | Error::Tls(_) | Error::Timeout | Error::Busy
    )
}

/// Pause before retry number `attempt` (from 1): 1 s, 2 s, 4 s, ... up to 30 s.
fn backoff(attempt: u32) -> Duration {
    FIRST_BACKOFF
        .saturating_mul(1 << attempt.saturating_sub(1).min(16))
        .min(MAX_BACKOFF)
}

impl Upload {
    /// One upload lane: takes files from the shared queue until it is empty. The first lane
    /// begins with the small files and the others with the large ones, so that the small ones,
    /// which mostly wait for answers and disks, go along while the large ones fill the network.
    async fn run(self, lane: usize, mut conn: Option<Connection>) -> Result<()> {
        loop {
            let next = self
                .queue
                .lock()
                .unwrap_or_else(PoisonError::into_inner)
                .next(lane == 0);
            match next {
                Some(Work::File(Queued { id, file, token })) => {
                    self.send_file(&mut conn, &id, &file, &token).await?;
                    self.file_sent(id, false);
                }
                Some(Work::Batch(files)) => self.send_batch(&mut conn, files).await?,
                Some(Work::Same(files)) => self.send_same(&mut conn, files).await?,
                None => return Ok(()),
            }
        }
    }

    fn file_sent(&self, file_id: String, already_there: bool) {
        let _ = self.events.send(SendEvent::FileSent {
            file_id,
            already_there,
        });
    }

    /// The lane's connection, or a new one. Extra lanes and reconnections must reach the very
    /// device that accepted the offer.
    async fn connected<'a>(&self, conn: &'a mut Option<Connection>) -> Result<&'a mut Connection> {
        Ok(match conn {
            Some(conn) => conn,
            None => conn.insert(connect(&self.identity, self.addr, Some(self.peer)).await?),
        })
    }

    /// Sends one file, resuming it on a new connection when the old one drops.
    async fn send_file(
        &self,
        conn: &mut Option<Connection>,
        file_id: &str,
        file: &OutgoingFile,
        token: &str,
    ) -> Result<()> {
        let mut attempt = 0;
        loop {
            let error = match self.attempt(conn, file_id, file, token, attempt > 0).await {
                Ok(()) => return Ok(()),
                Err(e) => e,
            };
            if attempt >= self.retries || !is_retryable(&error) {
                return Err(error);
            }
            // A problem with the file on this device is not fixed by reconnecting.
            match tokio::fs::metadata(&file.source).await {
                Ok(meta) if meta.len() >= file.size => {}
                Ok(_) => return Err(error),
                Err(e) => return Err(e.into()),
            }
            *conn = None;
            attempt += 1;
            let _ = self.events.send(SendEvent::Reconnecting {
                file_id: file_id.to_owned(),
                attempt,
            });
            tokio::time::sleep(backoff(attempt)).await;
        }
    }

    /// One try at a file. When `resuming`, first asks the receiver what it holds.
    async fn attempt(
        &self,
        conn: &mut Option<Connection>,
        file_id: &str,
        file: &OutgoingFile,
        token: &str,
        resuming: bool,
    ) -> Result<()> {
        let conn = self.connected(conn).await?;
        let status = if resuming {
            Some(
                tokio::time::timeout(
                    RESUME_CHECK_TIMEOUT,
                    conn.upload_status(&self.session, file_id, token),
                )
                .await??,
            )
        } else {
            None
        };
        if status.is_some_and(|s| s.bytes > file.size) {
            return Err(Error::Protocol("receiver holds more than the file".into()));
        }
        let target = Target {
            session: &self.session,
            file_id,
            token,
        };
        let sha = if status.is_some_and(|s| s.complete) {
            conn.hash_file(target, &file.source, file.size).await?
        } else {
            let events = self.events.clone();
            let id = file_id.to_owned();
            let size = file.size;
            let progress = Arc::new(move |sent| {
                let _ = events.send(SendEvent::Progress {
                    file_id: id.clone(),
                    sent,
                    size,
                });
            });
            let resume_at = status.map(|s| s.bytes);
            let stall =
                self.stall_timeout + Duration::from_secs(resume_at.unwrap_or(0) / REHASH_RATE);
            conn.put(target, &file.source, size, resume_at, stall, progress)
                .await?
        };
        tokio::time::timeout(COMPLETE_TIMEOUT, conn.complete(&self.session, file_id, sha)).await?
    }
}
