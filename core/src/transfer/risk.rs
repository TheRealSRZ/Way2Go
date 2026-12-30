//! Which files can run code when someone opens them, going by the name alone.
//!
//! The receiver's app uses this to say so before the user accepts. It blocks nothing, and it proves
//! nothing: a name that is not on the lists can still hold something harmful, for example a program
//! inside an archive or a document that attacks the program which opens it.
//!
//! What a file does when it is opened depends on its last extension, on Windows as on Android, so
//! that is what counts here, whatever comes before it. The lists follow published ones:
//!
//! - Microsoft, "Blocked attachments in Outlook" and "Information about the Unsafe File List";
//! - Microsoft, "Anti-malware protection" (the common attachments filter of Defender for Office 365);
//! - Microsoft, "Macros from the internet are blocked by default in Office";
//! - Microsoft, "Identify and interrupt downloads of potentially dangerous files" (Edge and Chromium);
//! - Microsoft, "Smart App Control has blocked an app with a dangerous file extension".
//!
//! Left out on purpose, because a warning on everyday files teaches people to ignore it:
//!
//! - `html`, `svg`, `xml`: they open in the browser, which gives them no more than any web page;
//! - `zip`, `rar`, `7z`, `cab` and other archives: opening one runs nothing;
//! - `mht`: a saved web page, which a browser shows without running its scripts;
//! - `doc`, `xls`, `ppt`: the old Office formats can hold macros but seldom do, and Office asks
//!   before it runs any;
//! - `mat`, which is a table of numbers from MATLAB far more often than a shortcut to an Access table;
//! - `cer`, `mdt`, `tmp`, `bas`, `grp`, `pcd` and other entries that need more than opening them, or a
//!   program that is long gone.

use super::paths::fold;
use crate::plain_text::is_hidden;

/// The kind of file that can run code when it is opened, most deceptive first.
#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Hash)]
pub enum FileRisk {
    /// A program, script or Android app whose name looks like a document, picture or video:
    /// `invoice.pdf.exe`. There is hardly an honest reason for that.
    Disguised,
    /// A program, installer, script, library, or a shortcut or settings file that can start one.
    Program,
    /// An Android app.
    AndroidApp,
    /// A document or template of Microsoft Office that can hold macros or embedded programs.
    Macros,
    /// A disk image, which Windows or macOS opens like a drive. Programs inside it lose the mark that
    /// makes Windows warn about them.
    DiskImage,
}

/// Longest extension on the lists.
const MAX_EXTENSION: usize = 18;

// Every list is sorted, for the binary search. A test checks that.

/// Programs, installers, scripts, libraries, and files that start them or change settings.
const PROGRAMS: &[&str] = &[
    "action",
    "app",
    "appcontent-ms",
    "appimage",
    "appinstaller",
    "applescript",
    "application",
    "appref-ms",
    "appx",
    "appxbundle",
    "ax",
    "bash",
    "bat",
    "bgi",
    "cdxml",
    "chm",
    "cmd",
    "com",
    "command",
    "cpl",
    "crx",
    "csh",
    "deb",
    "deskthemepack",
    "desktop",
    "dex",
    "diagcab",
    "diagcfg",
    "diagpkg",
    "dll",
    "drv",
    "dylib",
    "efi",
    "elf",
    "exe",
    "fish",
    "flatpak",
    "flatpakref",
    "fxp",
    "gadget",
    "hlp",
    "hta",
    "htc",
    "inf",
    "ins",
    "isp",
    "jar",
    "jnlp",
    "job",
    "js",
    "jse",
    "kext",
    "ksh",
    "library-ms",
    "lnk",
    "mobileconfig",
    "mpkg",
    "msc",
    "msh",
    "msh1",
    "msh1xml",
    "msh2",
    "msh2xml",
    "mshxml",
    "msi",
    "msix",
    "msixbundle",
    "msp",
    "mst",
    "msu",
    "ocx",
    "osd",
    "oxt",
    "pif",
    "pkg",
    "pl",
    "ppkg",
    "prf",
    "prg",
    "printerexport",
    "ps1",
    "ps1xml",
    "ps2",
    "ps2xml",
    "psc1",
    "psc2",
    "psd1",
    "psm1",
    "pssc",
    "py",
    "pyc",
    "pyo",
    "pyw",
    "pyz",
    "pyzw",
    "rb",
    "rdp",
    "reg",
    "rpm",
    "run",
    "scf",
    "scpt",
    "scptd",
    "scr",
    "sct",
    "search-ms",
    "searchconnector-ms",
    "service",
    "settingcontent-ms",
    "sh",
    "shar",
    "shb",
    "shs",
    "snap",
    "so",
    "sys",
    "tcsh",
    "terminal",
    "theme",
    "themepack",
    "tool",
    "udl",
    "url",
    "vb",
    "vbe",
    "vbs",
    "vbscript",
    "vsix",
    "vsmacros",
    "vsto",
    "vxd",
    "wcx",
    "webpnp",
    "website",
    "workflow",
    "ws",
    "wsb",
    "wsc",
    "wsf",
    "wsh",
    "xbap",
    "xip",
    "xll",
    "xnk",
    "xpi",
    "zsh",
];

/// Android apps, alone or in the bundles that app stores and backup tools make.
const ANDROID_APPS: &[&str] = &["aab", "apk", "apkm", "apks", "xapk"];

/// Office files that can hold macros, add-ins, queries that run commands, and `OneNote` notebooks,
/// which can hold programs to click on.
const MACROS: &[&str] = &[
    "accda", "accdb", "accde", "accdr", "ade", "adp", "docm", "dot", "dotm", "iqy", "mad", "maf",
    "mag", "mam", "maq", "mar", "mas", "mau", "mav", "maw", "mda", "mdb", "mde", "mdw", "mdz",
    "one", "onepkg", "oqy", "pot", "potm", "ppa", "ppam", "ppsm", "pptm", "sldm", "slk", "vsdm",
    "vssm", "vstm", "wll", "xla", "xlam", "xlm", "xlsb", "xlsm", "xlt", "xltm",
];

/// Disk images that open like a drive.
const DISK_IMAGES: &[&str] = &["dmg", "img", "iso", "sparseimage", "vhd", "vhdx"];

/// Endings that make a name look harmless in front of the real one.
const DOCUMENTS: &[&str] = &[
    "avi", "bmp", "csv", "doc", "docx", "gif", "heic", "htm", "html", "jpeg", "jpg", "mkv", "mov",
    "mp3", "mp4", "odt", "pdf", "png", "ppt", "pptx", "rtf", "tif", "tiff", "txt", "wav", "webp",
    "xls", "xlsx",
];

/// Whether, and how, a file with this name can run code when it is opened.
///
/// `name` is a file name without folders. It may be anything, also one that
/// [`SafePath`](super::paths::SafePath) would refuse.
#[must_use]
pub fn classify(name: &str) -> Option<FileRisk> {
    // Most names are plain ASCII with a harmless ending, and get no further than this. An offer has
    // up to 10,000 of them.
    if name.is_ascii() {
        by_extension(name)
    } else {
        // Fullwidth letters and dots, as the path rules read them: `ｅｘｅ` counts as `exe`. And without
        // what nobody sees, such as a zero-width space between the two endings of `invoice.pdf.exe`.
        let seen: String = name.chars().filter(|&c| !is_unseen(c)).collect();
        by_extension(&fold(&seen))
    }
}

/// Not drawn, or only as a space (the empty Braille pattern).
fn is_unseen(c: char) -> bool {
    is_hidden(c) || c == '\u{2800}'
}

fn by_extension(name: &str) -> Option<FileRisk> {
    let (stem, last) = split_extension(name)?;
    let risk = if is_in(PROGRAMS, last) {
        FileRisk::Program
    } else if is_in(ANDROID_APPS, last) {
        FileRisk::AndroidApp
    } else if is_in(MACROS, last) {
        return Some(FileRisk::Macros);
    } else if is_in(DISK_IMAGES, last) {
        return Some(FileRisk::DiskImage);
    } else {
        return None;
    };
    let disguised = split_extension(stem).is_some_and(|(_, before)| is_in(DOCUMENTS, before));
    Some(if disguised { FileRisk::Disguised } else { risk })
}

/// Splits at the last dot, after any dots and spaces at the end, which Windows ignores.
fn split_extension(name: &str) -> Option<(&str, &str)> {
    name.trim_end_matches(|c: char| c == '.' || c.is_whitespace())
        .rsplit_once('.')
}

/// Looks `extension` up in one of the sorted lists, in any case, without allocating.
fn is_in(list: &[&str], extension: &str) -> bool {
    let bytes = extension.as_bytes();
    let mut lower = [0u8; MAX_EXTENSION];
    let Some(lower) = lower.get_mut(..bytes.len()) else {
        return false;
    };
    lower.copy_from_slice(bytes);
    lower.make_ascii_lowercase();
    list.binary_search_by(|e| e.as_bytes().cmp(lower)).is_ok()
}

#[cfg(test)]
mod tests {
    use super::*;

    fn all(names: &[&str], want: Option<FileRisk>) {
        for name in names {
            assert_eq!(classify(name), want, "{name:?}");
        }
    }

    #[test]
    fn the_lists_can_be_searched() {
        let lists = [PROGRAMS, ANDROID_APPS, MACROS, DISK_IMAGES, DOCUMENTS];
        for list in lists {
            assert!(list.is_sorted_by(|a, b| a < b), "{list:?}");
        }
        let mut every: Vec<&str> = lists.concat();
        for e in &every {
            assert!(e.len() <= MAX_EXTENSION, "{e}");
            assert!(
                e.bytes()
                    .all(|b| b.is_ascii_lowercase() || b.is_ascii_digit() || b == b'-'),
                "{e}"
            );
        }
        let count = every.len();
        every.sort_unstable();
        every.dedup();
        assert_eq!(every.len(), count, "an ending is on two lists");
    }

    #[test]
    fn finds_what_runs() {
        all(
            &[
                "setup.exe",
                "Setup.EXE",
                "x.com",
                "screensaver.scr",
                "a.pif",
                "install.msi",
                "App.msixbundle",
                "run.bat",
                "script.ps1",
                "macro.vbs",
                "page.hta",
                "tweak.reg",
                "My document.lnk",
                "Meeting.url",
                "Folder.library-ms",
                "a.settingcontent-ms",
                "b.searchconnector-ms",
                "help.chm",
                "version.dll",
                "tool.jar",
                "install.sh",
                "Way2Go-x86_64.AppImage",
                "pkg.deb",
                "Notes.desktop",
                "Start.command",
                "Report.vsto",
                "Settings.ppkg",
                "x.ex\u{200B}e",
            ],
            Some(FileRisk::Program),
        );
        all(
            &["game.apk", "game.XAPK", "bundle.aab", "split.apks"],
            Some(FileRisk::AndroidApp),
        );
        all(
            &[
                "budget.xlsm",
                "letter.docm",
                "talk.pptm",
                "notes.one",
                "stock.accdb",
            ],
            Some(FileRisk::Macros),
        );
        all(
            &["disk.iso", "disk.img", "disk.vhdx", "Mac.dmg"],
            Some(FileRisk::DiskImage),
        );
    }

    #[test]
    fn leaves_everyday_files_alone() {
        all(
            &[
                "report.pdf",
                "letter.docx",
                "old letter.doc",
                "table.xlsx",
                "IMG_2031.jpg",
                "clip.mp4",
                "song.mp3",
                "page.html",
                "drawing.svg",
                "holiday.zip",
                "backup.tar.gz",
                "notes.txt",
                "main.rs",
                "example.com.pdf",
                "setup.exe.txt",
                "my.app.notes",
            ],
            None,
        );
    }

    #[test]
    fn only_a_last_extension_counts() {
        all(
            &["", ".", "..", "exe", "command", "README", "run", "a.", " "],
            None,
        );
        // A name that is only an ending still opens as one.
        all(&[".exe", ".Bat"], Some(FileRisk::Program));
        all(&[".bashrc", ".gitignore", ".profile"], None);
        all(&["a.exe-", "a.exe1", "a.exe,"], None);
    }

    #[test]
    fn spots_names_that_pretend() {
        all(
            &[
                "invoice.pdf.exe",
                "Invoice.PDF.Exe",
                "holiday.jpg.scr",
                "photo.png.apk",
                "scan.pdf.lnk",
                "invoice.pdf                                          .exe",
                "invoice.pdf...exe",
                "table.xlsx .js",
                "invoice.pdf\u{200B}.exe",
                "invoice.pd\u{200E}f.exe",
                "invoice.pdf\u{2800}\u{2800}.exe",
            ],
            Some(FileRisk::Disguised),
        );
        // Ordinary names with dots in them.
        all(
            &["jquery.min.js", "Way2Go-0.3.3.exe", "v1.2.pdf-tool.exe"],
            Some(FileRisk::Program),
        );
        all(&["report.pdf.docm"], Some(FileRisk::Macros));
    }

    #[test]
    fn nasty_names_do_not_get_past() {
        all(
            &[
                "x.ｅｘｅ",
                "x．exe",
                "x.EXE．",
                "x.exe.",
                "x.exe. . ",
                "x.exe\u{3000}",
                "x.exe\u{00A0}",
                "x.e\u{0445}e.exe",
                "\u{202E}gpj.exe",
                "发票.exe",
                "😀.bat",
                "x.ℯxe",
            ],
            Some(FileRisk::Program),
        );
        all(&["发票.pdf．exe"], Some(FileRisk::Disguised));
        // A Cyrillic look-alike is another ending: nothing opens it as a program.
        all(&["x.\u{0435}x\u{0435}"], None);
        // No length is too much.
        assert_eq!(classify(&"a.".repeat(100_000)), None);
        assert_eq!(classify(&format!("x.{}", "e".repeat(100_000))), None);
        assert_eq!(
            classify(&format!("{}.exe", "é".repeat(100_000))),
            Some(FileRisk::Program)
        );
    }
}
