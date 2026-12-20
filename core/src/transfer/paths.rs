//! Turning names from the network into safe paths inside the save folder.
//!
//! A malicious sender may offer names such as `../../.bashrc`, `C:\Windows\x`, `CON` or
//! `photo.jpg.` (which Windows silently turns into `photo.jpg`). Every component is checked
//! against Windows and Unix rules, and anything doubtful is rejected rather than rewritten, so
//! a file can never land outside the save folder.

use std::fs::OpenOptions;
use std::io;
use std::path::{Path, PathBuf};

use crate::error::{Error, Result};

/// Longest single file or folder name, in bytes (the common file system limit).
const MAX_COMPONENT_BYTES: usize = 255;
/// Deepest folder nesting accepted in an offer.
const MAX_DEPTH: usize = 32;
/// Characters Windows does not allow in names, plus both path separators.
const FORBIDDEN: &[char] = &['/', '\\', ':', '*', '?', '"', '<', '>', '|'];
/// Device names Windows reserves, with or without an extension.
const RESERVED: &[&str] = &[
    "CON", "PRN", "AUX", "NUL", "CONIN$", "CONOUT$", "COM0", "COM1", "COM2", "COM3", "COM4",
    "COM5", "COM6", "COM7", "COM8", "COM9", "COM¹", "COM²", "COM³", "LPT0", "LPT1", "LPT2", "LPT3",
    "LPT4", "LPT5", "LPT6", "LPT7", "LPT8", "LPT9", "LPT¹", "LPT²", "LPT³",
];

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
        check_component(name)?;
        let mut dirs = Vec::new();
        if let Some(folder) = folder.filter(|f| !f.is_empty()) {
            let folder = folder.strip_suffix('/').unwrap_or(folder);
            for part in folder.split('/') {
                check_component(part)?;
                dirs.push(part.to_owned());
            }
            if dirs.len() > MAX_DEPTH {
                return Err(Error::InvalidPath("folders nested too deeply".into()));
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
    if part.ends_with('.') || part.ends_with(' ') {
        return bad("ends with a dot or space");
    }
    let stem = part.split('.').next().unwrap_or(part).trim_end();
    if RESERVED.iter().any(|r| r.eq_ignore_ascii_case(stem)) {
        return bad("reserved Windows name");
    }
    Ok(())
}

/// Creates a new, empty file in `dir` whose name starts as `name` and never replaces an
/// existing file: `report.pdf`, then `report (1).pdf`, `report (2).pdf`, ...
/// With `suffix`, the suffix is appended (`report.pdf.way2go-part`).
pub fn create_unique(dir: &Path, name: &str, suffix: &str) -> Result<PathBuf> {
    let (stem, ext) = match name.rfind('.') {
        Some(i) if i > 0 => name.split_at(i),
        _ => (name, ""),
    };
    for n in 0..10_000u32 {
        let candidate = if n == 0 {
            format!("{name}{suffix}")
        } else {
            format!("{stem} ({n}){ext}{suffix}")
        };
        let path = dir.join(candidate);
        match OpenOptions::new().write(true).create_new(true).open(&path) {
            Ok(_) => return Ok(path),
            Err(e) if e.kind() == io::ErrorKind::AlreadyExists => {}
            Err(e) => return Err(e.into()),
        }
    }
    Err(Error::InvalidPath(format!(
        "{name:?}: too many files with this name"
    )))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn accepts_ordinary_names_and_folders() {
        let p = SafePath::new("holiday.mp4", Some("Trip/Day 1/")).unwrap();
        assert_eq!(p.dirs, ["Trip", "Day 1"]);
        assert_eq!(p.display(), "Trip/Day 1/holiday.mp4");
        assert!(SafePath::new("ünïcødé 写真.jpg", None).is_ok());
        assert!(SafePath::new(".hidden", Some("")).is_ok());
        assert!(SafePath::new("archive.tar.gz", Some("a")).is_ok());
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
            assert!(
                SafePath::new(name, folder).is_err(),
                "accepted {name:?} in {folder:?}"
            );
        }
    }

    #[test]
    fn rejects_names_windows_would_mangle() {
        for name in [
            "CON", "con.txt", "Nul", "COM1.log", "lpt9", "AUX .txt", "COM¹", "a.", "a ", "a\0b",
            "a\nb", "a*b", "a?b", "a|b", "a<b", "a\"b", "",
        ] {
            assert!(SafePath::new(name, None).is_err(), "accepted {name:?}");
        }
        assert!(SafePath::new("console.txt", None).is_ok());
        assert!(SafePath::new(&"a".repeat(256), None).is_err());
    }

    #[test]
    fn rejects_deep_nesting() {
        let deep = "a/".repeat(MAX_DEPTH + 1);
        assert!(SafePath::new("x", Some(&deep)).is_err());
    }

    #[test]
    fn create_unique_never_overwrites() {
        let dir = tempfile::tempdir().unwrap();
        let name = |file: &str, suffix: &str| {
            create_unique(dir.path(), file, suffix)
                .unwrap()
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
}
