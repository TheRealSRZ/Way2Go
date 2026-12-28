//! Leaving out files that are already here (`docs/protocol.md`, "Files that are already there").
//!
//! Only senders the user has verified hear of any. For everyone else this answers as it would with
//! an empty save folder, and without looking.
//!
//! A sender can make this device read a file of its own at most once for each file of an offer
//! that the user accepted, and only one with the name and size it offered. What it learns is
//! whether that file has the content it already knows the hash of.

use std::collections::{HashMap, HashSet};
use std::path::PathBuf;
use std::sync::Arc;
use std::time::{Duration, Instant};

use hyper::StatusCode;
use hyper::body::Incoming;
use tokio_util::sync::CancellationToken;

use super::super::paths::{SafePath, existing_dir};
use super::super::place::{MAX_COMPARE, Others, claim_same, may_be_there};
use super::super::protocol::{MAX_SAME_FILES, SameFile, SameRequest, SameResponse};
use super::{FileState, Reply, State, equal_secret_bytes, error, json, own_session, read_json};
use crate::channel::Authenticated;

/// Largest body of a request. Files in full number, with ids of full length, take 21 KB.
const MAX_SAME_BODY: usize = 32 << 10;
/// Longest search for files that may be here already, when an offer is accepted. The sender waits
/// for its answer meanwhile. Files that were not reached are simply sent.
const LOOK_TIME: Duration = Duration::from_secs(2);
/// Longest wait for an earlier request that is still at one of the files, on top of the time that
/// hashing them takes at [`HASH_RATE`]. The sender does not wait longer itself.
const WAIT: Duration = Duration::from_secs(30);
/// Slowest rate at which files are assumed to be hashed, in bytes per second.
const HASH_RATE: u64 = 50 << 20;
/// How often that is looked at.
const WAIT_STEP: Duration = Duration::from_millis(100);

/// Finds out which files of the new session `session_id` may be here already, by names and sizes
/// alone, and returns their ids. The session remembers them: nothing else can be asked about.
pub(super) async fn note_existing(
    state: &State,
    session_id: &str,
    protected: &[PathBuf],
) -> Vec<String> {
    let mut lost = SenderLost::new(state, session_id);
    let (save_dir, others, files) = {
        let inner = state.lock();
        let Some(session) = inner.session.as_ref().filter(|s| s.id == session_id) else {
            return Vec::new();
        };
        let files: Vec<_> = session
            .files
            .iter()
            .map(|(id, slot)| (id.clone(), slot.path.clone(), slot.offer.size))
            .collect();
        (session.save_dir.clone(), session.others.clone(), files)
    };
    let protected = protected.to_vec();
    let look = move || {
        let end = Instant::now() + LOOK_TIME;
        // Most files of a large offer share a few folders.
        let mut dirs: HashMap<Vec<String>, Option<PathBuf>> = HashMap::new();
        let mut have = Vec::new();
        for (id, path, size) in files {
            if Instant::now() >= end {
                break;
            }
            let dir = dirs
                .entry(path.dirs.clone())
                .or_insert_with_key(|parts| existing_dir(&save_dir, parts, &protected));
            let there = |dir: &PathBuf| may_be_there(dir, &path, size, &others);
            if dir.as_ref().is_some_and(there) {
                have.push(id);
            }
        }
        have
    };
    let mut have = tokio::task::spawn_blocking(look).await.unwrap_or_default();
    let mut inner = state.lock();
    let Some(session) = inner.session.as_mut().filter(|s| s.id == session_id) else {
        return Vec::new();
    };
    have.retain(|id| {
        let slot = session.files.get_mut(id);
        slot.map(|slot| slot.have = true).is_some()
    });
    drop(inner);
    lost.answered = true;
    have
}

/// Notes that the sender went away, if the request is dropped before it is answered, so that it is
/// not told that this device is busy when it starts over.
struct SenderLost<'a> {
    state: &'a State,
    session_id: &'a str,
    /// Files that this request is comparing do not keep the session busy any longer.
    stop: CancellationToken,
    answered: bool,
}

impl<'a> SenderLost<'a> {
    fn new(state: &'a State, session_id: &'a str) -> Self {
        Self {
            state,
            session_id,
            stop: CancellationToken::new(),
            answered: false,
        }
    }
}

impl Drop for SenderLost<'_> {
    fn drop(&mut self) {
        if self.answered {
            return;
        }
        let mut inner = self.state.lock();
        self.stop.cancel();
        if let Some(session) = inner.session.as_mut().filter(|s| s.id == self.session_id) {
            session.sender_lost = true;
        }
    }
}

/// `POST /api/v1/transfers/{id}/same`.
///
/// The work and the answer are apart: first every file that is still to be compared is, and then
/// the answer comes from how the files stand. So a sender that lost an answer and asks again gets
/// the same one, and an earlier request that is still at work is waited for, not repeated.
pub(super) async fn same(
    state: &Arc<State>,
    peer: &Authenticated,
    session_id: &str,
    body: Incoming,
) -> Reply {
    let time = state.config().body_timeout;
    let SameRequest { files } = match read_json(body, MAX_SAME_BODY, time).await {
        Ok(request) => request,
        Err(reply) => return reply,
    };
    let mut ids = HashSet::new();
    let different = files.iter().all(|f| ids.insert(f.id.as_str()));
    if files.is_empty() || files.len() > MAX_SAME_FILES || !different {
        return error(StatusCode::BAD_REQUEST, "1 to 128 different files at once");
    }
    let mut lost = SenderLost::new(state, session_id);
    let started = Instant::now();
    let mut found = Vec::new();
    let reply = loop {
        match look(state, peer, session_id, &files, &lost.stop) {
            Look::Answer(_) if found.len() == files.len() => {
                // They may have been the last ones, and only a session that can be resumed is
                // remembered after its end.
                break json(StatusCode::OK, &SameResponse { same: found });
            }
            Look::Answer(reply) => break reply,
            Look::Compare(work) => {
                // Goes on if this request is dropped: the sender will ask again.
                let work = tokio::task::spawn_blocking(move || work.run());
                found.extend(work.await.unwrap_or_default());
            }
            Look::Wait(limit) if started.elapsed() < limit => {
                tokio::time::sleep(WAIT_STEP).await;
            }
            Look::Wait(_) => break error(StatusCode::CONFLICT, "still busy with these files"),
        }
    };
    lost.answered = true;
    reply
}

/// What there is to do for a request.
enum Look {
    Answer(Reply),
    Compare(Work),
    /// Another request is at one of the files. Not worth waiting for longer than this.
    Wait(Duration),
}

fn look(
    state: &Arc<State>,
    peer: &Authenticated,
    session_id: &str,
    files: &[SameFile],
    stop: &CancellationToken,
) -> Look {
    let protected = state.config().protected_dirs;
    state.expire_idle_session();
    let mut inner = state.lock();
    let session = match own_session(&mut inner, peer, session_id) {
        Ok(session) => session,
        Err(reply) => {
            // The last file may have ended the session.
            let finished = inner.finished.as_ref().filter(|f| {
                f.id == session_id && f.peer == peer.peer_fingerprint && f.at.elapsed() <= f.window
            });
            return Look::Answer(finished.map_or(reply, |finished| {
                answer(files, |id| finished.saved.get(id).map(|(_, _, sha)| sha))
            }));
        }
    };
    if !session.agreed.skip {
        return Look::Answer(error(StatusCode::NOT_FOUND, "this was not agreed on"));
    }
    if files.iter().any(|f| !session.files.contains_key(&f.id)) {
        return Look::Answer(error(StatusCode::NOT_FOUND, "no such file"));
    }
    session.last_activity = Instant::now();
    session.sender_lost = false;
    let mut claims = Vec::new();
    let mut busy = false;
    let mut size = 0u64;
    for file in files {
        let Some(slot) = session.files.get_mut(&file.id) else {
            continue;
        };
        size = size.saturating_add(slot.offer.size);
        match &slot.state {
            // Once for each file, or a sender could keep this device reading for ever.
            FileState::Pending if slot.have => {
                slot.have = false;
                slot.state = FileState::Busy { stop: stop.clone() };
                claims.push(Claim {
                    state: state.clone(),
                    session_id: session_id.to_owned(),
                    file: file.clone(),
                    path: slot.path.clone(),
                    size: slot.offer.size,
                    open: true,
                });
            }
            FileState::Busy { .. } => busy = true,
            _ => {}
        }
    }
    if !claims.is_empty() {
        return Look::Compare(Work {
            claims,
            save_dir: session.save_dir.clone(),
            others: session.others.clone(),
            protected,
            cancel: session.cancel.clone(),
        });
    }
    if busy {
        return Look::Wait(WAIT + Duration::from_secs(size / HASH_RATE));
    }
    Look::Answer(answer(files, |id| match &session.files.get(id)?.state {
        FileState::Done { sha256 } => Some(sha256),
        _ => None,
    }))
}

/// Names the files that are saved with the very hash the sender gives.
fn answer<'a>(files: &[SameFile], saved: impl Fn(&str) -> Option<&'a [u8; 32]>) -> Reply {
    let same = files
        .iter()
        .filter(|f| saved(&f.id).is_some_and(|sha| equal_secret_bytes(sha, &f.sha256)))
        .map(|f| f.id.clone())
        .collect();
    json(StatusCode::OK, &SameResponse { same })
}

/// A file to compare. If it turns out to be different, or this is dropped before that is known, it
/// is wanted as before.
struct Claim {
    state: Arc<State>,
    session_id: String,
    file: SameFile,
    path: SafePath,
    size: u64,
    open: bool,
}

impl Drop for Claim {
    fn drop(&mut self) {
        if self.open {
            self.state
                .settle(&self.session_id, &self.file.id, FileState::Pending);
        }
    }
}

/// The files of one request that have to be read.
struct Work {
    claims: Vec<Claim>,
    save_dir: PathBuf,
    others: Arc<Others>,
    protected: Vec<PathBuf>,
    cancel: CancellationToken,
}

impl Work {
    /// Compares the files one after the other and returns the ids of those that are here. Blocks,
    /// for as long as it takes to read them.
    fn run(self) -> Vec<String> {
        let mut same = Vec::new();
        // Each file may be read once. Numbered variants of it share this much more.
        let mut extra = MAX_COMPARE;
        for mut claim in self.claims {
            if self.cancel.is_cancelled() {
                break;
            }
            let Some(dir) = existing_dir(&self.save_dir, &claim.path.dirs, &self.protected) else {
                continue;
            };
            let mut budget = claim.size.saturating_add(extra);
            let sha256 = claim.file.sha256;
            let go_on = || !self.cancel.is_cancelled();
            let content = (claim.size, &sha256);
            let found = claim_same(
                &dir,
                &claim.path,
                content,
                &self.others,
                &mut budget,
                &go_on,
            );
            extra = extra.min(budget);
            if let Some(saved) = found {
                claim.open = false;
                claim
                    .state
                    .file_saved(&claim.session_id, &claim.file.id, saved, sha256);
                same.push(claim.file.id.clone());
            }
        }
        same
    }
}
