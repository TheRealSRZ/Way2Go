//! Sending many small files in one request (`docs/protocol.md`, "Batches of small files").

use std::collections::VecDeque;
use std::io::Read;
use std::sync::Arc;
use std::sync::atomic::{AtomicU64, Ordering};

use aws_lc_rs::digest;
use bytes::Bytes;
use http_body_util::{BodyExt, StreamBody};
use hyper::body::Frame;
use hyper::{Method, StatusCode};
use tokio::sync::{mpsc, oneshot};

use super::super::protocol::{
    BatchResponse, BatchResult, MAX_BATCH_BYTES, MAX_BATCH_FILE, MAX_BATCH_FILES, MAX_TOKEN_LEN,
    push_batch_header,
};
use super::same;
use super::{
    Body, CHUNK, COMPLETE_TIMEOUT, Connection, OutgoingFile, RESUME_CHECK_TIMEOUT, SendEvent,
    Upload, backoff, is_retryable, read_json, refusal, stalled,
};
use crate::error::{Error, Result};

/// After this many files in a row that the receiver does not have, the rest of an interrupted
/// batch is sent again without asking about each. The receiver takes the files of a batch in
/// order and saves only a few at a time, so it can hardly have a later one, and if it does, it
/// recognises it by its hash.
const ENOUGH_MISSING: usize = 8;

/// Room for a piece: [`CHUNK`] bytes, and a header or hash that may go past it.
const PIECE_BUFFER: usize = CHUNK + 256;

/// A file on its way to the receiver.
pub(super) struct Queued {
    pub(super) id: String,
    pub(super) file: OutgoingFile,
    pub(super) token: String,
}

/// One request's worth of files.
pub(super) enum Work {
    File(Queued),
    Batch(Vec<Queued>),
    /// Files that the receiver may have already.
    Same(Vec<Queued>),
}

/// The files that no lane has taken yet.
pub(super) struct Queue {
    batches: bool,
    /// Files that are asked about before they are sent.
    maybe: VecDeque<Queued>,
    small: VecDeque<Queued>,
    large: VecDeque<Queued>,
    small_bytes: u64,
}

impl Queue {
    /// An empty queue. Without `batches` every file travels alone.
    pub(super) fn new(batches: bool) -> Self {
        Self {
            batches,
            maybe: VecDeque::new(),
            small: VecDeque::new(),
            large: VecDeque::new(),
            small_bytes: 0,
        }
    }

    /// Whether a file travels in a batch. The token is the receiver's choice. One that does not fit
    /// a batch works as before.
    fn is_small(&self, file: &Queued) -> bool {
        self.batches && file.file.size <= MAX_BATCH_FILE && file.token.len() <= MAX_TOKEN_LEN
    }

    /// Adds a file that the receiver says it may have already.
    pub(super) fn push_maybe(&mut self, file: Queued) {
        self.maybe.push_back(file);
    }

    pub(super) fn push(&mut self, file: Queued) {
        if self.is_small(&file) {
            self.small_bytes = self.small_bytes.saturating_add(file.file.size);
            self.small.push_back(file);
        } else {
            self.large.push_back(file);
        }
    }

    /// About how many requests the files take, to know how many lanes are worth connecting. Files
    /// that may turn out to be there already count as if they were not.
    pub(super) fn requests(&self) -> usize {
        let maybe_small = self.maybe.iter().filter(|f| self.is_small(f));
        let (small, bytes) = maybe_small
            .fold((self.small.len(), self.small_bytes), |(count, bytes), f| {
                (count + 1, bytes.saturating_add(f.file.size))
            });
        let large = self.large.len() + self.maybe.len() + self.small.len() - small;
        let by_size = usize::try_from(bytes.div_ceil(MAX_BATCH_BYTES));
        let batches = small.div_ceil(MAX_BATCH_FILES);
        large + batches.max(by_size.unwrap_or(usize::MAX))
    }

    /// The next work for a lane that would rather have small files, or large ones. The first also
    /// begins with what may not have to be sent at all, which mostly waits as well.
    pub(super) fn next(&mut self, small_first: bool) -> Option<Work> {
        if small_first && let Some(work) = self.next_same() {
            return Some(work);
        }
        self.next_upload(small_first).or_else(|| self.next_same())
    }

    fn next_same(&mut self) -> Option<Work> {
        let count = same::count(self.maybe.iter().map(|f| f.file.size));
        (count > 0).then(|| Work::Same(self.maybe.drain(..count).collect()))
    }

    fn next_upload(&mut self, small_first: bool) -> Option<Work> {
        let large = |queue: &mut Self| queue.large.pop_front().map(Work::File);
        if !small_first && let Some(work) = large(self) {
            return Some(work);
        }
        let mut bytes = 0;
        let fits = |f: &&Queued| {
            bytes += f.file.size;
            bytes <= MAX_BATCH_BYTES
        };
        let count = self
            .small
            .iter()
            .take(MAX_BATCH_FILES)
            .take_while(fits)
            .count();
        if count == 0 {
            large(self)
        } else {
            Some(Work::Batch(self.small.drain(..count).collect()))
        }
    }
}

/// Why a try at a batch failed.
enum Failure {
    /// A new connection may help.
    Retry(Error),
    Final(Error),
}

impl From<Error> for Failure {
    fn from(e: Error) -> Self {
        if is_retryable(&e) {
            Self::Retry(e)
        } else {
            Self::Final(e)
        }
    }
}

impl Upload {
    /// Sends small files together. When the connection drops, asks the receiver which of them it
    /// has and sends the others again, with the pauses and the limit of a single file.
    pub(super) async fn send_batch(
        &self,
        conn: &mut Option<Connection>,
        mut files: Vec<Queued>,
    ) -> Result<()> {
        let mut attempt = 0;
        loop {
            let error = match self.batch_attempt(conn, &mut files, attempt > 0).await {
                Ok(()) => return Ok(()),
                Err(Failure::Final(e)) => return Err(e),
                Err(Failure::Retry(e)) => e,
            };
            if attempt >= self.retries {
                return Err(error);
            }
            *conn = None;
            attempt += 1;
            // One file stands for the batch: a line for each would say the same many times.
            if let Some(first) = files.first() {
                let _ = self.events.send(SendEvent::Reconnecting {
                    file_id: first.id.clone(),
                    attempt,
                });
            }
            tokio::time::sleep(backoff(attempt)).await;
        }
    }

    /// One try at a batch. Takes the files that the receiver confirms out of `files`.
    async fn batch_attempt(
        &self,
        conn: &mut Option<Connection>,
        files: &mut Vec<Queued>,
        resuming: bool,
    ) -> std::result::Result<(), Failure> {
        let conn = self.connected(conn).await?;
        if resuming {
            self.drop_saved(conn, files).await?;
        }
        if files.is_empty() {
            return Ok(());
        }
        let results = self.put_batch(conn, files).await?;
        let same = |(file, result): (&Queued, &BatchResult)| file.id == result.id;
        if results.len() != files.len() || !files.iter().zip(&results).all(same) {
            return Err(Error::Protocol("answer does not match the batch".into()).into());
        }
        let mut failure = None;
        let mut missing = Vec::new();
        for (file, result) in files.drain(..).zip(results) {
            if result.status == StatusCode::NO_CONTENT.as_u16() {
                self.file_sent(file.id, false);
                continue;
            }
            missing.push(file);
            // Trying again is pointless if any of them can never work.
            if !matches!(failure, Some(Failure::Final(_))) {
                let status = StatusCode::from_u16(result.status).unwrap_or_default();
                let error = refusal(status, || result.error.unwrap_or_default());
                failure = Some(error.into());
            }
        }
        *files = missing;
        failure.map_or(Ok(()), Err)
    }

    /// Asks the receiver about the files of an interrupted batch and takes out those it has saved.
    async fn drop_saved(
        &self,
        conn: &mut Connection,
        files: &mut Vec<Queued>,
    ) -> std::result::Result<(), Failure> {
        let mut missing = 0;
        let mut at = 0;
        while at < files.len() && missing < ENOUGH_MISSING {
            let Queued { id, file, token } = &files[at];
            let check = conn.upload_status(&self.session, id, token);
            let status = tokio::time::timeout(RESUME_CHECK_TIMEOUT, check)
                .await
                .map_err(Error::from)??;
            if !status.complete {
                missing += 1;
                at += 1;
                continue;
            }
            // Confirms that what it has is this very file.
            let sha = conn
                .hash_file(self.target(&files[at]), &file.source, file.size)
                .await
                .map_err(Failure::Final)?;
            tokio::time::timeout(COMPLETE_TIMEOUT, conn.complete(&self.session, id, sha))
                .await
                .map_err(Error::from)??;
            missing = 0;
            // At most a batch's worth of moves, and only after an interruption.
            self.file_sent(files.remove(at).id, false);
        }
        Ok(())
    }

    /// Reads the files and sends them in one request.
    async fn put_batch(
        &self,
        conn: &mut Connection,
        files: &[Queued],
    ) -> std::result::Result<Vec<BatchResult>, Failure> {
        let mut length = 0;
        let mut sources = Vec::with_capacity(files.len());
        for Queued { id, file, token } in files {
            let mut header = Vec::with_capacity(2 + id.len() + token.len());
            push_batch_header(&mut header, id, token)?;
            length += header.len() as u64 + file.size + digest::SHA256_OUTPUT_LEN as u64;
            sources.push(Source {
                header,
                file: file.clone(),
            });
        }
        let sent = Arc::new(AtomicU64::new(0));
        let (problem_tx, mut problem) = oneshot::channel();
        // One piece ready while another is on its way.
        let (pieces_tx, pieces) = mpsc::channel(1);
        tokio::task::spawn_blocking(move || read_files(&sources, &pieces_tx, problem_tx));
        let progress = {
            let events = self.events.clone();
            let files: Vec<_> = files.iter().map(|f| (f.id.clone(), f.file.size)).collect();
            let sent = sent.clone();
            move |piece: &Piece| {
                sent.fetch_add(piece.data.len() as u64, Ordering::Relaxed);
                for &(index, sent) in &piece.progress {
                    let (id, size) = &files[index];
                    let _ = events.send(SendEvent::Progress {
                        file_id: id.clone(),
                        sent,
                        size: *size,
                    });
                }
            }
        };
        let request = conn.batch(&self.session, length, body(pieces, progress));
        let result = tokio::select! {
            result = request => result,
            e = stalled(&sent, self.stall_timeout) => Err(e),
        };
        result.map_err(|e| match problem.try_recv() {
            // A problem with a file on this device is not fixed by reconnecting.
            Ok(local) => Failure::Final(local),
            Err(_) => e.into(),
        })
    }
}

impl Connection {
    /// Sends a whole batch that is already in memory: for each file what
    /// [`push_batch_header`](crate::transfer::protocol::push_batch_header) writes, its bytes and
    /// their SHA-256. Returns what became of each. Needs a session with the `"batch"` feature.
    pub async fn upload_batch(
        &mut self,
        session: &str,
        frames: Vec<u8>,
    ) -> Result<Vec<BatchResult>> {
        let length = frames.len() as u64;
        let body = http_body_util::Full::new(Bytes::from(frames))
            .map_err(|never| match never {})
            .boxed();
        self.batch(session, length, body).await
    }

    async fn batch(&mut self, session: &str, length: u64, body: Body) -> Result<Vec<BatchResult>> {
        let path = format!("/api/v1/transfers/{session}/batch");
        let response = self
            .send(Method::POST, &path, body, Some(length), None)
            .await?;
        Ok(read_json::<BatchResponse>(response).await?.files)
    }
}

/// A file as the reading thread needs it.
struct Source {
    header: Vec<u8>,
    file: OutgoingFile,
}

/// A stretch of a batch's body.
struct Piece {
    data: Vec<u8>,
    /// How far this brings which files, by their place in the batch.
    progress: Vec<(usize, u64)>,
}

/// A request body of the pieces that arrive in `pieces`. `None` breaks the request off.
fn body(
    pieces: mpsc::Receiver<Option<Piece>>,
    progress: impl Fn(&Piece) + Send + Sync + 'static,
) -> Body {
    let stream =
        futures_util::stream::unfold((pieces, progress), |(mut pieces, progress)| async move {
            let next = match pieces.recv().await? {
                Some(piece) => {
                    progress(&piece);
                    Ok(Frame::data(Bytes::from(piece.data)))
                }
                None => Err(std::io::Error::other("a file could not be read")),
            };
            Some((next, (pieces, progress)))
        });
    StreamBody::new(stream).boxed()
}

/// Reads the files of a batch in order, on a thread that may block, into pieces of about
/// [`CHUNK`]: one for many tiny files, several for a larger one. Reports the first file that
/// cannot be read in `problem` before it breaks the request off.
fn read_files(
    files: &[Source],
    pieces: &mpsc::Sender<Option<Piece>>,
    problem: oneshot::Sender<Error>,
) {
    let mut out = Pieces {
        out: pieces,
        data: Vec::with_capacity(PIECE_BUFFER),
        progress: Vec::new(),
    };
    for (index, source) in files.iter().enumerate() {
        match out.add(index, source) {
            Ok(true) => {}
            // The request is over.
            Ok(false) => return,
            Err(e) => {
                let _ = problem.send(e.into());
                let _ = pieces.blocking_send(None);
                return;
            }
        }
    }
    out.flush();
}

struct Pieces<'a> {
    out: &'a mpsc::Sender<Option<Piece>>,
    data: Vec<u8>,
    progress: Vec<(usize, u64)>,
}

impl Pieces<'_> {
    /// Adds one file. `false` if nobody wants more.
    fn add(&mut self, index: usize, source: &Source) -> std::io::Result<bool> {
        let size = source.file.size;
        let mut file = std::fs::File::open(&source.file.source)?;
        let mut hash = digest::Context::new(&digest::SHA256);
        self.data.extend_from_slice(&source.header);
        let mut done = 0;
        while done < size {
            if self.data.len() >= CHUNK && !self.flush() {
                return Ok(false);
            }
            let start = self.data.len();
            let room = CHUNK.saturating_sub(start).max(1);
            let want = usize::try_from(size - done).unwrap_or(room).min(room);
            self.data.resize(start + want, 0);
            let n = file.read(&mut self.data[start..])?;
            if n == 0 {
                return Err(std::io::Error::new(
                    std::io::ErrorKind::UnexpectedEof,
                    "file got shorter while sending",
                ));
            }
            self.data.truncate(start + n);
            hash.update(&self.data[start..]);
            done += n as u64;
            match self.progress.last_mut() {
                Some((last, sent)) if *last == index => *sent = done,
                _ => self.progress.push((index, done)),
            }
        }
        self.data.extend_from_slice(hash.finish().as_ref());
        Ok(self.data.len() < CHUNK || self.flush())
    }

    /// Hands over what is there. `false` if nobody wants it.
    fn flush(&mut self) -> bool {
        if self.data.is_empty() {
            return true;
        }
        let piece = Piece {
            data: std::mem::replace(&mut self.data, Vec::with_capacity(PIECE_BUFFER)),
            progress: std::mem::take(&mut self.progress),
        };
        self.out.blocking_send(Some(piece)).is_ok()
    }
}

#[cfg(test)]
mod tests {
    use super::super::super::protocol::MAX_SAME_FILES;
    use super::*;

    fn queue(sizes: &[u64], batches: bool) -> Queue {
        let mut queue = Queue::new(batches);
        for (i, &size) in sizes.iter().enumerate() {
            queue.push(Queued {
                id: i.to_string(),
                file: OutgoingFile {
                    source: "x".into(),
                    name: "x".into(),
                    folder: None,
                    size,
                    modified: None,
                },
                token: "t".into(),
            });
        }
        queue
    }

    /// How many files each piece of work has, and whether it is a batch.
    fn drain(mut queue: Queue, small_first: bool) -> Vec<(usize, bool)> {
        std::iter::from_fn(|| queue.next(small_first))
            .map(|work| match work {
                Work::File(_) => (1, false),
                Work::Batch(files) | Work::Same(files) => (files.len(), true),
            })
            .collect()
    }

    #[test]
    fn small_files_are_packed_within_the_limits() {
        let tiny = vec![10; 300];
        assert_eq!(queue(&tiny, true).requests(), 3);
        let packed = drain(queue(&tiny, true), true);
        assert_eq!(packed, [(128, true), (128, true), (44, true)]);
        // Eight of 1 MiB fill a batch.
        let full = vec![MAX_BATCH_FILE; 9];
        assert_eq!(queue(&full, true).requests(), 2);
        assert_eq!(drain(queue(&full, true), true), [(8, true), (1, true)]);
        // Without the feature, everything travels alone.
        assert_eq!(drain(queue(&[10, 10], false), true), [(1, false); 2]);
    }

    #[test]
    fn files_that_may_be_there_are_asked_about_in_groups() {
        let sizes = [5, 1 << 30, 1, 3 << 30, 7, 9];
        let filled = || {
            let mut filled = queue(&[8], true);
            let mut maybe = queue(&sizes, false);
            filled.maybe.append(&mut maybe.large);
            filled
        };
        // Four small files in one batch, and two large ones.
        assert_eq!(filled().requests(), 3);
        // At most 1 GiB at a time, unless it is a single file.
        let groups = [(1, true), (1, true), (1, true), (1, true), (2, true)];
        let upload = [(1, true)];
        assert_eq!(drain(filled(), true), [&groups[..], &upload].concat());
        assert_eq!(drain(filled(), false), [&upload[..], &groups].concat());
        assert_eq!(same::count([1; 300].into_iter()), MAX_SAME_FILES);
        assert_eq!(same::count([u64::MAX, u64::MAX].into_iter()), 1);
        assert_eq!(same::count(std::iter::empty()), 0);
    }

    #[test]
    fn lanes_share_out_large_and_small_files() {
        let mixed = [MAX_BATCH_FILE + 1, 5, 1 << 30, 5];
        let small_first = drain(queue(&mixed, true), true);
        assert_eq!(small_first, [(2, true), (1, false), (1, false)]);
        let large_first = drain(queue(&mixed, true), false);
        assert_eq!(large_first, [(1, false), (1, false), (2, true)]);
    }
}
