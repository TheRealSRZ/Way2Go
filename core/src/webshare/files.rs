//! The files of a share: names that are safe to show and to save, and opening them again when
//! someone downloads them.

use std::collections::{HashMap, HashSet};
use std::fs::{self, File, Metadata};
use std::io;
use std::path::PathBuf;
use std::time::SystemTime;

use unicode_normalization::UnicodeNormalization;

use crate::device::is_invisible_format;
use crate::error::{Error, Result};
use crate::transfer::OutgoingFile;
use crate::transfer::paths::{FORBIDDEN, SEPARATOR_LOOKALIKES, fold, is_reserved};
use crate::transfer::protocol::MAX_FILES_PER_OFFER;

/// One file on offer. It is asked for by its place in the list, never by name or path.
#[derive(Debug)]
pub(super) struct SharedFile {
    source: PathBuf,
    /// Folder in the ZIP, such as `Trip/Day 1/`, or empty.
    pub(super) folder: String,
    /// Name it is shown and saved as. No two files have the same folder and name.
    pub(super) name: String,
    pub(super) size: u64,
    pub(super) modified: Option<SystemTime>,
}

impl SharedFile {
    /// The path in the ZIP.
    pub(super) fn path(&self) -> String {
        format!("{}{}", self.folder, self.name)
    }

    /// Fails unless the file is still the one that was picked. Links inside a picked folder were
    /// left out when it was read, so one in place of a file is refused too. A file picked by
    /// itself may be a link: that was the user's own choice.
    pub(super) fn check(&self) -> io::Result<Metadata> {
        let meta = if self.folder.is_empty() {
            fs::metadata(&self.source)
        } else {
            fs::symlink_metadata(&self.source)
        }?;
        self.compare(&meta)?;
        Ok(meta)
    }

    /// Opens the file, if it is still the one that was picked.
    pub(super) fn open(&self) -> io::Result<File> {
        let seen = self.check()?;
        let file = File::open(&self.source)?;
        let opened = file.metadata()?;
        self.compare(&opened)?;
        // The path could have been pointed elsewhere between the two calls.
        #[cfg(unix)]
        {
            use std::os::unix::fs::MetadataExt;
            if (seen.dev(), seen.ino()) != (opened.dev(), opened.ino()) {
                return Err(changed());
            }
        }
        #[cfg(not(unix))]
        let _ = seen;
        Ok(file)
    }

    /// Fails if an open file was written to since it was shared. Called after the last byte was
    /// read, so that a download of a file that changed on the way never looks complete.
    pub(super) fn unchanged(&self, file: &File) -> io::Result<()> {
        self.compare(&file.metadata()?)
    }

    fn compare(&self, meta: &Metadata) -> io::Result<()> {
        if meta.is_file() && meta.len() == self.size && meta.modified().ok() == self.modified {
            Ok(())
        } else {
            Err(changed())
        }
    }
}

fn changed() -> io::Error {
    io::Error::new(
        io::ErrorKind::InvalidData,
        "the file changed after it was shared",
    )
}

/// Turns collected files into a share. Reads each one's details, so call it off the network
/// threads.
pub(super) fn prepare(files: Vec<OutgoingFile>) -> Result<Vec<SharedFile>> {
    if files.is_empty() || files.len() > MAX_FILES_PER_OFFER {
        return Err(Error::Protocol(format!(
            "a share holds 1 to {MAX_FILES_PER_OFFER} files"
        )));
    }
    let mut names = Names::default();
    let folders: Vec<String> = files
        .iter()
        .map(|f| clean_folder(f.folder.as_deref().unwrap_or_default()))
        .collect();
    for folder in &folders {
        names.reserve_folders(folder);
    }
    let mut total = 0u64;
    let mut out = Vec::with_capacity(files.len());
    for (file, folder) in files.into_iter().zip(folders) {
        let modified = fs::metadata(&file.source)?.modified().ok();
        total = total
            .checked_add(file.size)
            .ok_or_else(|| Error::Protocol("the files are too large to share".into()))?;
        out.push(SharedFile {
            name: names.unique(&folder, clean_file_name(&file.name)),
            folder,
            source: file.source,
            size: file.size,
            modified,
        });
    }
    Ok(out)
}

/// Gives every file a path of its own, also where upper and lower case are the same.
#[derive(Default)]
struct Names {
    taken: HashSet<String>,
    /// The number last tried for a name, so that many files of one name stay cheap.
    counters: HashMap<String, u32>,
}

impl Names {
    /// Keeps files from taking the name of a folder.
    fn reserve_folders(&mut self, folder: &str) {
        for (end, _) in folder.match_indices('/') {
            let key = fold(&folder[..end]);
            if !self.taken.contains(&key) {
                self.taken.insert(key);
            }
        }
    }

    /// `name`, or `name (1)`, `name (2)`, ... if `folder` has one already.
    fn unique(&mut self, folder: &str, name: String) -> String {
        let key = fold(&format!("{folder}{name}"));
        if self.taken.insert(key.clone()) {
            return name;
        }
        let (stem, extension) = match name.rsplit_once('.') {
            Some((stem, extension)) if !stem.is_empty() => (stem, format!(".{extension}")),
            _ => (name.as_str(), String::new()),
        };
        let counter = self.counters.entry(key).or_default();
        loop {
            *counter += 1;
            let candidate = format!("{stem} ({counter}){extension}");
            if self.taken.insert(fold(&format!("{folder}{candidate}"))) {
                return candidate;
            }
        }
    }
}

/// Cleans each part of a relative folder. The result is empty or ends with `/`.
fn clean_folder(folder: &str) -> String {
    folder
        .split('/')
        .filter(|part| !part.is_empty())
        .fold(String::new(), |out, part| {
            out + &clean_file_name(part) + "/"
        })
}

/// Makes a file or folder name safe to show in a page and to save on any system: no invisible,
/// direction-changing or control characters, nothing that is or looks like a path separator, and
/// no name with a special meaning.
///
/// Unlike names in an offer from another device, these come from this device, so a name that
/// Windows would refuse is adjusted instead of turned down.
pub(super) fn clean_file_name(name: &str) -> String {
    let cleaned: String = name
        .chars()
        .filter(|c| !c.is_control() && !is_invisible_format(*c))
        .map(|c| {
            // Fullwidth and small forms become real separators in tools that turn names into an old
            // code page.
            let mut plain = std::iter::once(c).nfkc();
            if FORBIDDEN.contains(&c)
                || SEPARATOR_LOOKALIKES.contains(&c)
                || plain.any(|c| matches!(c, '/' | '\\'))
            {
                '_'
            } else {
                c
            }
        })
        .collect();
    let cleaned = cleaned.trim().trim_end_matches(['.', ' ']);
    if cleaned.nfkc().all(|c| c == '.' || c.is_whitespace()) {
        // Also what is left of "." and "..".
        "_".to_owned()
    } else if is_reserved(cleaned) {
        format!("_{cleaned}")
    } else {
        cleaned.to_owned()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn names_lose_what_could_mislead_or_escape() {
        for (name, want) in [
            ("report.pdf", "report.pdf"),
            ("照片 1.jpg", "照片 1.jpg"),
            ("photo\u{202E}gpj.exe", "photogpj.exe"),
            ("a\u{200B}b\r\nX: y\0.txt", "abX_ y.txt"),
            ("..", "_"),
            (".", "_"),
            (" . . ", "_"),
            ("", "_"),
            (".bashrc", ".bashrc"),
            ("..\\..\\evil.dll", ".._.._evil.dll"),
            ("../../etc/passwd", ".._.._etc_passwd"),
            ("a\u{2215}b\u{29F8}c", "a_b_c"),
            ("．．／..＼evil.dll", "．．_.._evil.dll"),
            ("．．", "_"),
            ("第1章：はじめに.txt", "第1章：はじめに.txt"),
            ("CON", "_CON"),
            ("nul.txt", "_nul.txt"),
            ("setup.exe. . ", "setup.exe"),
            ("<img src=x>\".png", "_img src=x__.png"),
        ] {
            assert_eq!(clean_file_name(name), want, "{name:?}");
        }
    }

    #[test]
    fn folders_never_climb() {
        assert_eq!(clean_folder(""), "");
        assert_eq!(clean_folder("Trip/Day 1/"), "Trip/Day 1/");
        assert_eq!(clean_folder("/../a//b/"), "_/a/b/");
    }

    #[test]
    fn every_file_gets_a_name_of_its_own() {
        let mut names = Names::default();
        names.reserve_folders("Trip/Day 1/");
        let mut name = |folder: &str, name: &str| names.unique(folder, name.to_owned());
        assert_eq!(name("", "a.txt"), "a.txt");
        assert_eq!(name("", "A.TXT"), "A (1).TXT");
        assert_eq!(name("", "a.txt"), "a (2).txt");
        assert_eq!(name("", "trip"), "trip (1)");
        assert_eq!(name("Trip/", "day 1"), "day 1 (1)");
        assert_eq!(name("Trip/", "a.txt"), "a.txt");
        assert_eq!(name("", ".env"), ".env");
        assert_eq!(name("", ".env"), ".env (1)");
        // A name that is already numbered does not trip it up.
        assert_eq!(name("", "a (3).txt"), "a (3).txt");
        assert_eq!(name("", "a.txt"), "a (4).txt");
    }

    #[test]
    fn many_files_of_one_name_stay_fast() {
        let mut names = Names::default();
        let started = std::time::Instant::now();
        for _ in 0..10_000 {
            names.unique("", "IMG.jpg".to_owned());
        }
        assert!(started.elapsed().as_secs() < 5);
    }

    fn shared(dir: &std::path::Path, folder: Option<&str>) -> SharedFile {
        let source = dir.join("a.txt");
        fs::write(&source, b"hello").unwrap();
        prepare(vec![OutgoingFile {
            source,
            name: "a.txt".into(),
            folder: folder.map(Into::into),
            size: 5,
            modified: None,
        }])
        .unwrap()
        .remove(0)
    }

    #[test]
    fn a_file_that_changed_is_refused() {
        let dir = tempfile::tempdir().unwrap();
        let file = shared(dir.path(), None);
        let open = file.open().unwrap();
        file.unchanged(&open).unwrap();

        // Same length, later time.
        let later = file.modified.unwrap() + std::time::Duration::from_secs(5);
        File::options()
            .write(true)
            .open(&file.source)
            .unwrap()
            .set_modified(later)
            .unwrap();
        assert!(file.open().is_err());
        assert!(file.unchanged(&open).is_err());

        let file = shared(dir.path(), None);
        fs::write(&file.source, b"hell").unwrap();
        assert!(file.open().is_err());
        fs::remove_file(&file.source).unwrap();
        assert!(file.open().is_err());
        fs::create_dir(&file.source).unwrap();
        assert!(file.open().is_err());
    }

    #[cfg(unix)]
    #[test]
    fn a_link_is_followed_only_if_the_user_picked_it() {
        let dir = tempfile::tempdir().unwrap();
        for (folder, allowed) in [(None, true), (Some("Trip/"), false)] {
            let file = shared(dir.path(), folder);
            let moved = dir.path().join("moved.txt");
            fs::rename(&file.source, &moved).unwrap();
            std::os::unix::fs::symlink(&moved, &file.source).unwrap();
            assert_eq!(file.open().is_ok(), allowed);
            fs::remove_file(&file.source).unwrap();
        }
    }
}
