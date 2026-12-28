//! What happens to a received file between its last byte and its final name: is the very same file
//! there already, where does it come from (the Mark of the Web), and how old is it.
//!
//! Finding out whether a file is there already must not turn into a way to ask this device what it
//! has. A sender the user has not verified therefore never hears about it, and gets its answer
//! after a time that depends only on the size it offered, see [`Received::find_copy`].

use std::fs::{self, File, Metadata, OpenOptions};
use std::io::{self, Read};
use std::path::{Path, PathBuf};
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

use aws_lc_rs::digest;
use tokio_util::sync::CancellationToken;

use super::paths::{SafePath, create_dirs, persist_no_replace, unique_names};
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
/// How long the search takes for such senders: this and the time for the file at this rate (bytes
/// per second). Nearly every phone and PC reads and hashes faster.
const STRANGER_TIME: Duration = Duration::from_millis(2);
const STRANGER_RATE: u64 = 100 << 20;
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

/// The files of `size` bytes in `dir` that have the name `name` or one of its numbered variants.
/// Ends at the first name that is not taken. Links do not count and are not followed.
fn candidates(dir: &Path, name: &str, size: u64) -> impl Iterator<Item = PathBuf> {
    unique_names(name, "")
        .take(MAX_CANDIDATES)
        .map(|candidate| dir.join(candidate))
        .map_while(|path| fs::symlink_metadata(&path).ok().map(|meta| (path, meta)))
        .filter(move |(_, meta)| meta.is_file() && meta.len() == size && !is_online_only(meta))
        .map(|(path, _)| path)
}

/// Whether `dir` has a file that could be the wanted one, going by names and sizes alone.
pub(super) fn may_be_there(dir: &Path, name: &str, size: u64) -> bool {
    candidates(dir, name, size).next().is_some()
}

/// Looks in `dir` for a file with this content under `name` or one of its numbered variants. Reads
/// at most `budget` bytes, which it takes off, and gives up when `go_on` says so, which it asks
/// between two pieces of [`CHUNK`] bytes.
pub(super) fn find_same(
    dir: &Path,
    name: &str,
    size: u64,
    sha256: &[u8; 32],
    budget: &mut u64,
    go_on: &dyn Fn() -> bool,
) -> Option<PathBuf> {
    for (n, path) in candidates(dir, name, size).enumerate() {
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

impl Received {
    /// Gives the partial file `part` its real name, or deletes it if that fails or if the same file
    /// is there already. `file` is its open handle, if there still is one. May take a while and
    /// blocks.
    pub(super) fn save(&self, part: &Path, file: Option<File>) -> Result<Saved> {
        self.save_part(part, file).inspect_err(|_| {
            let _ = fs::remove_file(part);
        })
    }

    fn save_part(&self, part: &Path, file: Option<File>) -> Result<Saved> {
        // The folders are checked again, since another program may have put a link in their place
        // while the file was arriving.
        let dir = self.dir()?;
        let copy = self.find_copy(&dir);
        if self.cancel.is_cancelled() {
            return Err(Error::Cancelled);
        }
        if let Some(path) = copy {
            // Closed before it is deleted.
            drop(file);
            let _ = fs::remove_file(part);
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
        self.set_date(part, file);
        // The search can take long enough for the folders to need another look.
        persist_no_replace(part, &self.dir()?, &self.path.name).map(|path| Saved {
            path,
            already_there: false,
        })
    }

    fn dir(&self) -> Result<PathBuf> {
        create_dirs(&self.save_dir, &self.path.dirs, &self.protected)
    }

    /// Looks for the very same file in `dir`.
    ///
    /// The answer of a request ends up later the more there was to read. To someone the user has
    /// not verified that would tell whether this device has a file of this name and size, so for
    /// them the search always takes the same time for the same size: it stops when that is over,
    /// and is waited for if it ends sooner.
    fn find_copy(&self, dir: &Path) -> Option<PathBuf> {
        let (mut budget, time) = if self.trusted {
            (MAX_COMPARE, COMPARE_TIME)
        } else {
            let reading = self.size.saturating_mul(1_000_000) / STRANGER_RATE;
            (
                MAX_COMPARE_STRANGER,
                STRANGER_TIME + Duration::from_micros(reading),
            )
        };
        if self.size > budget {
            return None;
        }
        let end = Instant::now() + time;
        let go_on = || !self.cancel.is_cancelled() && Instant::now() < end;
        let name = &self.path.name;
        let found = find_same(dir, name, self.size, &self.sha256, &mut budget, &go_on);
        while !self.trusted && go_on() {
            let left = end.saturating_duration_since(Instant::now());
            std::thread::sleep(left.min(Duration::from_millis(50)));
        }
        found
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

    fn search(dir: &Path, name: &str, data: &[u8], budget: &mut u64) -> Option<PathBuf> {
        find_same(dir, name, data.len() as u64, &sha(data), budget, &|| true)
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
            let same = find_same(root, "large", size, &sha(&large), &mut budget, go_on);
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
        assert!(!may_be_there(dir.path(), "a.txt", 4));
        assert_eq!(search(dir.path(), "a.txt", b"same", &mut 1000), None);
        assert!(open_regular(&link, OpenOptions::new().write(true)).is_err());
        // The next name counts all the same.
        fs::write(dir.path().join("a (1).txt"), b"same").unwrap();
        assert!(may_be_there(dir.path(), "a.txt", 4));
        assert!(search(dir.path(), "a.txt", b"same", &mut 1000).is_some());
        assert!(!may_be_there(outside.path().parent().unwrap(), "a.txt", 4));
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
            cancel: CancellationToken::new(),
        }
    }

    /// Whether a file is there already must not show in how long a stranger waits.
    #[test]
    fn a_stranger_waits_equally_long_whatever_is_there() {
        let data = vec![1; 2 << 20];
        let other = vec![2; 2 << 20];
        let least = STRANGER_TIME + Duration::from_millis(20);
        for there in [None, Some(&other), Some(&data)] {
            let dir = tempfile::tempdir().unwrap();
            if let Some(there) = there {
                fs::write(dir.path().join("a.bin"), there).unwrap();
            }
            let started = Instant::now();
            received(dir.path(), &data, false).find_copy(dir.path());
            assert!(started.elapsed() >= least, "{:?}", started.elapsed());
        }
    }

    #[test]
    fn a_cancelled_file_is_not_saved() {
        let dir = tempfile::tempdir().unwrap();
        let part = dir.path().join("a.bin.part");
        fs::write(&part, b"data").unwrap();
        let file = received(dir.path(), b"data", false);
        file.cancel.cancel();
        assert!(matches!(file.save(&part, None), Err(Error::Cancelled)));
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
