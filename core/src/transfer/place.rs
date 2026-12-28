//! What happens to a received file between its last byte and its final name: is the very same file
//! there already, where does it come from (the Mark of the Web), and how old is it.
//!
//! Finding out whether a file is there already must not turn into a way to ask this device what it
//! has. A sender the user has not verified therefore never hears about it, and does not get its
//! answer sooner or later for it either, see [`Aside`].

use std::collections::HashSet;
use std::fs::{self, File, Metadata, OpenOptions};
use std::io::{self, Read};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicUsize, Ordering};
use std::sync::{Arc, Mutex, MutexGuard, PoisonError, mpsc};
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

use aws_lc_rs::digest;
use tokio_util::sync::CancellationToken;

use super::paths::{
    PathKey, SafePath, create_dirs, existing_dir, persist_no_replace, unique_names,
};
use crate::error::{Error, Result};

/// Names looked at (`name`, `name (1)`, ...) when searching for a copy of a file.
const MAX_CANDIDATES: usize = 32;
/// Most bytes read to find out whether a file that has just arrived is there already. A larger file
/// is simply saved. The sender waits for the answer meanwhile, at most 60 seconds.
pub(super) const MAX_COMPARE: u64 = 1 << 30;
/// Longest such search. What it could not finish counts as different, so the file is saved.
const COMPARE_TIME: Duration = Duration::from_secs(30);
/// [`MAX_COMPARE`] for senders the user has not verified. Lower, because they always wait for as
/// long as the search may take.
const MAX_COMPARE_STRANGER: u64 = 256 << 20;
/// How long the search may take for such senders: this
/// ([`ReceiverConfig::search_time`](super::server::ReceiverConfig::search_time)) and the time for
/// the file at [`STRANGER_RATE`]. Opening a file takes a moment when a virus scanner looks at it
/// first or a hard disk has to find it. More would slow down every transfer from such a sender.
pub(super) const SEARCH_TIME: Duration = Duration::from_millis(50);
/// Bytes per second. Nearly every phone and PC reads and hashes faster.
const STRANGER_RATE: u64 = 100 << 20;
/// How long after the end of the search such a sender gets its answer. Enough to give a file its
/// name, or not, without a difference.
const STRANGER_MARGIN: Duration = Duration::from_millis(5);
/// Most searches for such a sender that run at once. One that is over time but still waits for the
/// disk counts until it notices. Has to be more than a sender's connections have files being saved
/// at once, or some would be saved a second time without having been looked for.
const MAX_ASIDE: usize = 128;
/// Read size when hashing.
const CHUNK: usize = 1 << 20;
/// Oldest date a sender can give a file, 1980-01-01 in Unix milliseconds: the first one that every
/// file system can store.
const OLDEST_DATE: i64 = 315_532_800_000;
/// How far in the future a file's date may be, for clocks and time zones that are a little off.
const NEWEST_DATE: Duration = Duration::from_secs(24 * 60 * 60);

/// When a file was last changed, in Unix milliseconds, if the file system knows.
pub(super) fn modified_ms(meta: &Metadata) -> Option<i64> {
    let modified = meta.modified().ok()?;
    match modified.duration_since(UNIX_EPOCH) {
        Ok(after) => i64::try_from(after.as_millis()).ok(),
        Err(before) => i64::try_from(before.duration().as_millis())
            .ok()
            .map(|ms| -ms),
    }
}

/// The date a sender gives for a file, unless it makes no sense.
fn sensible_date(ms: i64, now: SystemTime) -> Option<SystemTime> {
    if ms < OLDEST_DATE {
        return None;
    }
    let date = UNIX_EPOCH.checked_add(Duration::from_millis(u64::try_from(ms).ok()?))?;
    (date <= now.checked_add(NEWEST_DATE)?).then_some(date)
}

/// Opens `path` if it is a regular file, and never through a link.
fn open_regular(path: &Path, options: &mut OpenOptions) -> io::Result<(File, Metadata)> {
    let not_a_file = || io::Error::new(io::ErrorKind::InvalidInput, "not a regular file");
    // Looked at first, because merely opening something else, such as a pipe, can block.
    let seen = fs::symlink_metadata(path)?;
    if !seen.is_file() {
        return Err(not_a_file());
    }
    #[cfg(windows)]
    std::os::windows::fs::OpenOptionsExt::custom_flags(options, FILE_FLAG_OPEN_REPARSE_POINT);
    let file = options.open(path)?;
    let opened = file.metadata()?;
    if !opened.is_file() {
        return Err(not_a_file());
    }
    // The path could have become a link between the two calls.
    #[cfg(unix)]
    if !same_inode(&seen, &opened) {
        return Err(not_a_file());
    }
    Ok((file, opened))
}

/// Opens a link itself instead of what it points to.
#[cfg(windows)]
const FILE_FLAG_OPEN_REPARSE_POINT: u32 = 0x0020_0000;

#[cfg(unix)]
fn same_inode(a: &Metadata, b: &Metadata) -> bool {
    use std::os::unix::fs::MetadataExt;
    (a.dev(), a.ino()) == (b.dev(), b.ino())
}

/// Whether reading the file would first fetch it from the internet, as with a OneDrive file that is
/// kept only online. A sender must not be able to set off such downloads.
#[cfg(windows)]
fn is_online_only(meta: &Metadata) -> bool {
    const OFFLINE: u32 = 0x1000;
    const RECALL_ON_OPEN: u32 = 0x0004_0000;
    const RECALL_ON_DATA_ACCESS: u32 = 0x0040_0000;
    std::os::windows::fs::MetadataExt::file_attributes(meta)
        & (OFFLINE | RECALL_ON_OPEN | RECALL_ON_DATA_ACCESS)
        != 0
}

#[cfg(not(windows))]
fn is_online_only(_: &Metadata) -> bool {
    false
}

/// What the files of one offer are called, and where those that have arrived ended up. Two files of
/// one offer never become one, even if they are the same.
#[derive(Default)]
pub(super) struct Others {
    offered: HashSet<PathKey>,
    used: Mutex<HashSet<PathKey>>,
    /// How many searches run aside.
    searches: AtomicUsize,
}

impl Others {
    /// Takes a moment of computing for a large offer.
    pub(super) fn new<'a>(offered: impl Iterator<Item = &'a SafePath>) -> Self {
        Self {
            offered: offered.map(SafePath::key).collect(),
            ..Self::default()
        }
    }

    fn used(&self) -> MutexGuard<'_, HashSet<PathKey>> {
        self.used.lock().unwrap_or_else(PoisonError::into_inner)
    }

    /// Whether the file `name`, next to where `wanted` goes, belongs to another file of the offer:
    /// because it has that one's name, or because that one was saved there.
    fn have(&self, wanted: &SafePath, name: &str) -> bool {
        let key = wanted.sibling(name).key();
        (name != wanted.name && self.offered.contains(&key)) || self.used().contains(&key)
    }

    /// Makes the existing file at `path` the place of `wanted`, unless another file got there first.
    fn claim(&self, wanted: &SafePath, path: &Path) -> bool {
        let name = path.file_name().and_then(|n| n.to_str());
        name.is_some_and(|name| self.used().insert(wanted.sibling(name).key()))
    }

    /// Runs `save`, which gives `wanted` a new name, so that nobody can take the new file for one
    /// that was there before.
    fn save(&self, wanted: &SafePath, save: impl FnOnce() -> Result<PathBuf>) -> Result<PathBuf> {
        let mut used = self.used();
        let path = save()?;
        if let Some(name) = path.file_name().and_then(|n| n.to_str()) {
            used.insert(wanted.sibling(name).key());
        }
        Ok(path)
    }
}

/// The files of `size` bytes in `dir` that have the name `wanted` or one of its numbered variants.
/// Ends at the first name that is not taken. Links do not count and are not followed, and neither do
/// the other files of the offer.
fn candidates(
    dir: &Path,
    wanted: &SafePath,
    size: u64,
    others: &Others,
) -> impl Iterator<Item = PathBuf> {
    unique_names(&wanted.name, "")
        .take(MAX_CANDIDATES)
        .map_while(|name| {
            let path = dir.join(&name);
            let meta = fs::symlink_metadata(&path).ok()?;
            Some((name, path, meta))
        })
        .filter(move |(name, _, meta)| {
            meta.is_file()
                && meta.len() == size
                && !is_online_only(meta)
                && !others.have(wanted, name)
        })
        .map(|(_, path, _)| path)
}

/// Whether `dir` has a file that could be the wanted one, going by names and sizes alone.
pub(super) fn may_be_there(dir: &Path, wanted: &SafePath, size: u64, others: &Others) -> bool {
    candidates(dir, wanted, size, others).next().is_some()
}

/// Looks in `dir` for a file with this content under the name `wanted` or one of its numbered
/// variants. Reads at most `budget` bytes, which it takes off, and gives up when `go_on` says so,
/// which it asks between two pieces of [`CHUNK`] bytes.
///
/// What it returns still has to be claimed ([`Others::claim`]).
fn find_same(
    dir: &Path,
    wanted: &SafePath,
    (size, sha256): (u64, &[u8; 32]),
    others: &Others,
    budget: &mut u64,
    go_on: &dyn Fn() -> bool,
) -> Option<PathBuf> {
    for (n, path) in candidates(dir, wanted, size, others).enumerate() {
        *budget = budget.checked_sub(size)?;
        if n > 0 && !go_on() {
            return None;
        }
        if has_content(&path, size, sha256, go_on) {
            return Some(path);
        }
    }
    None
}

/// [`find_same`] for a file that has not been sent. The one it finds counts as saved from then on.
pub(super) fn claim_same(
    dir: &Path,
    wanted: &SafePath,
    content: (u64, &[u8; 32]),
    others: &Others,
    budget: &mut u64,
    go_on: &dyn Fn() -> bool,
) -> Option<Saved> {
    find_same(dir, wanted, content, others, budget, go_on)
        .filter(|path| go_on() && others.claim(wanted, path))
        .map(|path| Saved {
            path,
            already_there: true,
        })
}

/// Whether `path` is a regular file of `size` bytes with this SHA-256. One that cannot be read, or
/// changes meanwhile, is not.
fn has_content(path: &Path, size: u64, sha256: &[u8; 32], go_on: &dyn Fn() -> bool) -> bool {
    let Ok((file, before)) = open_regular(path, OpenOptions::new().read(true)) else {
        return false;
    };
    if before.len() != size || hash(&file, size, go_on).as_ref() != Some(sha256) {
        return false;
    }
    // The arrived file is about to be thrown away for this one. So is it still there, and is it
    // still what was read?
    let (Ok(now), Ok(at_path)) = (file.metadata(), fs::symlink_metadata(path)) else {
        return false;
    };
    let unchanged = |meta: &Metadata| {
        meta.is_file() && meta.len() == size && meta.modified().ok() == before.modified().ok()
    };
    #[cfg(unix)]
    if !same_inode(&now, &at_path) {
        return false;
    }
    unchanged(&now) && unchanged(&at_path)
}

/// SHA-256 of the first `len` bytes of `file`, or `None` if they cannot be read or `go_on` says to
/// stop.
fn hash(file: &File, len: u64, go_on: &dyn Fn() -> bool) -> Option<[u8; 32]> {
    let mut reader = file;
    let mut hash = digest::Context::new(&digest::SHA256);
    let mut buf = vec![0u8; usize::try_from(len).unwrap_or(CHUNK).min(CHUNK)];
    let mut left = len;
    while left > 0 {
        let want = usize::try_from(left).unwrap_or(CHUNK).min(buf.len());
        reader.read_exact(&mut buf[..want]).ok()?;
        hash.update(&buf[..want]);
        left -= want as u64;
        if left > 0 && !go_on() {
            return None;
        }
    }
    let mut out = [0u8; 32];
    out.copy_from_slice(hash.finish().as_ref());
    Some(out)
}

/// A file that has arrived completely and matched the sender's hash.
#[derive(Clone)]
pub(super) struct Received {
    pub(super) save_dir: PathBuf,
    pub(super) path: SafePath,
    pub(super) protected: Vec<PathBuf>,
    pub(super) size: u64,
    pub(super) sha256: [u8; 32],
    /// The date the sender gives, as it came.
    pub(super) modified: Option<i64>,
    /// Whether the user has verified the sender.
    pub(super) trusted: bool,
    /// How long to look for a copy if not, on top of the time to read it.
    pub(super) search_time: Duration,
    pub(super) others: Arc<Others>,
    /// The session's cancel token.
    pub(super) cancel: CancellationToken,
}

/// Where a received file ended up.
#[derive(Debug, Clone, PartialEq, Eq)]
pub(super) struct Saved {
    pub(super) path: PathBuf,
    /// The file was there already, and the arrived one is gone.
    pub(super) already_there: bool,
}

/// A search for the same file on behalf of someone the user has not verified.
///
/// The longer there is to read, the later an answer could come, and that would tell whether this
/// device has a file of this name and size. So the search runs on a thread of its own, and the time
/// to wait for it depends only on the size: what it finds later is not used, and what it finds
/// sooner is not used sooner.
struct Aside {
    found: mpsc::Receiver<Option<PathBuf>>,
    end: Instant,
}

/// Counts a running search in [`MAX_ASIDE`].
struct Running(Arc<Others>);

impl Running {
    fn new(others: &Arc<Others>) -> Option<Self> {
        // Counted first, so that it is taken off again also if there are too many.
        let running = Self(others.clone());
        (others.searches.fetch_add(1, Ordering::Relaxed) < MAX_ASIDE).then_some(running)
    }
}

impl Drop for Running {
    fn drop(&mut self) {
        self.0.searches.fetch_sub(1, Ordering::Relaxed);
    }
}

impl Aside {
    fn start(file: &Received) -> Self {
        let reading = file.size.saturating_mul(1_000_000) / STRANGER_RATE;
        let end = Instant::now() + file.search_time + Duration::from_micros(reading);
        let (found_tx, found) = mpsc::channel();
        if let Some(running) = Running::new(&file.others) {
            let file = file.clone();
            // If there is no thread to be had, the file counts as not there.
            let _ = std::thread::Builder::new()
                .name("way2go-search".into())
                .spawn(move || {
                    let _running = running;
                    let go_on = || !file.cancel.is_cancelled() && Instant::now() < end;
                    let _ = found_tx.send(file.find(MAX_COMPARE_STRANGER, &go_on));
                });
        }
        Self { found, end }
    }

    /// Waits until the time is up, or `cancel`, and returns what was found by then.
    fn wait(self, cancel: &CancellationToken) -> Option<PathBuf> {
        sleep_until(self.end, cancel);
        self.found.try_recv().ok().flatten()
    }
}

/// Blocks until `end`, or until `cancel`.
fn sleep_until(end: Instant, cancel: &CancellationToken) {
    while !cancel.is_cancelled() {
        let left = end.saturating_duration_since(Instant::now());
        if left.is_zero() {
            return;
        }
        std::thread::sleep(left.min(Duration::from_millis(50)));
    }
}

/// A received file on its way to its name.
pub(super) struct Placing {
    file: Received,
    aside: Option<Aside>,
}

impl Received {
    /// Begins to look for the same file, if that has to happen aside. Best called before the file is
    /// written, so that the time does not add up. [`Placing::save`] does the rest.
    pub(super) fn begin(self) -> Placing {
        let aside = !self.trusted && self.size <= MAX_COMPARE_STRANGER;
        Placing {
            aside: aside.then(|| Aside::start(&self)),
            file: self,
        }
    }

    fn dir(&self) -> Result<PathBuf> {
        create_dirs(&self.save_dir, &self.path.dirs, &self.protected)
    }

    /// Looks for the very same file where this one goes.
    fn find(&self, mut budget: u64, go_on: &dyn Fn() -> bool) -> Option<PathBuf> {
        let dir = existing_dir(&self.save_dir, &self.path.dirs, &self.protected)?;
        let content = (self.size, &self.sha256);
        find_same(&dir, &self.path, content, &self.others, &mut budget, go_on)
    }
}

impl Placing {
    /// Gives the partial file `part` its real name, or deletes it if that fails or if the same file
    /// is there already. `open` is its open handle, if there still is one. May take a while and
    /// blocks.
    pub(super) fn save(self, part: &Path, open: Option<File>) -> Result<Saved> {
        let Self { file, aside } = self;
        let stranger = aside.is_some();
        let copy = if let Some(aside) = aside {
            aside.wait(&file.cancel)
        } else if file.trusted {
            let end = Instant::now() + COMPARE_TIME;
            let go_on = || !file.cancel.is_cancelled() && Instant::now() < end;
            file.find(MAX_COMPARE, &go_on)
        } else {
            None
        };
        let answer = Instant::now() + STRANGER_MARGIN;
        let saved = file.place(part, open, copy).inspect_err(|_| {
            let _ = fs::remove_file(part);
        });
        if stranger {
            sleep_until(answer, &file.cancel);
        }
        saved
    }
}

impl Received {
    /// Puts the file in its place, now that `copy`, if any, was found to be the same.
    fn place(&self, part: &Path, open: Option<File>, copy: Option<PathBuf>) -> Result<Saved> {
        if self.cancel.is_cancelled() {
            return Err(Error::Cancelled);
        }
        if let Some(path) = copy.filter(|path| self.others.claim(&self.path, path)) {
            // Closed before it is deleted.
            drop(open);
            self.throw_away(part);
            return Ok(Saved {
                path,
                already_there: true,
            });
        }
        if !self.trusted {
            mark_as_downloaded(part);
        }
        // Last of all, since everything else changes it, and never on a part that stays one: the
        // sweep for leftover parts goes by their dates.
        self.set_date(part, open);
        // The folders are checked again, since another program may have put a link in their place
        // while the file was arriving.
        let dir = self.dir()?;
        let save = || persist_no_replace(part, &dir, &self.path.name);
        self.others.save(&self.path, save).map(|path| Saved {
            path,
            already_there: false,
        })
    }

    /// Deletes the part of a file that was there already. A file system can take its time for a
    /// large one, so someone the user has not verified does not wait for it.
    fn throw_away(&self, part: &Path) {
        if !self.trusted {
            let part = part.to_path_buf();
            let deleting = std::thread::Builder::new()
                .name("way2go-delete".into())
                .spawn(move || fs::remove_file(part));
            if deleting.is_ok() {
                return;
            }
        }
        let _ = fs::remove_file(part);
    }

    /// Gives the partial file the date it had on the sending device. Not worth failing for: the
    /// file is fine without, and some file systems refuse.
    fn set_date(&self, part: &Path, file: Option<File>) {
        let date = self
            .modified
            .and_then(|ms| sensible_date(ms, SystemTime::now()));
        let Some(date) = date else { return };
        let file = file.map_or_else(
            || open_regular(part, OpenOptions::new().write(true)).map(|(file, _)| file),
            Ok,
        );
        if let Ok(file) = file {
            let _ = file.set_modified(date);
        }
    }
}

/// Marks a file as coming from someone else's device, so that Windows checks a program and asks
/// before it runs it, and Office opens a document in Protected View. The mark is a second stream
/// of the same file, so it stays when the file is renamed. File systems without streams (FAT32,
/// exFAT) cannot keep it, which is no reason to refuse the file.
#[cfg(windows)]
fn mark_as_downloaded(part: &Path) {
    use std::io::Write;
    use std::os::windows::fs::OpenOptionsExt;

    let mut stream = part.as_os_str().to_owned();
    stream.push(":Zone.Identifier");
    let _ = OpenOptions::new()
        .write(true)
        .create(true)
        .truncate(true)
        .custom_flags(FILE_FLAG_OPEN_REPARSE_POINT)
        .open(stream)
        .and_then(|mut stream| stream.write_all(b"[ZoneTransfer]\r\nZoneId=3\r\n"));
}

#[cfg(not(windows))]
fn mark_as_downloaded(_: &Path) {}

#[cfg(test)]
mod tests {
    use super::*;

    fn sha(data: &[u8]) -> [u8; 32] {
        let mut out = [0u8; 32];
        out.copy_from_slice(digest::digest(&digest::SHA256, data).as_ref());
        out
    }

    fn path(name: &str) -> SafePath {
        SafePath::new(name, None).unwrap()
    }

    fn search(dir: &Path, name: &str, data: &[u8], budget: &mut u64) -> Option<PathBuf> {
        let content = (data.len() as u64, &sha(data));
        let others = Others::default();
        find_same(dir, &path(name), content, &others, budget, &|| true)
    }

    #[cfg(unix)]
    fn there(dir: &Path, name: &str, size: u64) -> bool {
        may_be_there(dir, &path(name), size, &Others::default())
    }

    #[test]
    fn dates_that_make_no_sense_are_ignored() {
        let now = UNIX_EPOCH + Duration::from_secs(1_800_000_000);
        let now_ms = 1_800_000_000_000;
        let day = 24 * 60 * 60 * 1000;
        for (ms, fine) in [
            (now_ms, true),
            (OLDEST_DATE, true),
            (now_ms + day, true),
            (OLDEST_DATE - 1, false),
            (0, false),
            (-1, false),
            (now_ms + day + 1, false),
            (i64::MAX, false),
            (i64::MIN, false),
        ] {
            assert_eq!(sensible_date(ms, now).is_some(), fine, "{ms}");
        }
        // A clock that starts at 1970 again gives no date rather than a wrong one.
        assert_eq!(sensible_date(now_ms, UNIX_EPOCH), None);
    }

    #[test]
    fn a_file_date_is_read_before_and_after_1970() {
        let dir = tempfile::tempdir().unwrap();
        let file = File::create(dir.path().join("a")).unwrap();
        for (date, ms) in [
            (UNIX_EPOCH + Duration::from_millis(1_234_567), 1_234_567),
            (UNIX_EPOCH - Duration::from_secs(60), -60_000),
        ] {
            file.set_modified(date).unwrap();
            assert_eq!(modified_ms(&file.metadata().unwrap()), Some(ms));
        }
    }

    #[test]
    fn a_copy_is_found_under_its_name_or_a_numbered_one() {
        let dir = tempfile::tempdir().unwrap();
        let root = dir.path();
        let put = |name: &str, data: &[u8]| fs::write(root.join(name), data).unwrap();
        let mut budget = 1000;
        assert_eq!(search(root, "a.txt", b"same", &mut budget), None);
        // Behind a gap, so nobody looks there.
        put("a (2).txt", b"same");
        put("a.txt", b"else");
        assert_eq!(search(root, "a.txt", b"same", &mut budget), None);
        put("a (1).txt", b"longer");
        assert_eq!(
            search(root, "a.txt", b"same", &mut budget),
            Some(root.join("a (2).txt"))
        );
        // Only files of the right size were read: `a.txt` twice and `a (2).txt` once.
        assert_eq!(budget, 1000 - 12);
        put("empty", b"");
        assert!(search(root, "empty", b"", &mut 0).is_some());
    }

    #[test]
    fn reading_is_bounded() {
        let dir = tempfile::tempdir().unwrap();
        let root = dir.path();
        for n in 0..40 {
            let name = if n == 0 {
                "a".to_owned()
            } else {
                format!("a ({n})")
            };
            fs::write(root.join(name), [n]).unwrap();
        }
        assert!(search(root, "a", &[31], &mut 1000).is_some());
        assert!(search(root, "a", &[32], &mut 1000).is_none(), "too far");
        let mut budget = 5;
        assert!(search(root, "a", &[20], &mut budget).is_none());
        assert_eq!(budget, 0);
        // Stopped after the first piece of a larger file.
        let large = vec![7; CHUNK + 1];
        fs::write(root.join("large"), &large).unwrap();
        let size = large.len() as u64;
        let mut budget = size;
        let go_on: [&dyn Fn() -> bool; 2] = [&|| true, &|| false];
        for (go_on, found) in go_on.into_iter().zip([true, false]) {
            budget = budget.max(size);
            let content = (size, &sha(&large));
            let others = Others::default();
            let same = find_same(root, &path("large"), content, &others, &mut budget, go_on);
            assert_eq!(same.is_some(), found);
        }
    }

    #[cfg(unix)]
    #[test]
    fn links_are_neither_copies_nor_opened() {
        let dir = tempfile::tempdir().unwrap();
        let outside = tempfile::tempdir().unwrap();
        let target = outside.path().join("secret");
        fs::write(&target, b"same").unwrap();
        let link = dir.path().join("a.txt");
        std::os::unix::fs::symlink(&target, &link).unwrap();
        assert!(!there(dir.path(), "a.txt", 4));
        assert_eq!(search(dir.path(), "a.txt", b"same", &mut 1000), None);
        assert!(open_regular(&link, OpenOptions::new().write(true)).is_err());
        // The next name counts all the same.
        fs::write(dir.path().join("a (1).txt"), b"same").unwrap();
        assert!(there(dir.path(), "a.txt", 4));
        assert!(search(dir.path(), "a.txt", b"same", &mut 1000).is_some());
        assert!(!there(outside.path(), "a.txt", 4));
    }

    fn received(root: &Path, data: &[u8], trusted: bool) -> Received {
        Received {
            save_dir: root.to_path_buf(),
            path: SafePath::new("a.bin", None).unwrap(),
            protected: Vec::new(),
            size: data.len() as u64,
            sha256: sha(data),
            modified: Some(1_000_000_000_000),
            trusted,
            // Enough for a computer that is busy with other tests.
            search_time: Duration::from_secs(2),
            others: Arc::default(),
            cancel: CancellationToken::new(),
        }
    }

    /// Whether a file is there already must not show in how long a stranger waits.
    #[test]
    fn a_stranger_waits_equally_long_whatever_is_there() {
        let data = vec![1; 8 << 20];
        let other = vec![2; 8 << 20];
        let time = Duration::from_millis(2080);
        for there in [None, Some(&other), Some(&data)] {
            let dir = tempfile::tempdir().unwrap();
            if let Some(there) = there {
                fs::write(dir.path().join("a.bin"), there).unwrap();
            }
            let part = dir.path().join("a.bin.part");
            fs::write(&part, &data).unwrap();
            let started = Instant::now();
            let placing = received(dir.path(), &data, false).begin();
            let decided = placing.aside.as_ref().unwrap().end;
            assert!(decided >= started + time);
            let saved = placing.save(&part, None).unwrap();
            assert_eq!(saved.already_there, there == Some(&data));
            assert!(Instant::now() >= decided + STRANGER_MARGIN);
        }
        // Too large to be looked for, so there is nothing to wait for either.
        let mut large = received(Path::new("nowhere"), b"", false);
        large.size = MAX_COMPARE_STRANGER + 1;
        assert!(large.begin().aside.is_none());
    }

    /// A search that is not done in time neither holds up the answer nor changes it.
    #[test]
    fn a_strangers_search_that_takes_too_long_is_given_up() {
        let end = Instant::now() + Duration::from_millis(30);
        let (found_tx, found) = mpsc::channel();
        let late = std::thread::spawn(move || {
            std::thread::sleep(Duration::from_secs(2));
            let _ = found_tx.send(Some(PathBuf::from("late")));
        });
        let cancel = CancellationToken::new();
        assert_eq!(Aside { found, end }.wait(&cancel), None);
        assert!(Instant::now() >= end);
        assert!(!late.is_finished(), "it was waited for");

        // Nor do more and more of them pile up.
        let others = Arc::new(Others::default());
        let mut running: Vec<_> = (0..MAX_ASIDE).map(|_| Running::new(&others)).collect();
        assert!(running.iter().all(Option::is_some));
        assert!(Running::new(&others).is_none());
        running.pop();
        assert!(Running::new(&others).is_some());
    }

    #[test]
    fn two_files_of_an_offer_never_become_one() {
        let dir = tempfile::tempdir().unwrap();
        let root = dir.path();
        let others = Arc::new(Others::new([path("a.txt"), path("A (1).txt")].iter()));
        let save = |name: &str| {
            let part = root.join("part");
            fs::write(&part, b"same").unwrap();
            let file = Received {
                path: path(name),
                others: others.clone(),
                ..received(root, b"same", true)
            };
            file.begin().save(&part, None).unwrap()
        };
        fs::write(root.join("a.txt"), b"else").unwrap();
        // Goes where the other file would, which must not take it for its own later.
        assert_eq!(save("a.txt").path, root.join("a (1).txt"));
        let second = save("a (1).txt");
        assert!(!second.already_there);
        assert_eq!(second.path, root.join("a (1) (1).txt"));

        // One that was there under the other file's name is that one's, however it is spelled.
        let others = Others::new([path("b.txt"), path("B (1).txt")].iter());
        fs::write(root.join("b.txt"), b"longer").unwrap();
        fs::write(root.join("b (1).txt"), b"same").unwrap();
        assert!(!may_be_there(root, &path("b.txt"), 4, &others));
        assert!(may_be_there(root, &path("b (1).txt"), 4, &others));
        let claim = |name: &str| others.claim(&path(name), &root.join("b (1).txt"));
        assert!(claim("b (1).txt"));
        assert!(!claim("b (1).txt"), "only once");
        assert!(!may_be_there(root, &path("b (1).txt"), 4, &others));
    }

    #[test]
    fn a_cancelled_file_is_not_saved() {
        let dir = tempfile::tempdir().unwrap();
        let part = dir.path().join("a.bin.part");
        fs::write(&part, b"data").unwrap();
        let file = received(dir.path(), b"data", false);
        file.cancel.cancel();
        assert!(matches!(
            file.begin().save(&part, None),
            Err(Error::Cancelled)
        ));
        assert_eq!(fs::read_dir(dir.path()).unwrap().count(), 0);
    }

    /// A link in place of the partial file does not lead the date to another file.
    #[cfg(unix)]
    #[test]
    fn the_date_is_never_set_through_a_link() {
        let dir = tempfile::tempdir().unwrap();
        let outside = tempfile::tempdir().unwrap();
        let victim = outside.path().join("victim");
        fs::write(&victim, b"data").unwrap();
        let before = fs::metadata(&victim).unwrap().modified().unwrap();
        let part = dir.path().join("a.bin.part");
        std::os::unix::fs::symlink(&victim, &part).unwrap();
        received(dir.path(), b"data", true).set_date(&part, None);
        assert_eq!(fs::metadata(&victim).unwrap().modified().unwrap(), before);
    }

    #[cfg(windows)]
    #[test]
    fn only_a_strangers_file_is_marked_and_keeps_its_date() {
        for trusted in [true, false] {
            for with_handle in [true, false] {
                let dir = tempfile::tempdir().unwrap();
                let part = dir.path().join("a.bin.part");
                fs::write(&part, b"data").unwrap();
                let handle = with_handle.then(|| {
                    let options = OpenOptions::new().write(true).to_owned();
                    options.open(&part).unwrap()
                });
                let saved = received(dir.path(), b"data", trusted)
                    .begin()
                    .save(&part, handle)
                    .unwrap();
                let mut stream = saved.path.clone().into_os_string();
                stream.push(":Zone.Identifier");
                let mark = fs::read_to_string(stream).ok();
                let expected = "[ZoneTransfer]\r\nZoneId=3\r\n";
                assert_eq!(mark.as_deref(), (!trusted).then_some(expected));
                assert_eq!(fs::read(&saved.path).unwrap(), b"data");
                let meta = fs::metadata(&saved.path).unwrap();
                assert_eq!(modified_ms(&meta), Some(1_000_000_000_000));
            }
        }
    }
}
