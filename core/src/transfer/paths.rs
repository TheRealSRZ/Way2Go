//! Turning names from the network into safe paths inside the save folder, and putting received
//! files on disk without ever following a planted link or replacing an existing file.
//!
//! A malicious sender may offer names such as `../../.bashrc`, `C:\Windows\x`, `CON`,
//! `photo.jpg.` (which Windows silently turns into `photo.jpg`), `a:b` (an NTFS alternate data
//! stream), `PROGRA~1` (an 8.3 short name that can alias another file) or `．．` (fullwidth dots,
//! which some programs fold into `..`). Every component is checked against Windows and Unix
//! rules, and anything doubtful is rejected rather than rewritten, so a file can never land
//! outside the save folder. Names are used exactly as offered: nothing is percent-decoded.

use std::collections::HashSet;
use std::fs::{self, File, OpenOptions};
use std::io;
use std::path::{Path, PathBuf};
use std::time::{Duration, SystemTime};

use aws_lc_rs::digest;
use unicode_normalization::UnicodeNormalization;

use crate::error::{Error, Result};

/// Longest single file or folder name, in bytes (the common file system limit).
const MAX_COMPONENT_BYTES: usize = 255;
/// Longest ending of a name that is kept when the name has to be shortened.
const MAX_EXTENSION_BYTES: usize = 64;
/// Deepest folder nesting accepted in an offer.
pub const MAX_DEPTH: usize = 32;
/// Longest folder and file name of one entry together, in bytes: Linux and Android refuse longer
/// paths anyway.
pub const MAX_PATH_BYTES: usize = 4096;
/// Characters Windows does not allow in names, plus both path separators.
pub(crate) const FORBIDDEN: &[char] = &['/', '\\', ':', '*', '?', '"', '<', '>', '|'];
/// Characters that look like `/` or `\` but are not folded into them by Unicode normalisation.
/// They have no place in a file name and only serve to make a name look like a path.
pub(crate) const SEPARATOR_LOOKALIKES: &[char] = &[
    '\u{2044}', // FRACTION SLASH
    '\u{2215}', // DIVISION SLASH
    '\u{2216}', // SET MINUS
    '\u{29F5}', // REVERSE SOLIDUS OPERATOR
    '\u{29F8}', // BIG SOLIDUS
    '\u{29F9}', // BIG REVERSE SOLIDUS
];
/// Bidirectional overrides and isolates, which can make `gpj.exe` display as `exe.jpg`.
const BIDI_CONTROLS: &[char] = &[
    '\u{202A}', '\u{202B}', '\u{202C}', '\u{202D}', '\u{202E}', '\u{2066}', '\u{2067}', '\u{2068}',
    '\u{2069}',
];
/// Device names Windows reserves, with or without an extension.
const RESERVED: &[&str] = &[
    "CON", "PRN", "AUX", "NUL", "CONIN$", "CONOUT$", "CLOCK$", "COM0", "COM1", "COM2", "COM3",
    "COM4", "COM5", "COM6", "COM7", "COM8", "COM9", "COM¹", "COM²", "COM³", "LPT0", "LPT1", "LPT2",
    "LPT3", "LPT4", "LPT5", "LPT6", "LPT7", "LPT8", "LPT9", "LPT¹", "LPT²", "LPT³",
];
/// Most numbered variants (`name (1).ext`, ...) tried for one name.
const MAX_UNIQUE: u32 = 10_000;
/// Most directory entries one sweep for leftover partial files looks at.
const MAX_SWEEP_ENTRIES: usize = 100_000;

/// A file's place relative to the save folder, made only of checked components.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SafePath {
    /// Folders, outermost first. Empty for a plain file.
    pub dirs: Vec<String>,
    /// File name.
    pub name: String,
}

impl SafePath {
    /// Checks a file name and its optional relative folder (`Trip/Day 1/`).
    pub fn new(name: &str, folder: Option<&str>) -> Result<Self> {
        if name.len() + folder.map_or(0, str::len) > MAX_PATH_BYTES {
            return Err(Error::InvalidPath("path too long".into()));
        }
        check_component(name)?;
        let mut dirs = Vec::new();
        if let Some(folder) = folder.filter(|f| !f.is_empty()) {
            let folder = folder.strip_suffix('/').unwrap_or(folder);
            for part in folder.split('/') {
                check_component(part)?;
                dirs.push(part.to_owned());
                if dirs.len() > MAX_DEPTH {
                    return Err(Error::InvalidPath("folders nested too deeply".into()));
                }
            }
        }
        Ok(Self {
            dirs,
            name: name.to_owned(),
        })
    }

    /// The folder this file goes in, under `root`.
    #[must_use]
    pub fn dir_under(&self, root: &Path) -> PathBuf {
        let mut dir = root.to_path_buf();
        dir.extend(&self.dirs);
        dir
    }

    /// The relative path, with `/` separators, for display.
    #[must_use]
    pub fn display(&self) -> String {
        let mut parts = self.dirs.clone();
        parts.push(self.name.clone());
        parts.join("/")
    }

    /// The file `name` in the same folder. Only for comparing: `name` is not checked.
    pub(super) fn sibling(&self, name: &str) -> Self {
        Self {
            dirs: self.dirs.clone(),
            name: name.to_owned(),
        }
    }

    /// A key that paths share if a file system could take them for the same.
    pub(super) fn key(&self) -> PathKey {
        self.keys().1
    }

    /// One key for each folder on the way, outermost first, and one for the file itself. Paths
    /// that a case-insensitive file system with Unicode normalisation sees as the same get the
    /// same key. Keys are hashes, so that they stay small however long the names are and
    /// however much folding expands them (one character can become eighteen).
    fn keys(&self) -> (Vec<PathKey>, PathKey) {
        let mut hash = digest::Context::new(&digest::SHA256);
        let folders = self
            .dirs
            .iter()
            .map(|part| {
                hash.update(fold(part).as_bytes());
                let key = path_key(hash.clone());
                // Never part of a checked name, folded or not.
                hash.update(b"/");
                key
            })
            .collect();
        hash.update(fold(&self.name).as_bytes());
        (folders, path_key(hash))
    }
}

/// SHA-256 of a folded relative path.
pub(super) type PathKey = [u8; 32];

fn path_key(hash: digest::Context) -> PathKey {
    let mut key = [0u8; 32];
    key.copy_from_slice(hash.finish().as_ref());
    key
}

/// Folds a checked name so that names a file system may treat as equal get the same key:
/// compatibility normalisation (NFKC, which also merges NFC and NFD forms) and then lower case.
/// This is broader than what NTFS, APFS or Android's case-folding storage merge, so it may refuse
/// a few offers that would have been fine, but never misses a real clash.
pub(crate) fn fold(part: &str) -> String {
    part.nfkc().flat_map(fold_case).collect()
}

/// Lower case by way of upper case, because some letters differ in only one of them: `σ` and `ς` are
/// both `Σ`. Letters without a single upper case one stay (`ß`), and so does the dotless `ı`: file
/// systems tell these from `SS` and `i`, and real folders have both.
fn fold_case(c: char) -> impl Iterator<Item = char> {
    let mut upper = c.to_uppercase();
    let upper = match (upper.next(), upper.next()) {
        (Some(upper), None) if c != 'ı' => upper,
        _ => c,
    };
    upper.to_lowercase()
}

/// Checks that no two entries of one offer could end up on the same name, and that no file has
/// the same name as a folder of another entry.
///
/// Such offers are refused rather than renamed: on a case-insensitive file system `a.txt` and
/// `A.txt`, or `é` written as one or two code points, would be the same file, and a file `Trip`
/// next to a folder `Trip/` cannot both exist. A real folder never contains such pairs, so only
/// a broken or hostile sender sends them.
pub fn check_collisions<'a>(paths: impl IntoIterator<Item = &'a SafePath>) -> Result<()> {
    let mut files = HashSet::new();
    let mut folders = HashSet::new();
    let clashes = |path: &SafePath| {
        Err(Error::InvalidPath(format!(
            "{:?} clashes with another entry of the offer",
            path.display()
        )))
    };
    let mut keyed = Vec::new();
    for path in paths {
        let (parents, key) = path.keys();
        folders.extend(parents);
        if !files.insert(key) {
            return clashes(path);
        }
        keyed.push((key, path));
    }
    for (key, path) in keyed {
        if folders.contains(&key) {
            return clashes(path);
        }
    }
    Ok(())
}

fn check_component(part: &str) -> Result<()> {
    let bad = |why: &str| Err(Error::InvalidPath(format!("{part:?}: {why}")));
    if part.is_empty() {
        return bad("empty name");
    }
    if part == "." || part == ".." {
        return bad("relative path component");
    }
    if part.len() > MAX_COMPONENT_BYTES {
        return bad("name too long");
    }
    if part
        .chars()
        .any(|c| c.is_control() || FORBIDDEN.contains(&c))
    {
        return bad("forbidden character");
    }
    if part
        .chars()
        .any(|c| SEPARATOR_LOOKALIKES.contains(&c) || BIDI_CONTROLS.contains(&c))
    {
        return bad("look-alike separator or text direction control");
    }
    if part.ends_with('.') || part.ends_with(' ') {
        return bad("ends with a dot or space");
    }
    if is_reserved(part) {
        return bad("reserved Windows name");
    }
    if looks_like_short_name(part) {
        return bad("looks like a Windows 8.3 short name");
    }
    // Fullwidth and other variant forms (`．．`, `／`, `ＣＯＮ`) fold into plain ASCII under
    // compatibility normalisation, and some programs and Windows' "best fit" code page
    // conversion do just that. The folded name must not turn into a separator, a dot-only name or
    // a device name. Fullwidth `：`, `？` and similar stay allowed: they are common in East Asian
    // file names, precisely because the ASCII forms are forbidden.
    let folded: String = part.nfkc().collect();
    if folded.contains(['/', '\\']) {
        return bad("contains a character that folds into a path separator");
    }
    if folded.chars().all(|c| c == '.' || c.is_whitespace()) {
        return bad("folds into a relative path component");
    }
    if is_reserved(&folded) {
        return bad("folds into a reserved Windows name");
    }
    Ok(())
}

/// `CON`, `con.txt`, `COM¹.log`, `AUX .txt`: Windows treats these as devices.
pub(crate) fn is_reserved(name: &str) -> bool {
    let stem = name.split('.').next().unwrap_or(name).trim_end();
    RESERVED.iter().any(|r| r.eq_ignore_ascii_case(stem))
}

/// Matches the shape of NTFS 8.3 short names such as `PROGRA~1` or `REPORT~12.PDF`.
///
/// Windows still answers to these aliases, so writing `MYFILE~1.TXT` could reach an existing
/// `My file with a long name.txt`, or a folder `DOCUME~1` an existing long-named folder.
fn looks_like_short_name(name: &str) -> bool {
    let (base, ext) = name.rsplit_once('.').unwrap_or((name, ""));
    let Some((_, digits)) = base.rsplit_once('~') else {
        return false;
    };
    !digits.is_empty()
        && digits.bytes().all(|b| b.is_ascii_digit())
        && base.len() <= 8
        && ext.len() <= 3
}

/// Creates the folders of `dirs` under `root`, one at a time, and returns the innermost one.
///
/// A folder that already exists is used only if it is a real folder: a symbolic link, a Windows
/// junction or any other reparse point that redirects to another path is refused, so received data
/// can never be written through a link that another program planted in the save folder. `root` itself
/// is created if it is missing and may be a link: it is the user's own choice.
///
/// Where a file has the name of a folder, the folder gets a number, as a file would: `Trip (1)`.
/// Refusing it would tell the sender which files are here.
///
/// Refuses folders that are one of `protected` or inside one.
pub fn create_dirs(root: &Path, dirs: &[String], protected: &[PathBuf]) -> Result<PathBuf> {
    fs::create_dir_all(root)?;
    refuse_protected(root, dirs, protected)?;
    let mut dir = root.to_path_buf();
    // The folders as they are really called.
    let mut made: Vec<String> = Vec::with_capacity(dirs.len());
    for part in dirs {
        let name = free_folder(root, &dir, part, dirs, &made, protected)?;
        dir.push(&name);
        made.push(name);
    }
    Ok(dir)
}

/// Creates the folder `part` in `dir`, or finds it, and returns its name: `part`, or a numbered one
/// if that is a file. `dirs` are the folders asked for, `parents` those made so far. See
/// [`create_dirs`].
fn free_folder(
    root: &Path,
    dir: &Path,
    part: &str,
    dirs: &[String],
    parents: &[String],
    protected: &[PathBuf],
) -> Result<String> {
    let renamed = !dirs.starts_with(parents);
    for name in unique_names(part, "") {
        // The names given have been checked, but one with a number could be a protected folder.
        if renamed || name != part {
            let mut real = parents.to_vec();
            real.push(name.clone());
            refuse_protected(root, &real, protected)?;
        }
        let path = dir.join(&name);
        match fs::create_dir(&path) {
            Ok(()) => {}
            Err(e) if e.kind() == io::ErrorKind::AlreadyExists => {}
            Err(e) => return Err(e.into()),
        }
        // Checked even after creating it, to narrow the window for a swap.
        let kind = fs::symlink_metadata(&path)?.file_type();
        // On Windows `is_symlink` covers junctions and every other name-surrogate reparse point;
        // cloud-file placeholders (OneDrive) are not name surrogates and stay usable.
        if kind.is_symlink() {
            return Err(Error::InvalidPath(format!(
                "{part:?}: exists and is a link, not a folder"
            )));
        }
        if kind.is_dir() {
            return Ok(name);
        }
    }
    Err(too_many(part))
}

/// The folder that [`create_dirs`] would return, if it is there already. `None` if any part of it
/// is missing or would be refused. Creates nothing and follows no link below `root`.
pub(super) fn existing_dir(root: &Path, dirs: &[String], protected: &[PathBuf]) -> Option<PathBuf> {
    let mut dir = root.to_path_buf();
    for part in dirs {
        dir.push(part);
        // On Windows this does not count a junction as a folder either, see `create_dirs`.
        if !fs::symlink_metadata(&dir).ok()?.is_dir() {
            return None;
        }
    }
    refuse_protected(root, dirs, protected).ok()?;
    Some(dir)
}

/// Fails if a file in `dirs` under `root` would land in one of the `protected` folders or
/// anywhere inside one.
///
/// This keeps received files away from the folder a program runs from. Windows looks for many of
/// a program's libraries there first, so a received `dwmapi.dll` next to `way2go.exe` would run
/// the next time Way2Go starts. A sender could get one there if the save folder is that folder,
/// or holds it: received folders merge into existing ones of the same name.
///
/// A save folder further inside a protected one, such as `Received` next to the program, is
/// fine: it is the user's own choice, and a sender cannot get out of it.
fn refuse_protected(root: &Path, dirs: &[String], protected: &[PathBuf]) -> Result<()> {
    if protected.is_empty() {
        return Ok(());
    }
    let real_root = real_path(root);
    for protected in protected {
        let protected = real_path(protected);
        // Most of the time the program is somewhere else entirely, or the save folder is one of
        // its own inside it.
        if !protected.starts_with(&real_root) {
            continue;
        }
        let mut dir = root.to_path_buf();
        let mut parts = dirs.iter();
        loop {
            // The real path settles different spellings of one folder, such as upper and lower
            // case on Windows. One that does not exist yet cannot be protected.
            if real_path(&dir).starts_with(&protected) {
                return Err(Error::InvalidPath(
                    "this would save into the folder that Way2Go itself runs from".into(),
                ));
            }
            match parts.next() {
                Some(part) => dir.push(part),
                None => break,
            }
            if !dir.exists() {
                break;
            }
        }
    }
    Ok(())
}

/// The path with links followed and spelled as on disk. Some virtual drives cannot tell; then the
/// path as given.
fn real_path(path: &Path) -> PathBuf {
    fs::canonicalize(path)
        .or_else(|_| std::path::absolute(path))
        .unwrap_or_else(|_| path.to_path_buf())
}

/// `name`, then `name (1)`, `name (2)`, ... with the extension kept last and `suffix` appended. What
/// is added takes the place of the end of a very long name, because file systems allow only 255 bytes.
pub(super) fn unique_names<'a>(
    name: &'a str,
    suffix: &'a str,
) -> impl Iterator<Item = String> + 'a {
    let (stem, ext) = match name.rfind('.') {
        Some(i) if i > 0 => name.split_at(i),
        _ => (name, ""),
    };
    // An "extension" this long is none, and there would be no room for the rest of the name.
    let (stem, ext) = if ext.len() > MAX_EXTENSION_BYTES {
        (name, "")
    } else {
        (stem, ext)
    };
    (0..MAX_UNIQUE).map(move |n| {
        let number = if n == 0 {
            String::new()
        } else {
            format!(" ({n})")
        };
        let added = number.len() + ext.len() + suffix.len();
        let stem = shorten(stem, MAX_COMPONENT_BYTES.saturating_sub(added));
        format!("{stem}{number}{ext}{suffix}")
    })
}

/// The start of `text`, at most `max` bytes of it and only whole characters.
fn shorten(text: &str, max: usize) -> &str {
    let mut end = max.min(text.len());
    while !text.is_char_boundary(end) {
        end -= 1;
    }
    &text[..end]
}

fn too_many(name: &str) -> Error {
    Error::InvalidPath(format!("{name:?}: too many files with this name"))
}

/// Creates a new file that must not exist yet, open for reading and writing.
///
/// An exclusive create (`O_CREAT | O_EXCL`, `CREATE_NEW`) fails on any existing name, including a
/// symbolic link, dangling or not, so it never follows one.
///
/// Windows denies access to a name for the moment in which its file is being deleted, as when an
/// earlier transfer of the same files is still tidying up. So that answer has to come more than once.
fn create_new(path: &Path) -> io::Result<File> {
    const TRIES: u32 = 10;
    const PAUSE: Duration = Duration::from_millis(20);
    let mut tries = 0;
    loop {
        let file = OpenOptions::new()
            .read(true)
            .write(true)
            .create_new(true)
            .open(path);
        tries += 1;
        match file {
            Err(e)
                if cfg!(windows)
                    && e.kind() == io::ErrorKind::PermissionDenied
                    && tries < TRIES =>
            {
                std::thread::sleep(PAUSE);
            }
            done => return done,
        }
    }
}

/// Creates a new, empty file in `dir` whose name starts as `name` and never replaces an
/// existing file: `report.pdf`, then `report (1).pdf`, `report (2).pdf`, ...
/// With `suffix`, the suffix is appended (`report.pdf.way2go-part`). Returns the path and the
/// file, open for reading and writing.
pub fn create_unique(dir: &Path, name: &str, suffix: &str) -> Result<(PathBuf, File)> {
    for candidate in unique_names(name, suffix) {
        let path = dir.join(candidate);
        match create_new(&path) {
            Ok(file) => return Ok((path, file)),
            Err(e) if e.kind() == io::ErrorKind::AlreadyExists => {}
            Err(e) => return Err(e.into()),
        }
    }
    Err(too_many(name))
}

/// Gives the finished file `part` its real name in `dir` (`name`, else `name (1)`, ...) without
/// ever replacing an existing file, and returns the new path.
///
/// A hard link is atomic and fails if the name exists, so it is tried first; the part name is
/// then removed. File systems without hard links (FAT32, exFAT, Android's shared storage) fall
/// back to reserving the name with an exclusive create and renaming over that empty placeholder,
/// which only ever replaces the placeholder this function just made.
pub fn persist_no_replace(part: &Path, dir: &Path, name: &str) -> Result<PathBuf> {
    let mut links_work = true;
    for candidate in unique_names(name, "") {
        let target = dir.join(candidate);
        if links_work {
            match fs::hard_link(part, &target) {
                Ok(()) => {
                    // If this fails, the leftover part is swept on a later start.
                    let _ = fs::remove_file(part);
                    return Ok(target);
                }
                Err(e) if e.kind() == io::ErrorKind::AlreadyExists => continue,
                Err(_) => links_work = false,
            }
        }
        match create_new(&target) {
            Ok(placeholder) => {
                drop(placeholder);
                if let Err(e) = fs::rename(part, &target) {
                    let _ = fs::remove_file(&target);
                    return Err(e.into());
                }
                return Ok(target);
            }
            Err(e) if e.kind() == io::ErrorKind::AlreadyExists => {}
            Err(e) => return Err(e.into()),
        }
    }
    Err(too_many(name))
}

/// Deletes partial files left behind by a crash: regular files under `root` whose names end in
/// `suffix` and that were last written more than `older_than` ago. Returns how many it deleted.
///
/// Links are never followed and never deleted, the walk goes at most [`MAX_DEPTH`] folders deep
/// and looks at no more than 100,000 entries, and errors just skip an entry.
#[allow(clippy::must_use_candidate)] // Callers may not care how many there were.
pub fn remove_stale_parts(root: &Path, suffix: &str, older_than: Duration) -> usize {
    let now = SystemTime::now();
    let mut stack = vec![(root.to_path_buf(), 0usize)];
    let mut seen = 0usize;
    let mut removed = 0;
    while let Some((dir, depth)) = stack.pop() {
        let Ok(entries) = fs::read_dir(&dir) else {
            continue;
        };
        for entry in entries.flatten() {
            seen += 1;
            if seen > MAX_SWEEP_ENTRIES {
                return removed;
            }
            // `DirEntry::file_type` does not follow links on any platform.
            let Ok(kind) = entry.file_type() else {
                continue;
            };
            if kind.is_symlink() {
                continue;
            }
            if kind.is_dir() {
                if depth < MAX_DEPTH {
                    stack.push((entry.path(), depth + 1));
                }
                continue;
            }
            let is_part = entry
                .file_name()
                .to_str()
                .is_some_and(|n| n.len() > suffix.len() && n.ends_with(suffix));
            if !kind.is_file() || !is_part {
                continue;
            }
            let stale = entry
                .metadata()
                .and_then(|m| m.modified())
                .ok()
                .and_then(|modified| now.duration_since(modified).ok())
                .is_some_and(|age| age > older_than);
            if stale && fs::remove_file(entry.path()).is_ok() {
                removed += 1;
            }
        }
    }
    removed
}

#[cfg(test)]
mod tests {
    use super::*;

    fn rejected(name: &str, folder: Option<&str>) -> bool {
        SafePath::new(name, folder).is_err()
    }

    #[test]
    fn accepts_ordinary_names_and_folders() {
        let p = SafePath::new("holiday.mp4", Some("Trip/Day 1/")).unwrap();
        assert_eq!(p.dirs, ["Trip", "Day 1"]);
        assert_eq!(p.display(), "Trip/Day 1/holiday.mp4");
        assert!(SafePath::new("ünïcødé 写真.jpg", None).is_ok());
        assert!(SafePath::new(".hidden", Some("")).is_ok());
        assert!(SafePath::new("archive.tar.gz", Some("a")).is_ok());
        // Fullwidth punctuation stands in for characters Windows forbids; it must stay allowed.
        assert!(SafePath::new("第1章：はじめに.txt", None).is_ok());
        assert!(SafePath::new("質問？＜メモ＞.txt", Some("資料／")).is_err());
        assert!(SafePath::new("質問？＜メモ＞.txt", Some("資料")).is_ok());
        // Tildes are fine when the name cannot be an 8.3 alias.
        for name in [
            "notes.txt~",
            "my~file.txt",
            "longername~1.txt",
            "a~1.backup",
        ] {
            assert!(SafePath::new(name, None).is_ok(), "{name:?}");
        }
    }

    #[test]
    fn rejects_traversal_and_absolute_paths() {
        for (name, folder) in [
            ("..", None),
            ("x", Some("../")),
            ("x", Some("a/../../b/")),
            ("x", Some("/etc/")),
            ("x", Some("a//b/")),
            ("x", Some("./a/")),
            ("../x", None),
            ("..\\x", None),
            ("x", Some("C:/Windows/")),
            ("C:x", None),
            ("x", Some("\\\\server\\share/")),
        ] {
            assert!(rejected(name, folder), "accepted {name:?} in {folder:?}");
        }
    }

    #[test]
    fn rejects_unicode_lookalikes_of_separators_and_dots() {
        for name in [
            "a\u{2215}b",               // division slash
            "a\u{2044}b",               // fraction slash
            "a\u{FF0F}b",               // fullwidth solidus, folds to `/`
            "a\u{FF3C}b",               // fullwidth reverse solidus, folds to `\`
            "\u{FE68}x",                // small reverse solidus, folds to `\`
            "\u{FF0E}\u{FF0E}",         // fullwidth `..`
            "\u{FF0E}",                 // fullwidth `.`
            "\u{2025}",                 // two dot leader, folds to `..`
            "\u{FE30}",                 // vertical two dot leader
            "\u{2024}\u{2024}",         // one dot leader twice
            "photo\u{202E}gpj.exe",     // right-to-left override
            "a\u{2066}b",               // left-to-right isolate
            "\u{FF23}\u{FF2F}\u{FF2E}", // fullwidth CON
        ] {
            assert!(rejected(name, None), "accepted {name:?}");
            assert!(
                rejected("x", Some(&format!("{name}/"))),
                "accepted folder {name:?}"
            );
        }
    }

    #[test]
    fn rejects_names_windows_would_mangle() {
        for name in [
            "CON", "con.txt", "Nul", "COM1.log", "lpt9", "AUX .txt", "COM¹", "a.", "a ", "a\0b",
            "a\nb", "a*b", "a?b", "a|b", "a<b", "a\"b", "", "a. ", "a .", "a..",
        ] {
            assert!(rejected(name, None), "accepted {name:?}");
        }
        assert!(SafePath::new("console.txt", None).is_ok());
        assert!(rejected(&"a".repeat(256), None));
        assert!(rejected("x", Some("folder./")));
        assert!(rejected("x", Some("folder /")));
    }

    #[test]
    fn rejects_device_names_in_every_spelling() {
        for name in [
            "COM²",
            "com³.txt",
            "LPT¹",
            "lpt².log",
            "CON:",
            "CON.tar.gz",
            "CONIN$",
            "conout$.txt",
            "CLOCK$",
            "PRN ",
            "COM\u{00B9}",
            "\u{FF2E}\u{FF35}\u{FF2C}.txt", // fullwidth NUL
        ] {
            assert!(rejected(name, None), "accepted {name:?}");
            assert!(
                rejected("x", Some(&format!("{name}/"))),
                "accepted folder {name:?}"
            );
        }
        assert!(SafePath::new("COM10", None).is_ok());
    }

    #[test]
    fn rejects_alternate_data_streams() {
        for name in [
            "a:b",
            "a::$DATA",
            "file.txt:Zone.Identifier",
            "x:$I30:$INDEX_ALLOCATION",
        ] {
            assert!(rejected(name, None), "accepted {name:?}");
            assert!(
                rejected("x", Some(&format!("{name}/"))),
                "accepted folder {name:?}"
            );
        }
    }

    #[test]
    fn rejects_8_3_short_names() {
        for name in [
            "PROGRA~1",
            "progra~1",
            "REPORT~1.PDF",
            "a~12.txt",
            "DOCU~10",
        ] {
            assert!(rejected(name, None), "accepted {name:?}");
            assert!(
                rejected("x", Some(&format!("{name}/"))),
                "accepted folder {name:?}"
            );
        }
    }

    #[test]
    fn percent_encoding_is_never_decoded() {
        let root = Path::new("save");
        for (name, folder) in [
            ("%2e%2e", None),
            ("..%2f..%2fetc%2fpasswd", None),
            ("x", Some("%2e%2e/")),
            ("%5c..%5cboot.ini", Some("%2F/")),
        ] {
            let p = SafePath::new(name, folder).unwrap();
            assert_eq!(p.name, name);
            let dir = p.dir_under(root);
            assert!(dir.starts_with(root));
            assert_eq!(dir.components().count(), 1 + p.dirs.len());
        }
    }

    #[test]
    fn rejects_deep_nesting() {
        let deep = "a/".repeat(MAX_DEPTH + 1);
        assert!(rejected("x", Some(&deep)));
        assert!(SafePath::new("x", Some(&"a/".repeat(MAX_DEPTH))).is_ok());

        // Twenty folders with names of the full length are more than any system accepts.
        let long = format!("{}/", "a".repeat(MAX_COMPONENT_BYTES)).repeat(20);
        assert!(rejected("x", Some(&long)));
    }

    fn paths(list: &[(&str, Option<&str>)]) -> Vec<SafePath> {
        list.iter()
            .map(|(n, f)| SafePath::new(n, *f).unwrap())
            .collect()
    }

    #[test]
    fn collisions_by_case_normalisation_or_kind_are_refused() {
        for list in [
            &[("a.txt", None), ("A.TXT", None)][..],
            &[("caf\u{E9}.txt", None), ("cafe\u{301}.txt", None)],
            &[("x", Some("Stra\u{DF}e/")), ("x", Some("STRA\u{DF}E/"))],
            &[("x", Some("Trip/")), ("x", Some("trip/"))],
            &[("Trip", None), ("x", Some("Trip/"))],
            &[("x", Some("Trip/day/")), ("Day", Some("trip/"))],
            &[("\u{FF21}.txt", None), ("a.txt", None)],
        ] {
            assert!(check_collisions(&paths(list)).is_err(), "accepted {list:?}");
        }
        // Different files in one folder spelled two ways merge harmlessly.
        let ok = paths(&[("a", Some("Trip/")), ("b", Some("TRIP/")), ("a", None)]);
        assert!(check_collisions(&ok).is_ok());
    }

    /// On Windows, a name whose file is just being deleted is neither free nor taken.
    #[test]
    fn names_that_are_being_deleted_are_waited_for() {
        let dir = tempfile::tempdir().unwrap();
        std::thread::scope(|scope| {
            for _ in 0..4 {
                scope.spawn(|| {
                    for _ in 0..500 {
                        let (part, file) =
                            create_unique(dir.path(), "a.bin", ".way2go-part").unwrap();
                        drop(file);
                        fs::remove_file(part).unwrap();
                    }
                });
            }
        });
        assert_eq!(fs::read_dir(dir.path()).unwrap().count(), 0);
    }

    #[test]
    fn create_unique_never_overwrites() {
        let dir = tempfile::tempdir().unwrap();
        let name = |file: &str, suffix: &str| {
            create_unique(dir.path(), file, suffix)
                .unwrap()
                .0
                .file_name()
                .unwrap()
                .to_string_lossy()
                .into_owned()
        };
        assert_eq!(name("report.pdf", ""), "report.pdf");
        assert_eq!(name("report.pdf", ""), "report (1).pdf");
        assert_eq!(name("README", ""), "README");
        assert_eq!(name("README", ""), "README (1)");
        assert_eq!(name("report.pdf", ".part"), "report.pdf.part");
    }

    #[test]
    fn persist_never_replaces() {
        let dir = tempfile::tempdir().unwrap();
        let write_part = |data: &[u8]| {
            let (part, _) = create_unique(dir.path(), "a.txt", ".part").unwrap();
            fs::write(&part, data).unwrap();
            part
        };
        fs::write(dir.path().join("a.txt"), b"old").unwrap();
        let first = persist_no_replace(&write_part(b"one"), dir.path(), "a.txt").unwrap();
        let second = persist_no_replace(&write_part(b"two"), dir.path(), "a.txt").unwrap();
        assert_eq!(fs::read(dir.path().join("a.txt")).unwrap(), b"old");
        assert_eq!(first, dir.path().join("a (1).txt"));
        assert_eq!(fs::read(&first).unwrap(), b"one");
        assert_eq!(second, dir.path().join("a (2).txt"));
        assert_eq!(fs::read(&second).unwrap(), b"two");
        assert!(!dir.path().join("a.txt.part").exists());
    }

    #[test]
    fn create_dirs_makes_missing_root_and_folders() {
        let dir = tempfile::tempdir().unwrap();
        let root = dir.path().join("gone").join("Way2Go");
        let made = create_dirs(&root, &["Trip".into(), "Day 1".into()], &[]).unwrap();
        assert_eq!(made, root.join("Trip").join("Day 1"));
        assert!(made.is_dir());
        // Existing real folders are reused.
        assert_eq!(
            create_dirs(&root, &["Trip".into()], &[]).unwrap(),
            root.join("Trip")
        );
    }

    #[test]
    fn create_dirs_stays_out_of_protected_folders() {
        let dir = tempfile::tempdir().unwrap();
        let downloads = dir.path().join("Downloads");
        let app = downloads.join("Way2Go");
        fs::create_dir_all(app.join("data")).unwrap();
        let protected = [app.clone()];
        let make = |root: &Path, dirs: &[&str]| {
            let dirs: Vec<String> = dirs.iter().map(|&d| d.to_owned()).collect();
            create_dirs(root, &dirs, &protected)
        };
        // The save folder is the program's folder.
        assert!(make(&app, &[]).is_err());
        assert!(make(&app, &["new"]).is_err());
        assert!(
            !app.join("new").exists(),
            "refused before creating anything"
        );
        // It holds the program's folder, and the sender names that one.
        assert!(make(&downloads, &["Way2Go"]).is_err());
        assert!(make(&downloads, &["Way2Go", "data"]).is_err());
        assert!(make(&downloads, &["Way2Go", "way2go.exe.local"]).is_err());
        assert!(!app.join("way2go.exe.local").exists());
        // Everything else works, also right next to it and in a folder of its own inside it.
        assert!(make(&downloads, &[]).is_ok());
        assert!(make(&downloads, &["Way2Go 2", "Way2Go"]).is_ok());
        assert!(make(&app.join("Received"), &["Way2Go"]).is_ok());
        assert!(make(&dir.path().join("Elsewhere"), &["Way2Go"]).is_ok());
    }

    /// NTFS finds a folder under any mix of upper and lower case.
    #[cfg(windows)]
    #[test]
    fn protected_folders_are_recognised_in_any_spelling() {
        let dir = tempfile::tempdir().unwrap();
        let app = dir.path().join("Way2Go");
        fs::create_dir(&app).unwrap();
        for name in ["way2go", "WAY2GO"] {
            assert!(
                create_dirs(dir.path(), &[name.into()], std::slice::from_ref(&app)).is_err(),
                "{name}"
            );
        }
        let upper = PathBuf::from(app.to_string_lossy().to_uppercase());
        assert!(create_dirs(dir.path(), &["Way2Go".into()], &[upper]).is_err());
    }

    #[test]
    fn a_folder_with_the_name_of_a_file_gets_a_number() {
        let dir = tempfile::tempdir().unwrap();
        let root = dir.path();
        fs::write(root.join("pay.pdf"), b"mine").unwrap();
        // The same one every time, so the files of a folder stay together.
        for sub in ["x", "y"] {
            let made = create_dirs(root, &["pay.pdf".into(), sub.into()], &[]).unwrap();
            assert_eq!(made, root.join("pay (1).pdf").join(sub));
        }
        assert_eq!(fs::read(root.join("pay.pdf")).unwrap(), b"mine");
        // Not if that is where the program is.
        let app = root.join("pay (1).pdf");
        for dirs in [vec!["pay.pdf".into()], vec!["pay.pdf".into(), "z".into()]] {
            assert!(create_dirs(root, &dirs, std::slice::from_ref(&app)).is_err());
        }
        assert!(!app.join("z").exists());
        // Nor through a link that has the number.
        #[cfg(unix)]
        {
            fs::write(root.join("Trip"), b"").unwrap();
            std::os::unix::fs::symlink(&app, root.join("Trip (1)")).unwrap();
            assert!(create_dirs(root, &["Trip".into()], &[]).is_err());
        }
    }

    #[test]
    fn long_names_leave_room_for_what_is_added() {
        let dir = tempfile::tempdir().unwrap();
        for name in [
            format!("{}.jpg", "\u{5199}".repeat(83)),
            "a".repeat(255),
            format!("a.{}", "b".repeat(253)),
            format!("{}.jpg", "\u{1F600}".repeat(62)),
        ] {
            SafePath::new(&name, None).unwrap();
            let (part, _) = create_unique(dir.path(), &name, ".way2go-part").unwrap();
            assert!(part.to_str().unwrap().ends_with(".way2go-part"));
            let first = persist_no_replace(&part, dir.path(), &name).unwrap();
            assert_eq!(first.file_name().unwrap().to_str(), Some(name.as_str()));
            let (part, _) = create_unique(dir.path(), &name, ".way2go-part").unwrap();
            let second = persist_no_replace(&part, dir.path(), &name).unwrap();
            let second = second.file_name().unwrap().to_str().unwrap();
            assert!(second.len() <= 255 && second.contains(" (1)"), "{second}");
        }
        let names: Vec<_> = unique_names("report.pdf", ".x").take(2).collect();
        assert_eq!(names, ["report.pdf.x", "report (1).pdf.x"]);
    }

    #[test]
    fn letters_that_share_a_capital_are_the_same() {
        assert_eq!(fold("ΟΔΟΣ"), fold("οδος"));
        assert_eq!(fold("οδος"), fold("οδοσ"));
        assert_eq!(fold("É.TXT"), fold("e\u{301}.txt"));
        // Real folders have both, and so do file systems.
        assert_ne!(fold("Straße"), fold("Strasse"));
        assert_ne!(fold("kır"), fold("kir"));
    }

    #[cfg(unix)]
    #[test]
    fn create_dirs_never_follows_a_symlink() {
        let dir = tempfile::tempdir().unwrap();
        let outside = tempfile::tempdir().unwrap();
        let root = dir.path().join("save");
        fs::create_dir(&root).unwrap();
        std::os::unix::fs::symlink(outside.path(), root.join("Trip")).unwrap();
        std::os::unix::fs::symlink(root.join("missing"), root.join("Dangling")).unwrap();
        assert!(create_dirs(&root, &["Trip".into()], &[]).is_err());
        assert!(create_dirs(&root, &["Trip".into(), "x".into()], &[]).is_err());
        assert!(create_dirs(&root, &["Dangling".into()], &[]).is_err());
        assert!(!root.join("missing").exists());
        assert_eq!(fs::read_dir(outside.path()).unwrap().count(), 0);
        // An exclusive create does not follow a planted link to a file either.
        let target = outside.path().join("victim");
        std::os::unix::fs::symlink(&target, root.join("a.txt")).unwrap();
        let (path, _) = create_unique(&root, "a.txt", "").unwrap();
        assert_eq!(path, root.join("a (1).txt"));
        assert!(!target.exists());
    }

    /// Makes a directory junction with `mklink /J`, which needs no special rights.
    #[cfg(windows)]
    fn junction(link: &Path, target: &Path) {
        let status = std::process::Command::new("cmd")
            .args(["/C", "mklink", "/J"])
            .arg(link)
            .arg(target)
            .stdout(std::process::Stdio::null())
            .status()
            .unwrap();
        assert!(status.success(), "mklink /J failed");
    }

    #[cfg(windows)]
    #[test]
    fn create_dirs_never_follows_a_junction_or_symlink() {
        let dir = tempfile::tempdir().unwrap();
        let outside = tempfile::tempdir().unwrap();
        let root = dir.path().join("save");
        fs::create_dir(&root).unwrap();
        junction(&root.join("Trip"), outside.path());
        assert!(create_dirs(&root, &["Trip".into()], &[]).is_err());
        assert!(create_dirs(&root, &["trip".into(), "x".into()], &[]).is_err());
        assert_eq!(fs::read_dir(outside.path()).unwrap().count(), 0);
        // Directory symlinks need Developer Mode or admin rights; test them when allowed.
        if std::os::windows::fs::symlink_dir(outside.path(), root.join("Link")).is_ok() {
            assert!(create_dirs(&root, &["Link".into()], &[]).is_err());
        }
    }

    #[cfg(windows)]
    #[test]
    fn sweep_does_not_enter_junctions() {
        let dir = tempfile::tempdir().unwrap();
        let outside = tempfile::tempdir().unwrap();
        let victim = outside.path().join("keep.way2go-part");
        old_file(&victim);
        junction(&dir.path().join("Trip"), outside.path());
        assert_eq!(remove_stale_parts(dir.path(), ".way2go-part", HOUR), 0);
        assert!(victim.exists());
    }

    const HOUR: Duration = Duration::from_secs(3600);

    fn old_file(path: &Path) {
        fs::create_dir_all(path.parent().unwrap()).unwrap();
        let file = File::create(path).unwrap();
        file.set_modified(SystemTime::now() - 2 * HOUR).unwrap();
    }

    #[test]
    fn sweep_removes_only_old_part_files() {
        let dir = tempfile::tempdir().unwrap();
        let root = dir.path();
        old_file(&root.join("a.txt.way2go-part"));
        old_file(&root.join("Trip/Day 1/b.jpg.way2go-part"));
        old_file(&root.join("keep.txt"));
        old_file(&root.join(".way2go-part"));
        old_file(&root.join("Folder.way2go-part/inner.txt"));
        File::create(root.join("fresh.way2go-part")).unwrap();
        assert_eq!(remove_stale_parts(root, ".way2go-part", HOUR), 2);
        let mut left: Vec<_> = walk(root);
        left.sort();
        assert_eq!(
            left,
            [
                ".way2go-part",
                "Folder.way2go-part/inner.txt",
                "fresh.way2go-part",
                "keep.txt"
            ]
        );
    }

    #[cfg(unix)]
    #[test]
    fn sweep_never_follows_symlinks() {
        let dir = tempfile::tempdir().unwrap();
        let outside = tempfile::tempdir().unwrap();
        let victim = outside.path().join("keep.way2go-part");
        old_file(&victim);
        std::os::unix::fs::symlink(outside.path(), dir.path().join("Trip")).unwrap();
        std::os::unix::fs::symlink(&victim, dir.path().join("link.way2go-part")).unwrap();
        assert_eq!(remove_stale_parts(dir.path(), ".way2go-part", HOUR), 0);
        assert!(victim.exists());
        assert!(
            dir.path()
                .join("link.way2go-part")
                .symlink_metadata()
                .is_ok()
        );
    }

    fn walk(root: &Path) -> Vec<String> {
        let mut out = Vec::new();
        let mut stack = vec![root.to_path_buf()];
        while let Some(dir) = stack.pop() {
            for entry in fs::read_dir(dir).unwrap() {
                let path = entry.unwrap().path();
                if path.is_dir() {
                    stack.push(path);
                } else {
                    let rel = path.strip_prefix(root).unwrap();
                    out.push(rel.to_string_lossy().replace('\\', "/"));
                }
            }
        }
        out
    }
}
