//! Not sending what the receiver has already (`docs/protocol.md`, "Files that are already there").
//!
//! The receiver names files that it may have. It can name whatever it likes, so each file is read
//! for this at most once, and what the receiver does not confirm in time is sent as usual.

use std::collections::HashSet;
use std::sync::PoisonError;
use std::time::{Duration, Instant};

use hyper::Method;

use super::super::protocol::{MAX_SAME_FILES, SameFile, SameRequest, SameResponse};
use super::batch::Queued;
use super::{
    Connection, KEEPALIVE_PING, REHASH_RATE, SendEvent, Target, Upload, VERIFY_TIMEOUT, backoff,
    is_retryable, json_body, read_json,
};
use crate::error::{Error, Result};

/// Most bytes the receiver is asked to compare in one request, unless a single file is larger. Keeps
/// the answers coming, and lets other connections take a share.
const MAX_SAME_BYTES: u64 = 1 << 30;
/// Longest wait for an answer, on top of the time the receiver may take to read the files.
const SAME_TIMEOUT: Duration = Duration::from_secs(30);

/// How many of the first files, given by their sizes, go in one request.
pub(super) fn count(sizes: impl Iterator<Item = u64>) -> usize {
    let mut total = 0u64;
    sizes
        .take(MAX_SAME_FILES)
        .enumerate()
        .take_while(|(n, size)| {
            total = total.saturating_add(*size);
            *n == 0 || total <= MAX_SAME_BYTES
        })
        .count()
}

impl Upload {
    /// Asks the receiver whether it has these files, and puts those it does not have back in the
    /// queue to be sent. Resumes on a new connection with the pauses and the limit of a single file.
    pub(super) async fn send_same(
        &self,
        conn: &mut Option<Connection>,
        files: Vec<Queued>,
    ) -> Result<()> {
        let mut hashes = Vec::with_capacity(files.len());
        let mut attempt = 0;
        let same = loop {
            let error = match self.same_attempt(conn, &files, &mut hashes).await {
                Ok(same) => break same,
                Err(e) => e,
            };
            // It said that it knows this, and yet does not. The files can still be sent.
            if matches!(error, Error::Protocol(_) | Error::Json(_)) {
                *conn = None;
                break HashSet::new();
            }
            if attempt >= self.retries || !is_retryable(&error) {
                return Err(error);
            }
            // A problem with the file on this device is not fixed by reconnecting.
            if let Some(Queued { file, .. }) = files.get(hashes.len()) {
                match tokio::fs::metadata(&file.source).await {
                    Ok(meta) if meta.len() >= file.size => {}
                    Ok(_) => return Err(error),
                    Err(e) => return Err(e.into()),
                }
            }
            *conn = None;
            attempt += 1;
            // One file stands for all of them, as in a batch.
            if let Some(first) = files.first() {
                let _ = self.events.send(SendEvent::Reconnecting {
                    file_id: first.id.clone(),
                    attempt,
                });
            }
            tokio::time::sleep(backoff(attempt)).await;
        };
        // The app shows the first file as reconnecting until it hears of it again, and that can take
        // a while if it goes to the end of the queue.
        if let Some(first) = files
            .first()
            .filter(|f| attempt > 0 && !same.contains(&f.id))
        {
            let _ = self.events.send(SendEvent::Progress {
                file_id: first.id.clone(),
                sent: 0,
                size: first.file.size,
            });
        }
        for file in files {
            if same.contains(&file.id) {
                self.file_sent(file.id, true);
            } else {
                self.queue
                    .lock()
                    .unwrap_or_else(PoisonError::into_inner)
                    .push(file);
            }
        }
        Ok(())
    }

    pub(super) fn target<'a>(&'a self, file: &'a Queued) -> Target<'a> {
        Target {
            session: &self.session,
            file_id: &file.id,
            token: &file.token,
        }
    }

    /// One try. `hashes` keeps the files that were read already, so that no try reads them again.
    async fn same_attempt(
        &self,
        conn: &mut Option<Connection>,
        files: &[Queued],
        hashes: &mut Vec<[u8; 32]>,
    ) -> Result<HashSet<String>> {
        let conn = self.connected(conn).await?;
        let mut last_request = Instant::now();
        for queued in &files[hashes.len()..] {
            let (target, file) = (self.target(queued), &queued.file);
            if last_request.elapsed() >= KEEPALIVE_PING {
                conn.ping(target).await?;
                last_request = Instant::now();
            }
            hashes.push(conn.hash_file(target, &file.source, file.size).await?);
        }
        let asked = files
            .iter()
            .zip(hashes.iter())
            .map(|(file, sha256)| SameFile {
                id: file.id.clone(),
                sha256: *sha256,
            })
            .collect();
        let size = files
            .iter()
            .fold(0u64, |sum, f| sum.saturating_add(f.file.size));
        let limit = SAME_TIMEOUT + Duration::from_secs(size / REHASH_RATE);
        let same = tokio::time::timeout(limit, conn.same(&self.session, asked)).await??;
        Ok(same.into_iter().collect())
    }
}

impl Connection {
    /// Tells the receiver what the content of files is that it may have already, 1 to 128 of those
    /// in [`OfferResponse::have`](crate::transfer::OfferResponse::have). Returns the ids of the
    /// files that it does have and that need not be sent. Needs a session with the `"skip"` feature.
    pub async fn same(&mut self, session: &str, files: Vec<SameFile>) -> Result<Vec<String>> {
        let path = format!("/api/v1/transfers/{session}/same");
        let body = json_body(&SameRequest { files })?;
        let response = self.send(Method::POST, &path, body, None, None).await?;
        Ok(read_json::<SameResponse>(response).await?.same)
    }

    /// Asks how much the receiver holds of a file that is being read here, so that it closes neither
    /// the connection nor the session as idle. This says that the sender is still at this very
    /// session, which a request for its info would not.
    pub(super) async fn ping(&mut self, target: Target<'_>) -> Result<()> {
        let Target {
            session,
            file_id,
            token,
        } = target;
        let asking = self.upload_status(session, file_id, token);
        tokio::time::timeout(VERIFY_TIMEOUT, asking).await??;
        Ok(())
    }
}
