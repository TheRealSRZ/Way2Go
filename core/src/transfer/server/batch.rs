//! Receiving many small files in one request (`docs/protocol.md`, "Batches of small files").
//!
//! Every file keeps what an upload of its own has: its token, the path rules, an exclusive
//! partial file, the hash check, a flush to disk before it counts as saved, its own events and
//! its own outcome. Only the round trips are shared.
//!
//! A file is held in memory until all of it and its hash are here (it is small, see
//! [`MAX_BATCH_FILE`]), and then checked, written and moved into place in one go on a thread that
//! may block. So nothing reaches the disk unless it is right, and a batch that breaks off leaves
//! no partial file: its unfinished file simply counts as not received yet.

use std::path::PathBuf;
use std::sync::Arc;
use std::time::{Duration, Instant};

use aws_lc_rs::digest;
use bytes::Bytes;
use http_body_util::BodyExt;
use hyper::body::{Body, Incoming};
use hyper::header::{CONTENT_LENGTH, HeaderMap};
use hyper::{Request, StatusCode};
use tokio::task::JoinSet;
use tokio_util::sync::CancellationToken;

use super::super::paths::SafePath;
use super::super::place::{Others, Received, Saved};
use super::super::protocol::{
    BatchResponse, BatchResult, MAX_BATCH_BODY, MAX_BATCH_FILE, MAX_BATCH_FILES, MAX_FILE_ID_LEN,
    MAX_TOKEN_LEN,
};
use super::{
    FileState, ReceiverConfig, ReceiverEvent, Reply, State, UPLOAD_IDLE_TIMEOUT, count_header,
    create_part, discard_small_body, equal_secret, equal_secret_bytes, error, failure_status, json,
    own_session, with_slot,
};
use crate::channel::Authenticated;
use crate::error::{Error, Result};

/// Files of one batch that are written and flushed at the same time. Most of the time goes into
/// waiting for the disk to confirm a flush, and most file systems confirm several waiting flushes
/// together: 4 halve the time of 1, and 16 were measured to gain nothing more. Also bounds the
/// memory of a batch: this many files, and the one being read.
const SAVERS: usize = 4;
/// The same for senders the user has not verified. Theirs also wait for a while each, see
/// [`Received::begin`], so more of them have to do so together. All the files of a batch together
/// are no larger than its body ([`MAX_BATCH_BODY`]).
const STRANGER_SAVERS: usize = 32;

/// `POST /api/v1/transfers/{id}/batch`.
pub(super) async fn batch(
    state: &Arc<State>,
    peer: &Authenticated,
    session_id: &str,
    req: Request<Incoming>,
) -> Reply {
    let (job, length) = match open(state, peer, session_id, req.headers()) {
        Ok(opened) => opened,
        Err(reply) => {
            discard_small_body(req.into_body()).await;
            return reply;
        }
    };
    let stops = (job.cancel.clone(), job.stop.clone());
    let frames = Frames::new(req.into_body(), length, stops);
    // On its own task for the same reason as a single upload: it ends properly even if this
    // connection drops.
    tokio::spawn(receive(job, frames))
        .await
        .unwrap_or_else(|_| error(StatusCode::INTERNAL_SERVER_ERROR, "batch failed"))
}

/// Checks everything that can be checked before the body, and returns its length too.
fn open(
    state: &Arc<State>,
    peer: &Authenticated,
    session_id: &str,
    headers: &HeaderMap,
) -> std::result::Result<(Arc<Job>, u64), Reply> {
    let length = count_header(headers, CONTENT_LENGTH.as_str())?
        .ok_or_else(|| error(StatusCode::LENGTH_REQUIRED, "a batch needs Content-Length"))?;
    if length > MAX_BATCH_BODY {
        return Err(error(StatusCode::PAYLOAD_TOO_LARGE, "batch too large"));
    }
    let ReceiverConfig {
        protected_dirs: protected,
        search_time,
        ..
    } = state.config();
    let mut inner = state.lock();
    let session = own_session(&mut inner, peer, session_id)?;
    if !session.agreed.batch {
        return Err(error(StatusCode::NOT_FOUND, "batches were not agreed on"));
    }
    session.last_activity = Instant::now();
    let job = Job {
        state: state.clone(),
        peer: peer.clone(),
        session_id: session.id.clone(),
        save_dir: session.save_dir.clone(),
        protected,
        resumable: session.agreed.resumable,
        trusted: session.trusted,
        search_time,
        others: session.others.clone(),
        cancel: session.cancel.clone(),
        stop: CancellationToken::new(),
    };
    Ok((Arc::new(job), length))
}

/// One batch being received.
struct Job {
    state: Arc<State>,
    peer: Authenticated,
    session_id: String,
    save_dir: PathBuf,
    protected: Vec<PathBuf>,
    resumable: bool,
    trusted: bool,
    /// See [`ReceiverConfig::search_time`].
    search_time: Duration,
    others: Arc<Others>,
    /// The session's cancel token.
    cancel: CancellationToken,
    /// Interrupts this batch: the sender is asking about one of its files on a new connection.
    stop: CancellationToken,
}

/// Why a batch ended early.
enum End {
    /// The connection broke off, went quiet or was replaced.
    Interrupted(Error),
    /// The session was cancelled.
    Cancelled,
    /// The sender broke the rules, so nothing more from this request is read.
    Refused(Reply),
}

fn malformed(message: &str) -> End {
    End::Refused(error(StatusCode::BAD_REQUEST, message))
}

/// What to do with the file that follows a header.
enum Next {
    Save(Claim),
    /// Not wanted. Its bytes are skipped, and with `saved` (the hash of the file as it was saved
    /// before) compared, so that a sender who missed the first answer gets the same one again.
    Skip {
        size: u64,
        saved: Option<[u8; 32]>,
        status: StatusCode,
    },
}

/// A file this batch is receiving. If it is dropped before the file is saved or has failed, the
/// file counts as not received, or as failed if its sender cannot send it again.
struct Claim {
    job: Arc<Job>,
    file_id: String,
    path: SafePath,
    size: u64,
    /// The date the sender gives.
    modified: Option<i64>,
    open: bool,
}

impl Drop for Claim {
    fn drop(&mut self) {
        if !self.open {
            return;
        }
        let Job {
            state,
            session_id,
            resumable,
            ..
        } = &*self.job;
        if *resumable {
            state.settle(session_id, &self.file_id, FileState::Pending);
        } else {
            let e = Error::Protocol("the connection broke off".into());
            state.fail_file(session_id, &self.file_id, &e);
        }
    }
}

async fn receive(job: Arc<Job>, mut frames: Frames<Incoming>) -> Reply {
    let mut saving = JoinSet::new();
    let mut results = Vec::new();
    let end = read_files(&job, &mut frames, &mut saving, &mut results).await;
    // Files that arrived whole are saved however the batch ended.
    while let Some(saved) = saving.join_next().await {
        record(&mut results, saved);
    }
    match end {
        Ok(()) if !job.cancel.is_cancelled() => {
            json(StatusCode::OK, &BatchResponse { files: results })
        }
        Ok(()) | Err(End::Cancelled) => error(StatusCode::GONE, "cancelled"),
        Err(End::Interrupted(e)) => error(failure_status(&e), e.to_string()),
        Err(End::Refused(reply)) => {
            discard_small_body(frames.body).await;
            reply
        }
    }
}

/// Reads the files of a batch and hands each to a thread that saves it.
async fn read_files(
    job: &Arc<Job>,
    frames: &mut Frames<Incoming>,
    saving: &mut JoinSet<(usize, Result<()>)>,
    results: &mut Vec<BatchResult>,
) -> std::result::Result<(), End> {
    let savers = if job.trusted { SAVERS } else { STRANGER_SAVERS };
    loop {
        let header = frames
            .header()
            .await
            .inspect_err(|e| broken(job, e, None))?;
        let Some((file_id, token)) = header else {
            return if results.is_empty() {
                Err(malformed("empty batch"))
            } else {
                Ok(())
            };
        };
        if results.len() == MAX_BATCH_FILES {
            return Err(malformed("too many files in a batch"));
        }
        let next = claim(job, &file_id, &token).map_err(End::Refused)?;
        let mut result = BatchResult {
            id: file_id,
            status: StatusCode::INTERNAL_SERVER_ERROR.as_u16(),
            error: Some("could not be saved".into()),
        };
        match next {
            Next::Skip {
                size,
                saved,
                mut status,
            } => {
                let read = frames.skip(size).await;
                let (found, sent) = read.inspect_err(|e| broken(job, e, None))?;
                if saved.is_some_and(|saved| found == saved && sent == saved) {
                    status = StatusCode::NO_CONTENT;
                    result.error = None;
                }
                result.status = status.as_u16();
            }
            Next::Save(claim) => {
                let read = frames.file(claim.size).await;
                let (data, sent) = read.inspect_err(|e| broken(job, e, Some(&claim)))?;
                if claim.size > 0 {
                    job.state.emit(ReceiverEvent::Progress {
                        session: job.session_id.clone(),
                        file_id: claim.file_id.clone(),
                        received: claim.size,
                        size: claim.size,
                    });
                }
                while saving.len() >= savers {
                    if let Some(saved) = saving.join_next().await {
                        record(results, saved);
                    }
                }
                let index = results.len();
                saving.spawn_blocking(move || (index, save(claim, &data, sent)));
            }
        }
        results.push(result);
    }
}

/// Notes the outcome of a file that was being saved. One whose thread panicked stays failed.
fn record(
    results: &mut [BatchResult],
    saved: std::result::Result<(usize, Result<()>), tokio::task::JoinError>,
) {
    let Ok((index, outcome)) = saved else { return };
    let Some(result) = results.get_mut(index) else {
        return;
    };
    (result.status, result.error) = match outcome {
        Ok(()) => (StatusCode::NO_CONTENT.as_u16(), None),
        Err(e) => (failure_status(&e).as_u16(), Some(e.to_string())),
    };
}

/// Tells the app and the session that the sender went away, if that is why the batch ended.
fn broken(job: &Job, end: &End, claim: Option<&Claim>) {
    if !job.resumable || !matches!(end, End::Interrupted(_)) {
        return;
    }
    {
        let mut inner = job.state.lock();
        let session = inner.session.as_mut().filter(|s| s.id == job.session_id);
        let Some(session) = session else { return };
        session.sender_lost = true;
        // Files that arrived whole may still be on their way to the disk. They must not make the
        // receiver look busy to a sender that starts over.
        job.stop.cancel();
    }
    if let Some(claim) = claim {
        job.state.emit(ReceiverEvent::Interrupted {
            session: job.session_id.clone(),
            file_id: claim.file_id.clone(),
        });
    }
}

/// Checks a file's id, token and state, and reserves it for this batch if it is still wanted.
fn claim(job: &Arc<Job>, file_id: &str, token: &str) -> std::result::Result<Next, Reply> {
    with_slot(
        &job.state,
        &job.peer,
        &job.session_id,
        file_id,
        |session, file_id| {
            let slot = session
                .files
                .get_mut(file_id)
                .expect("checked by with_slot");
            if !equal_secret(token, &slot.token) {
                return Err(error(StatusCode::FORBIDDEN, "wrong token"));
            }
            let size = slot.offer.size;
            if size > MAX_BATCH_FILE {
                return Err(error(StatusCode::BAD_REQUEST, "file too large for a batch"));
            }
            let skip = |saved, status| Next::Skip {
                size,
                saved,
                status,
            };
            Ok(match &slot.state {
                FileState::Pending => {
                    slot.state = FileState::Busy {
                        stop: job.stop.clone(),
                    };
                    Next::Save(Claim {
                        job: job.clone(),
                        file_id: file_id.to_owned(),
                        path: slot.path.clone(),
                        size,
                        modified: slot.offer.modified,
                        open: true,
                    })
                }
                FileState::Done { sha256 } => skip(Some(*sha256), StatusCode::CONFLICT),
                FileState::Failed => skip(None, StatusCode::GONE),
                // Another request is at it, or began it: the sender has to ask about it first.
                _ => skip(None, StatusCode::CONFLICT),
            })
        },
    )
}

/// Checks a whole file against the sender's hash and saves it, on a thread that may block.
fn save(mut claim: Claim, data: &[u8], sent: [u8; 32]) -> Result<()> {
    let job = claim.job.clone();
    let outcome = write(&claim, data, sent);
    // The session may have been cancelled meanwhile. Then these find nothing to change.
    match &outcome {
        Ok(saved) => {
            job.state
                .file_saved(&job.session_id, &claim.file_id, saved.clone(), sent);
        }
        Err(Error::Cancelled) => {}
        Err(e) => job.state.fail_file(&job.session_id, &claim.file_id, e),
    }
    claim.open = false;
    outcome.map(drop)
}

fn write(claim: &Claim, data: &[u8], sent: [u8; 32]) -> Result<Saved> {
    let job = &claim.job;
    let found = digest::digest(&digest::SHA256, data);
    if !equal_secret_bytes(found.as_ref(), &sent) {
        return Err(Error::HashMismatch);
    }
    let cancelled = || {
        if job.cancel.is_cancelled() {
            Err(Error::Cancelled)
        } else {
            Ok(())
        }
    };
    cancelled()?;
    let placing = Received {
        save_dir: job.save_dir.clone(),
        path: claim.path.clone(),
        protected: job.protected.clone(),
        size: claim.size,
        sha256: sent,
        modified: claim.modified,
        trusted: job.trusted,
        search_time: job.search_time,
        others: job.others.clone(),
        cancel: job.cancel.clone(),
    }
    .begin();
    let (part, mut file) = create_part(&job.save_dir, &claim.path, &job.protected)?;
    // Each file is flushed on its own, before it gets its name, like any other upload: "saved" in
    // the answer means that a power cut right after it takes nothing away.
    let written = std::io::Write::write_all(&mut file, data)
        .and_then(|()| file.sync_all())
        .map_err(Error::from)
        .and_then(|()| cancelled());
    if let Err(e) = written {
        // Closed before it is deleted.
        drop(file);
        let _ = std::fs::remove_file(&part);
        return Err(e);
    }
    placing.save(&part, Some(file))
}

/// Takes a batch's body apart. Every length is checked before anything is allocated for it.
struct Frames<B> {
    body: B,
    /// What has arrived and is not used yet.
    chunk: Bytes,
    /// Bytes of the body that are still to come after `chunk`.
    left: u64,
    cancel: CancellationToken,
    stop: CancellationToken,
}

impl<B> Frames<B>
where
    B: Body<Data = Bytes> + Unpin,
    B::Error: Into<Error>,
{
    /// Reads a body of `length` bytes until the first token (cancelled) or the second (stop).
    fn new(body: B, length: u64, stops: (CancellationToken, CancellationToken)) -> Self {
        Self {
            body,
            chunk: Bytes::new(),
            left: length,
            cancel: stops.0,
            stop: stops.1,
        }
    }

    /// Waits until `chunk` holds something. `false` at the end of the body.
    async fn fill(&mut self) -> std::result::Result<bool, End> {
        while self.chunk.is_empty() {
            let frame = tokio::select! {
                () = self.cancel.cancelled() => return Err(End::Cancelled),
                () = self.stop.cancelled() => {
                    return Err(End::Interrupted(Error::Protocol(
                        "replaced by a newer request".into(),
                    )));
                }
                frame = tokio::time::timeout(UPLOAD_IDLE_TIMEOUT, self.body.frame()) => frame,
            };
            let data = match frame {
                Err(_) => return Err(End::Interrupted(Error::Timeout)),
                Ok(None) => return Ok(false),
                Ok(Some(Err(e))) => return Err(End::Interrupted(e.into())),
                // Trailers carry nothing Way2Go uses.
                Ok(Some(Ok(frame))) => frame.into_data().unwrap_or_default(),
            };
            self.left = self
                .left
                .checked_sub(data.len() as u64)
                .ok_or_else(|| malformed("longer than its Content-Length"))?;
            self.chunk = data;
        }
        Ok(true)
    }

    /// Passes the next `len` bytes to `sink` as they arrive.
    async fn take(
        &mut self,
        len: u64,
        mut sink: impl FnMut(&[u8]),
    ) -> std::result::Result<(), End> {
        // Refused before waiting for bytes that cannot come.
        if len > self.left + self.chunk.len() as u64 {
            return Err(malformed("batch ends inside a file"));
        }
        let mut wanted = len;
        while wanted > 0 {
            if !self.fill().await? {
                return Err(malformed("batch ends inside a file"));
            }
            let n = usize::try_from(wanted)
                .unwrap_or(usize::MAX)
                .min(self.chunk.len());
            sink(&self.chunk.split_to(n));
            wanted -= n as u64;
        }
        Ok(())
    }

    async fn array<const N: usize>(&mut self) -> std::result::Result<[u8; N], End> {
        let mut out = [0u8; N];
        let mut at = 0;
        self.take(N as u64, |bytes| {
            out[at..at + bytes.len()].copy_from_slice(bytes);
            at += bytes.len();
        })
        .await?;
        Ok(out)
    }

    /// One byte with a length from 1 to `max`, and that many bytes of text.
    async fn text(&mut self, max: usize) -> std::result::Result<String, End> {
        let [len] = self.array().await?;
        if len == 0 || usize::from(len) > max {
            return Err(malformed("bad length in a batch"));
        }
        let mut text = Vec::with_capacity(len.into());
        self.take(len.into(), |bytes| text.extend_from_slice(bytes))
            .await?;
        String::from_utf8(text).map_err(|_| malformed("bad text in a batch"))
    }

    /// The next file's id and token, or `None` at the end of the batch.
    async fn header(&mut self) -> std::result::Result<Option<(String, String)>, End> {
        if !self.fill().await? {
            return Ok(None);
        }
        let id = self.text(MAX_FILE_ID_LEN).await?;
        let token = self.text(MAX_TOKEN_LEN).await?;
        Ok(Some((id, token)))
    }

    /// The next file and the hash the sender gives for it. `size` comes from the offer and is at
    /// most [`MAX_BATCH_FILE`].
    async fn file(&mut self, size: u64) -> std::result::Result<(Vec<u8>, [u8; 32]), End> {
        let mut data = Vec::new();
        self.take(size, |bytes| {
            if data.capacity() == 0 {
                data.reserve_exact(usize::try_from(size).unwrap_or(0));
            }
            data.extend_from_slice(bytes);
        })
        .await?;
        Ok((data, self.array().await?))
    }

    /// Skips a file. Returns the hash of its bytes and the one the sender gives.
    async fn skip(&mut self, size: u64) -> std::result::Result<([u8; 32], [u8; 32]), End> {
        let mut hash = digest::Context::new(&digest::SHA256);
        self.take(size, |bytes| hash.update(bytes)).await?;
        let mut found = [0u8; 32];
        found.copy_from_slice(hash.finish().as_ref());
        Ok((found, self.array().await?))
    }
}

#[cfg(test)]
mod tests {
    use http_body_util::StreamBody;
    use hyper::body::Frame;

    use super::super::super::protocol::push_batch_header;
    use super::*;

    /// `bytes` as a body that arrives `step` bytes at a time and claims to be `length` long.
    fn frames(
        bytes: &[u8],
        step: usize,
        length: u64,
    ) -> Frames<impl Body<Data = Bytes, Error = Error> + Unpin> {
        let chunks: Vec<_> = bytes
            .chunks(step)
            .map(|c| Ok::<_, Error>(Frame::data(Bytes::copy_from_slice(c))))
            .collect();
        let body = StreamBody::new(futures_util::stream::iter(chunks));
        Frames::new(body, length, Default::default())
    }

    fn sha(data: &[u8]) -> [u8; 32] {
        let mut out = [0u8; 32];
        out.copy_from_slice(digest::digest(&digest::SHA256, data).as_ref());
        out
    }

    #[tokio::test]
    async fn files_come_out_as_they_went_in_however_they_are_cut_up() {
        let files: [&[u8]; 3] = [b"first", b"", b"the third one"];
        let mut body = Vec::new();
        for (i, data) in files.iter().enumerate() {
            push_batch_header(&mut body, &i.to_string(), "secret").unwrap();
            body.extend_from_slice(data);
            body.extend_from_slice(&sha(data));
        }
        for step in 1..=body.len() {
            let mut frames = frames(&body, step, body.len() as u64);
            for (i, data) in files.iter().enumerate() {
                let (id, token) = frames.header().await.ok().unwrap().unwrap();
                assert_eq!((id, token.as_str()), (i.to_string(), "secret"));
                if i == 1 {
                    let (found, sent) = frames.skip(data.len() as u64).await.ok().unwrap();
                    assert_eq!((found, sent), (sha(data), sha(data)));
                } else {
                    let (got, sent) = frames.file(data.len() as u64).await.ok().unwrap();
                    assert_eq!((got.as_slice(), sent), (*data, sha(data)));
                }
            }
            assert!(frames.header().await.ok().unwrap().is_none());
        }
    }

    #[tokio::test]
    async fn garbage_ends_the_batch_without_waiting_or_guessing() {
        // Any bytes at all: every step either works or ends the request.
        for seed in 0..500u32 {
            let bytes: Vec<u8> = (0..400u32)
                .map(|i| sha(&(seed * 1000 + i).to_be_bytes())[0] >> (seed % 8))
                .collect();
            let mut frames = frames(&bytes, 7, bytes.len() as u64);
            for _ in 0..400 {
                match frames.header().await {
                    Ok(Some((id, token))) => {
                        assert!(id.len() <= MAX_FILE_ID_LEN && token.len() <= MAX_TOKEN_LEN);
                        if frames.file(5).await.is_err() {
                            break;
                        }
                    }
                    Ok(None) | Err(End::Refused(_)) => break,
                    Err(End::Interrupted(_) | End::Cancelled) => panic!("not what happened"),
                }
            }
        }
        // More than was announced is refused, and so is a file that cannot fit in what is left.
        assert!(matches!(
            frames(b"abcd", 4, 3).header().await,
            Err(End::Refused(_))
        ));
        let mut short = frames(b"\x01a\x01b1234", 8, 8);
        assert!(short.header().await.ok().unwrap().is_some());
        assert!(matches!(
            short.file(MAX_BATCH_FILE).await,
            Err(End::Refused(_))
        ));
    }
}
