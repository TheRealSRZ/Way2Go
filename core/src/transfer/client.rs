//! The sending side: connects to a receiver, offers files and uploads them.

use std::collections::VecDeque;
use std::net::SocketAddr;
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex, PoisonError};
use std::time::Duration;

use aws_lc_rs::digest;
use bytes::{Bytes, BytesMut};
use futures_util::future::try_join_all;
use http_body_util::combinators::BoxBody;
use http_body_util::{BodyExt, Full, Limited, StreamBody};
use hyper::body::{Frame, Incoming};
use hyper::client::conn::http1;
use hyper::header::{CONTENT_LENGTH, CONTENT_TYPE, HOST};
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
use super::protocol::{
    CompleteRequest, ErrorBody, FileOffer, InfoResponse, OfferRequest, OfferResponse,
};
use crate::channel::{Authenticated, authenticate_client};
use crate::device::DeviceInfo;
use crate::error::{Error, Result};
use crate::identity::{Fingerprint, Identity};
use crate::tls::{SERVER_NAME, client_config, server_name};

/// Time allowed for TCP connect, TLS handshake and channel binding.
const CONNECT_TIMEOUT: Duration = Duration::from_secs(10);
/// Read size while uploading.
const CHUNK: usize = 256 << 10;
/// Largest response body the client reads.
const MAX_RESPONSE: usize = 4 << 20;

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
pub async fn connect(
    identity: &Identity,
    addr: SocketAddr,
    expected: Option<Fingerprint>,
) -> Result<Connection> {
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

    /// `GET /api/v1/info`.
    pub async fn info(&mut self) -> Result<InfoResponse> {
        let response = self
            .send(Method::GET, "/api/v1/info", empty(), None)
            .await?;
        read_json(response).await
    }

    /// Offers files and waits until the receiver's user decides.
    pub async fn offer(&mut self, offer: &OfferRequest) -> Result<OfferResponse> {
        let response = self
            .send(Method::POST, "/api/v1/transfers", json_body(offer)?, None)
            .await?;
        read_json(response).await
    }

    /// Uploads `size` bytes from `source` and returns their SHA-256. `progress` gets the
    /// running byte count.
    pub async fn upload(
        &mut self,
        session: &str,
        file_id: &str,
        token: &str,
        source: &Path,
        size: u64,
        progress: Arc<dyn Fn(u64) + Send + Sync>,
    ) -> Result<[u8; 32]> {
        let file = tokio::fs::File::open(source).await?;
        let (hash_tx, hash_rx) = oneshot::channel();
        let body = file_body(file, size, hash_tx, progress);
        let path = format!("/api/v1/transfers/{session}/files/{file_id}?token={token}");
        let response = self.send(Method::PUT, &path, body, Some(size)).await?;
        expect_success(response).await?;
        hash_rx
            .await
            .map_err(|_| Error::Protocol("upload ended early".into()))
    }

    /// Reports a file's SHA-256 so the receiver can check and save it.
    pub async fn complete(&mut self, session: &str, file_id: &str, sha256: [u8; 32]) -> Result<()> {
        let path = format!("/api/v1/transfers/{session}/files/{file_id}/complete");
        let body = json_body(&CompleteRequest { sha256 })?;
        let response = self.send(Method::POST, &path, body, None).await?;
        expect_success(response).await
    }

    /// Cancels a session; the receiver deletes partial files.
    pub async fn cancel(&mut self, session: &str) -> Result<()> {
        let path = format!("/api/v1/transfers/{session}");
        let response = self.send(Method::DELETE, &path, empty(), None).await?;
        expect_success(response).await
    }

    async fn send(
        &mut self,
        method: Method,
        path: &str,
        body: Body,
        length: Option<u64>,
    ) -> Result<Response<Incoming>> {
        let mut request = Request::builder()
            .method(method)
            .uri(path)
            .header(HOST, SERVER_NAME);
        if let Some(length) = length {
            request = request.header(CONTENT_LENGTH, length);
        }
        let request = request
            .body(body)
            .map_err(|e| Error::Protocol(e.to_string()))?;
        self.sender.ready().await?;
        Ok(self.sender.send_request(request).await?)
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

/// Streams exactly `size` bytes of `file`, hashing them, and sends the hash once the last byte
/// is read. A file that shrank meanwhile ends the stream with an error.
fn file_body(
    file: tokio::fs::File,
    size: u64,
    hash_tx: oneshot::Sender<[u8; 32]>,
    progress: Arc<dyn Fn(u64) + Send + Sync>,
) -> Body {
    struct Reader {
        file: tokio::fs::File,
        size: u64,
        sent: u64,
        hash: Option<digest::Context>,
        hash_tx: Option<oneshot::Sender<[u8; 32]>>,
        progress: Arc<dyn Fn(u64) + Send + Sync>,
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
        sent: 0,
        hash: Some(digest::Context::new(&digest::SHA256)),
        hash_tx: Some(hash_tx),
        progress,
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
    let bytes = Limited::new(response.into_body(), MAX_RESPONSE)
        .collect()
        .await
        .map_err(|e| Error::Protocol(e.to_string()))?
        .to_bytes();
    Ok((status, bytes))
}

fn status_error(status: StatusCode, body: &[u8]) -> Error {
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
            let message = serde_json::from_slice::<ErrorBody>(body)
                .map(|b| b.error)
                .unwrap_or_default();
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
    Ok(serde_json::from_slice(&body)?)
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

/// Options for [`send_files`].
#[derive(Debug, Clone)]
pub struct SendOptions {
    /// How this device describes itself to the receiver.
    pub sender: DeviceInfo,
    /// The receiver's PIN, if it has one.
    pub pin: Option<String>,
    /// Files uploaded at once, 1 to [`MAX_PARALLEL_UPLOADS`].
    pub parallel: usize,
}

impl SendOptions {
    /// Default options for `sender`.
    #[must_use]
    pub fn new(sender: DeviceInfo) -> Self {
        Self {
            sender,
            pin: None,
            parallel: MAX_PARALLEL_UPLOADS,
        }
    }
}

/// What the sending app shows.
#[derive(Debug, Clone)]
pub enum SendEvent {
    /// The secure channel is up. Show the verification code while waiting for the receiver.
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
    },
}

/// Sends `files` to the receiver at `addr`: connect, offer, wait for Accept, upload with up to
/// [`SendOptions::parallel`] connections, and confirm each file's hash. With `expected`, the
/// receiver must prove that fingerprint (a pinned or QR-scanned device).
///
/// Cancelling `cancel` stops the uploads and tells the receiver to delete partial files.
/// Returns the receiver's proven identity.
pub async fn send_files(
    identity: Arc<Identity>,
    addr: SocketAddr,
    expected: Option<Fingerprint>,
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
        conn = connect(&identity, addr, expected) => conn?,
    };
    let peer = first.peer().clone();
    let _ = events.send(SendEvent::Connected(peer.clone()));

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
            })
            .collect(),
        pin: options.pin.clone(),
    };
    let accepted = tokio::select! {
        () = cancel.cancelled() => return Err(Error::Cancelled),
        accepted = first.offer(&offer) => accepted?,
    };
    let session = accepted.session.clone();
    let _ = events.send(SendEvent::Accepted {
        session: session.clone(),
    });

    let mut queue = VecDeque::new();
    for (file, offered) in files.into_iter().zip(&offer.files) {
        let token = accepted
            .tokens
            .get(&offered.id)
            .ok_or_else(|| Error::Protocol("receiver sent no token for a file".into()))?
            .clone();
        queue.push_back((offered.id.clone(), file, token));
    }
    let workers = options
        .parallel
        .clamp(1, MAX_PARALLEL_UPLOADS)
        .min(queue.len());
    let queue = Arc::new(Mutex::new(queue));
    let job = Upload {
        identity: identity.clone(),
        addr,
        peer: peer.peer_fingerprint,
        session: session.clone(),
        queue,
        events,
    };

    let mut first = Some(first);
    let mut uploads = Box::pin(try_join_all(
        (0..workers).map(|_| job.clone().run(first.take())),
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

#[derive(Clone)]
struct Upload {
    identity: Arc<Identity>,
    addr: SocketAddr,
    peer: Fingerprint,
    session: String,
    queue: Arc<Mutex<VecDeque<(String, OutgoingFile, String)>>>,
    events: mpsc::UnboundedSender<SendEvent>,
}

impl Upload {
    /// One upload lane: takes files from the shared queue until it is empty.
    async fn run(self, conn: Option<Connection>) -> Result<()> {
        let mut conn = match conn {
            Some(conn) => conn,
            // Extra lanes must reach the very device that accepted the offer.
            None => connect(&self.identity, self.addr, Some(self.peer)).await?,
        };
        loop {
            let next = self
                .queue
                .lock()
                .unwrap_or_else(PoisonError::into_inner)
                .pop_front();
            let Some((file_id, file, token)) = next else {
                return Ok(());
            };
            let events = self.events.clone();
            let id = file_id.clone();
            let size = file.size;
            let progress = Arc::new(move |sent| {
                let _ = events.send(SendEvent::Progress {
                    file_id: id.clone(),
                    sent,
                    size,
                });
            });
            let sha = conn
                .upload(
                    &self.session,
                    &file_id,
                    &token,
                    &file.source,
                    size,
                    progress,
                )
                .await?;
            conn.complete(&self.session, &file_id, sha).await?;
            let _ = self.events.send(SendEvent::FileSent { file_id });
        }
    }
}
