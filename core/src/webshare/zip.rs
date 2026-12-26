//! "Download all": a ZIP put together while it is sent, without a temporary file.
//!
//! Files are stored, not compressed: photos, videos and documents hardly shrink, and this way the
//! length and the place of every byte are known before the first one is sent. That gives browsers
//! an exact progress bar, and lets them carry on after a dropped connection.
//!
//! Written after APPNOTE.TXT 6.3.10. Names are UTF-8. ZIP64 records appear only where a size, an
//! offset or a count needs them. Every checksum comes right before its file, which all programs
//! can read, except for large files: working theirs out first would keep the browser waiting, so
//! it follows the file in a data descriptor.

use std::fs::File;
use std::io::{self, Read, Seek, SeekFrom};
use std::sync::OnceLock;
use std::time::UNIX_EPOCH;

use crc32fast::Hasher;

use super::files::SharedFile;
use super::send::{CHUNK, Out};

/// From this size on, a file's checksum follows it instead of coming first. A phone reads this
/// much in a fraction of a second.
const CHECKSUM_LAST: u64 = 64 << 20;
/// Files up to this size are held in memory for a moment, so that they are read only once.
const READ_ONCE: u64 = 1 << 20;
/// Largest size, offset and count without ZIP64. The all-ones values mean "see the ZIP64 record".
const MAX_32: u64 = 0xFFFF_FFFE;
const MAX_16: usize = 0xFFFE;

const LOCAL_HEADER: u64 = 30;
const CENTRAL_HEADER: u64 = 46;
const TIMESTAMP_EXTRA: u64 = 9;
const END_RECORD: u64 = 22;
const ZIP64_END: u64 = 56 + 20;

/// Flag bits: names are UTF-8 (11), and sizes and checksum follow the data (3).
const FLAG_UTF8: u16 = 1 << 11;
const FLAG_DESCRIPTOR: u16 = 1 << 3;

/// The plan of a ZIP: where everything goes.
#[derive(Debug)]
pub(super) struct Archive {
    entries: Vec<Entry>,
    central_offset: u64,
    central_size: u64,
    zip64: bool,
    pub(super) size: u64,
}

#[derive(Debug)]
struct Entry {
    /// Where its local header starts.
    offset: u64,
    path: String,
    size: u64,
    /// Seconds since 1970, for the timestamp field.
    unix_time: u32,
    /// The same in local time, as MS-DOS stored it: date in the high half, time in the low.
    dos_time: u32,
    /// Worked out when it is first needed, and kept for the central directory and for resuming.
    crc: OnceLock<u32>,
}

impl Entry {
    fn checksum_last(&self) -> bool {
        self.size >= CHECKSUM_LAST
    }

    fn large(&self) -> bool {
        self.size > MAX_32
    }

    fn local_header_len(&self) -> u64 {
        let zip64 = if self.large() { 20 } else { 0 };
        LOCAL_HEADER + self.path.len() as u64 + TIMESTAMP_EXTRA + zip64
    }

    fn descriptor_len(&self) -> u64 {
        match (self.checksum_last(), self.large()) {
            (false, _) => 0,
            (true, false) => 16,
            (true, true) => 24,
        }
    }

    /// Bytes of the ZIP64 field in the central directory, without its own 4-byte header.
    fn central_zip64_len(&self) -> u16 {
        let sizes = if self.large() { 16 } else { 0 };
        let offset = if self.offset > MAX_32 { 8 } else { 0 };
        sizes + offset
    }

    fn central_extra_len(&self) -> u64 {
        let zip64 = match self.central_zip64_len() {
            0 => 0,
            n => 4 + u64::from(n),
        };
        TIMESTAMP_EXTRA + zip64
    }

    fn flags(&self) -> u16 {
        if self.checksum_last() {
            FLAG_UTF8 | FLAG_DESCRIPTOR
        } else {
            FLAG_UTF8
        }
    }

    fn version_needed(&self) -> u16 {
        if self.central_zip64_len() > 0 { 45 } else { 20 }
    }

    /// The file's checksum, reading all of it unless that was done before. Fails if whoever
    /// `out` leads to has gone, so that nobody can keep the disk busy after they left.
    fn checksum(&self, file: &SharedFile, open: &mut File, out: &Out) -> io::Result<u32> {
        if let Some(&crc) = self.crc.get() {
            return Ok(crc);
        }
        open.seek(SeekFrom::Start(0))?;
        let mut hasher = Hasher::new();
        let mut buf = vec![0u8; CHUNK];
        let mut left = self.size;
        while left > 0 {
            out.check()?;
            let want = usize::try_from(left).unwrap_or(buf.len()).min(buf.len());
            let got = open.read(&mut buf[..want])?;
            if got == 0 {
                return Err(io::ErrorKind::UnexpectedEof.into());
            }
            hasher.update(&buf[..got]);
            left -= got as u64;
        }
        file.unchanged(open)?;
        self.same_checksum(hasher.finalize())
    }

    /// Keeps `crc`, or makes sure that it is the one from before.
    fn same_checksum(&self, crc: u32) -> io::Result<u32> {
        if *self.crc.get_or_init(|| crc) == crc {
            Ok(crc)
        } else {
            Err(io::Error::new(
                io::ErrorKind::InvalidData,
                "the file changed while it was sent",
            ))
        }
    }

    /// Reads a small file into `content` and returns its checksum.
    fn read_small(
        &self,
        file: &SharedFile,
        open: &mut File,
        content: &mut Vec<u8>,
    ) -> io::Result<u32> {
        content.clear();
        // One byte more would show that it has grown.
        open.take(self.size + 1).read_to_end(content)?;
        if content.len() as u64 != self.size {
            return Err(io::ErrorKind::UnexpectedEof.into());
        }
        file.unchanged(open)?;
        self.same_checksum(crc32fast::hash(content))
    }

    fn write_local_header(&self, out: &mut Vec<u8>, crc: u32) {
        let (crc, size) = if self.checksum_last() {
            (0, 0)
        } else {
            (crc, low_32(self.size))
        };
        let size = if self.large() { u32::MAX } else { size };
        u32le(out, 0x0403_4b50);
        u16le(out, self.version_needed());
        u16le(out, self.flags());
        u16le(out, 0); // stored
        u32le(out, self.dos_time);
        u32le(out, crc);
        u32le(out, size);
        u32le(out, size);
        u16le(out, low_16(self.path.len()));
        u16le(
            out,
            low_16(usize_of(TIMESTAMP_EXTRA)) + if self.large() { 20 } else { 0 },
        );
        out.extend_from_slice(self.path.as_bytes());
        if self.large() {
            // Present so that the descriptor's sizes are read as 64-bit numbers.
            u16le(out, 1);
            u16le(out, 16);
            u64le(out, 0);
            u64le(out, 0);
        }
        self.write_timestamp(out);
    }

    fn write_descriptor(&self, out: &mut Vec<u8>, crc: u32) {
        u32le(out, 0x0807_4b50);
        u32le(out, crc);
        for _ in 0..2 {
            if self.large() {
                u64le(out, self.size);
            } else {
                u32le(out, low_32(self.size));
            }
        }
    }

    fn write_central_header(&self, out: &mut Vec<u8>, crc: u32) {
        let size = if self.large() {
            u32::MAX
        } else {
            low_32(self.size)
        };
        u32le(out, 0x0201_4b50);
        // "Made by" MS-DOS: no Unix permissions, so programs use their usual ones.
        u16le(out, 45);
        u16le(out, self.version_needed());
        u16le(out, self.flags());
        u16le(out, 0);
        u32le(out, self.dos_time);
        u32le(out, crc);
        u32le(out, size);
        u32le(out, size);
        u16le(out, low_16(self.path.len()));
        u16le(out, low_16(usize_of(self.central_extra_len())));
        u16le(out, 0); // comment
        u16le(out, 0); // disk
        u16le(out, 0); // internal attributes
        u32le(out, 0); // external attributes
        u32le(
            out,
            if self.offset > MAX_32 {
                u32::MAX
            } else {
                low_32(self.offset)
            },
        );
        out.extend_from_slice(self.path.as_bytes());
        let zip64 = self.central_zip64_len();
        if zip64 > 0 {
            u16le(out, 1);
            u16le(out, zip64);
            if self.large() {
                u64le(out, self.size);
                u64le(out, self.size);
            }
            if self.offset > MAX_32 {
                u64le(out, self.offset);
            }
        }
        self.write_timestamp(out);
    }

    /// When the file was last changed, in UTC ("UT"). The MS-DOS time knows no time zone.
    fn write_timestamp(&self, out: &mut Vec<u8>) {
        u16le(out, 0x5455);
        u16le(out, 5);
        out.push(1);
        u32le(out, self.unix_time);
    }
}

impl Archive {
    /// Plans a ZIP of `files`. `utc_offset` is this device's time zone in seconds.
    pub(super) fn new(files: &[SharedFile], utc_offset: i32) -> Self {
        let mut offset = 0u64;
        let mut entries = Vec::with_capacity(files.len());
        for file in files {
            let seconds = file
                .modified
                .and_then(|t| t.duration_since(UNIX_EPOCH).ok())
                .map_or(0, |d| d.as_secs());
            let entry = Entry {
                offset,
                path: file.path(),
                size: file.size,
                unix_time: u32::try_from(seconds).unwrap_or(u32::MAX),
                dos_time: dos_time(seconds.saturating_add_signed(utc_offset.into())),
                crc: OnceLock::new(),
            };
            offset = offset
                .saturating_add(entry.local_header_len() + entry.size + entry.descriptor_len());
            entries.push(entry);
        }
        let central_size: u64 = entries
            .iter()
            .map(|e| CENTRAL_HEADER + e.path.len() as u64 + e.central_extra_len())
            .sum();
        let zip64 = offset > MAX_32 || central_size > MAX_32 || entries.len() > MAX_16;
        let end = END_RECORD + if zip64 { ZIP64_END } else { 0 };
        Self {
            entries,
            central_offset: offset,
            central_size,
            zip64,
            size: offset.saturating_add(central_size + end),
        }
    }

    /// Writes the ZIP to `out`, which leaves out what the browser has already. `files` are those
    /// the plan was made for. Blocks, so call it from a thread of its own.
    pub(super) fn write(&self, files: &[SharedFile], out: &mut Out) -> io::Result<()> {
        let mut head = Vec::with_capacity(1024);
        let mut content = Vec::new();
        for (entry, file) in self.entries.iter().zip(files) {
            let head_len = entry.local_header_len();
            if out.pass_over(head_len + entry.size + entry.descriptor_len()) {
                continue;
            }
            head.clear();
            let mut open = file.open()?;
            if entry.size <= READ_ONCE {
                let crc = entry.read_small(file, &mut open, &mut content)?;
                entry.write_local_header(&mut head, crc);
                debug_assert_eq!(head.len() as u64, head_len);
                out.write(&head)?;
                out.write(&content)?;
                continue;
            }
            let crc = if entry.checksum_last() {
                0
            } else {
                entry.checksum(file, &mut open, out)?
            };
            entry.write_local_header(&mut head, crc);
            debug_assert_eq!(head.len() as u64, head_len);
            out.write(&head)?;

            let skipped = out.skip_up_to(entry.size);
            open.seek(SeekFrom::Start(skipped))?;
            let mut hasher = Hasher::new();
            out.copy(&mut open, entry.size - skipped, |bytes| {
                hasher.update(bytes);
            })?;
            file.unchanged(&open)?;
            if skipped == 0 {
                entry.same_checksum(hasher.finalize())?;
            }
            if entry.checksum_last() {
                head.clear();
                entry.write_descriptor(&mut head, entry.checksum(file, &mut open, out)?);
                out.write(&head)?;
            }
        }
        for (entry, file) in self.entries.iter().zip(files) {
            head.clear();
            // Known by now, unless the browser came back for the last part only.
            let crc = match entry.crc.get() {
                Some(&crc) => crc,
                None => entry.checksum(file, &mut file.open()?, out)?,
            };
            entry.write_central_header(&mut head, crc);
            out.write(&head)?;
        }
        head.clear();
        self.write_end(&mut head);
        out.write(&head)
    }

    fn write_end(&self, out: &mut Vec<u8>) {
        let count = self.entries.len();
        if self.zip64 {
            u32le(out, 0x0606_4b50);
            u64le(out, 56 - 12); // size of the rest of this record
            u16le(out, 45);
            u16le(out, 45);
            u32le(out, 0); // this disk
            u32le(out, 0); // disk of the central directory
            u64le(out, count as u64);
            u64le(out, count as u64);
            u64le(out, self.central_size);
            u64le(out, self.central_offset);
            u32le(out, 0x0706_4b50);
            u32le(out, 0);
            u64le(out, self.central_offset + self.central_size);
            u32le(out, 1); // number of disks
        }
        let count = low_16(count.min(usize::from(u16::MAX)));
        u32le(out, 0x0605_4b50);
        u16le(out, 0);
        u16le(out, 0);
        u16le(out, count);
        u16le(out, count);
        u32le(out, low_32(self.central_size.min(u32::MAX.into())));
        u32le(out, low_32(self.central_offset.min(u32::MAX.into())));
        u16le(out, 0); // comment
    }
}

/// The part of a number that fits, for values already known to fit.
fn low_32(n: u64) -> u32 {
    debug_assert!(n <= u32::MAX.into());
    u32::try_from(n).unwrap_or(u32::MAX)
}

fn low_16(n: usize) -> u16 {
    debug_assert!(n <= u16::MAX.into());
    u16::try_from(n).unwrap_or(u16::MAX)
}

fn usize_of(n: u64) -> usize {
    usize::try_from(n).unwrap_or(usize::MAX)
}

fn u16le(out: &mut Vec<u8>, n: u16) {
    out.extend_from_slice(&n.to_le_bytes());
}

fn u32le(out: &mut Vec<u8>, n: u32) {
    out.extend_from_slice(&n.to_le_bytes());
}

fn u64le(out: &mut Vec<u8>, n: u64) {
    out.extend_from_slice(&n.to_le_bytes());
}

/// Seconds since 1970 as MS-DOS date (high half) and time (low half), which cover 1980 to 2107 in
/// steps of two seconds.
fn dos_time(seconds: u64) -> u32 {
    /// 1980-01-01 and the last moment of 2107.
    const FIRST: u64 = 315_532_800;
    const LAST: u64 = 4_354_819_199;
    let seconds = seconds.clamp(FIRST, LAST);
    // Days to a calendar date, after Howard Hinnant's `civil_from_days`: years start in March, so
    // that a leap day comes last.
    let days = seconds / 86_400 + 719_468;
    let era = days / 146_097;
    let day_of_era = days % 146_097;
    let year_of_era =
        (day_of_era - day_of_era / 1_460 + day_of_era / 36_524 - day_of_era / 146_096) / 365;
    let day_of_year = day_of_era - (365 * year_of_era + year_of_era / 4 - year_of_era / 100);
    let shifted_month = (5 * day_of_year + 2) / 153;
    let day = day_of_year - (153 * shifted_month + 2) / 5 + 1;
    let month = if shifted_month < 10 {
        shifted_month + 3
    } else {
        shifted_month - 9
    };
    let year = year_of_era + era * 400 + u64::from(month <= 2);
    let time = seconds % 86_400;
    let date = ((year - 1980) << 9) | (month << 5) | day;
    let clock = ((time / 3_600) << 11) | ((time / 60 % 60) << 5) | ((time % 60) / 2);
    low_32((date << 16) | clock)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn dos_times_are_calendar_times() {
        let date = |y: u32, m: u32, d: u32, h: u32, min: u32, s: u32| {
            ((((y - 1980) << 9) | (m << 5) | d) << 16) | (h << 11) | (min << 5) | (s / 2)
        };
        for (seconds, want) in [
            (0, date(1980, 1, 1, 0, 0, 0)),
            (951_782_399, date(2000, 2, 28, 23, 59, 58)),
            (951_782_400, date(2000, 2, 29, 0, 0, 0)),
            (1_798_250_745, date(2026, 12, 26, 2, 5, 45)),
            (4_107_542_400, date(2100, 3, 1, 0, 0, 0)),
            (u64::MAX, date(2107, 12, 31, 23, 59, 58)),
        ] {
            assert_eq!(dos_time(seconds), want, "{seconds}");
        }
    }

    #[test]
    fn nothing_more_is_read_for_a_browser_that_left() {
        let dir = tempfile::tempdir().unwrap();
        for name in ["a", "b"] {
            std::fs::write(dir.path().join(name), vec![1u8; 3 << 20]).unwrap();
        }
        let paths = [dir.path().join("a"), dir.path().join("b")];
        let files = crate::transfer::collect_files(&paths).unwrap();
        let files = super::super::files::prepare(files).unwrap();
        let archive = Archive::new(&files, 0);
        let (tx, rx) = tokio::sync::mpsc::channel(1);
        drop(rx);
        let result = archive.write(&files, &mut Out::new(tx, 0, archive.size));
        assert_eq!(result.unwrap_err().kind(), io::ErrorKind::BrokenPipe);
        assert!(archive.entries.iter().all(|e| e.crc.get().is_none()));
    }

    /// Files over 4 GB cannot be part of a test that runs everywhere, but the plan and the
    /// headers for them can.
    #[test]
    fn headers_are_as_long_as_planned_on_both_sides_of_4_gb() {
        for (size, offset) in [
            (0, 0),
            (CHECKSUM_LAST - 1, MAX_32),
            (CHECKSUM_LAST, MAX_32 + 1),
            (MAX_32, 0),
            (MAX_32 + 1, 0),
            (MAX_32 + 2, u64::MAX / 2),
        ] {
            let entry = Entry {
                offset,
                path: "Trip/照片.jpg".into(),
                size,
                unix_time: 0,
                dos_time: 0,
                crc: OnceLock::new(),
            };
            let mut out = Vec::new();
            entry.write_local_header(&mut out, 1);
            assert_eq!(out.len() as u64, entry.local_header_len());
            out.clear();
            entry.write_central_header(&mut out, 1);
            assert_eq!(
                out.len() as u64,
                CENTRAL_HEADER + entry.path.len() as u64 + entry.central_extra_len()
            );
            out.clear();
            if entry.checksum_last() {
                entry.write_descriptor(&mut out, 1);
            }
            assert_eq!(out.len() as u64, entry.descriptor_len());
        }
    }
}
