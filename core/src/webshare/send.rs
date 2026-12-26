//! Moving file bytes from disk to a browser.
//!
//! Each download has a blocking thread that reads the disk and fills fixed-size buffers, and the
//! connection, which takes them over a short channel. The channel holds the reader back when the
//! network is slower, and reading ahead keeps both busy.

use std::collections::VecDeque;
use std::fs::File;
use std::io::{self, Read, Seek, SeekFrom};
use std::pin::Pin;
use std::sync::Arc;
use std::task::{Context, Poll, ready};

use bytes::{Bytes, BytesMut};
use hyper::body::{Frame, SizeHint};
use tokio::sync::mpsc;

use super::files::SharedFile;

/// Size of one buffer.
pub(super) const CHUNK: usize = 256 << 10;
/// Buffers waiting between disk and network.
const AHEAD: usize = 2;

/// Where a download's bytes go: collects them into buffers, reuses those, and leaves out the
/// start of the file or ZIP if the browser has it already.
pub(super) struct Out {
    tx: mpsc::Sender<io::Result<Bytes>>,
    /// Empty until there is something to put in it.
    buf: BytesMut,
    /// How much of `buf` is filled.
    len: usize,
    /// Bytes still to come, so that a small file gets a small buffer.
    left: u64,
    /// Buffers handed over. Once the network is done with one, it is used again.
    used: VecDeque<Bytes>,
    /// Bytes still to leave out.
    skip: u64,
}

impl Out {
    pub(super) fn new(tx: mpsc::Sender<io::Result<Bytes>>, skip: u64, left: u64) -> Self {
        Self {
            tx,
            buf: BytesMut::new(),
            len: 0,
            left,
            used: VecDeque::with_capacity(AHEAD + 2),
            skip,
        }
    }

    /// Fails once the browser has gone or the share has ended.
    pub(super) fn check(&self) -> io::Result<()> {
        if self.tx.is_closed() {
            Err(io::ErrorKind::BrokenPipe.into())
        } else {
            Ok(())
        }
    }

    /// Leaves out all of the next `len` bytes, if none of them are wanted.
    pub(super) fn pass_over(&mut self, len: u64) -> bool {
        let all = self.skip >= len;
        if all {
            self.skip -= len;
        }
        all
    }

    /// Leaves out as many of the next `len` bytes as are not wanted, and returns how many.
    pub(super) fn skip_up_to(&mut self, len: u64) -> u64 {
        let skipped = self.skip.min(len);
        self.skip -= skipped;
        skipped
    }

    /// Writes a few bytes that are at hand.
    pub(super) fn write(&mut self, bytes: &[u8]) -> io::Result<()> {
        let skipped = self.skip_up_to(bytes.len() as u64);
        let mut rest = &bytes[usize::try_from(skipped).unwrap_or(bytes.len())..];
        while !rest.is_empty() {
            let n = rest.len().min(self.room());
            self.buf[self.len..self.len + n].copy_from_slice(&rest[..n]);
            rest = &rest[n..];
            self.advance(n)?;
        }
        Ok(())
    }

    /// Copies exactly `left` bytes from `file`, showing each piece to `look`. Fails if the file
    /// ends before that.
    pub(super) fn copy(
        &mut self,
        file: &mut File,
        mut left: u64,
        mut look: impl FnMut(&[u8]),
    ) -> io::Result<()> {
        while left > 0 {
            let room = self.room();
            let want = usize::try_from(left).unwrap_or(room).min(room);
            let part = &mut self.buf[self.len..self.len + want];
            let got = file.read(part)?;
            if got == 0 {
                return Err(io::ErrorKind::UnexpectedEof.into());
            }
            look(&part[..got]);
            left -= got as u64;
            self.advance(got)?;
        }
        Ok(())
    }

    /// Free bytes in the buffer: at least one.
    fn room(&mut self) -> usize {
        if self.buf.is_empty() {
            self.buf = self.fresh();
        }
        self.buf.len() - self.len
    }

    fn advance(&mut self, n: usize) -> io::Result<()> {
        self.len += n;
        if self.len == self.buf.len() {
            self.flush()
        } else {
            Ok(())
        }
    }

    /// Hands the buffer over. Waits while the network is behind, and fails once the browser has
    /// gone or the share has ended.
    fn flush(&mut self) -> io::Result<()> {
        if self.len == 0 {
            return Ok(());
        }
        let mut full = std::mem::take(&mut self.buf);
        full.truncate(self.len);
        self.left = self.left.saturating_sub(self.len as u64);
        self.len = 0;
        let full = full.freeze();
        self.used.push_back(full.clone());
        self.tx
            .blocking_send(Ok(full))
            .map_err(|_| io::ErrorKind::BrokenPipe.into())
    }

    fn fresh(&mut self) -> BytesMut {
        let size = match usize::try_from(self.left) {
            Ok(left @ 1..CHUNK) => left,
            _ => CHUNK,
        };
        if self.used.len() > AHEAD
            && let Some(oldest) = self.used.pop_front()
            && let Ok(mut buf) = oldest.try_into_mut()
        {
            buf.resize(size, 0);
            return buf;
        }
        BytesMut::zeroed(size)
    }
}

/// Runs `produce` on a blocking thread and returns the other end: `len` bytes, starting `skip`
/// bytes into what it writes. An error from it breaks the download off, so that the browser never
/// takes half a file for a whole one.
pub(super) fn stream(
    skip: u64,
    len: u64,
    report: Box<dyn Report>,
    produce: impl FnOnce(&mut Out) -> io::Result<()> + Send + 'static,
) -> Body {
    let (tx, rx) = mpsc::channel(AHEAD);
    tokio::task::spawn_blocking(move || {
        let mut out = Out::new(tx.clone(), skip, len);
        if let Err(e) = produce(&mut out).and_then(|()| out.flush()) {
            // Nobody is there to hear it if the browser has gone.
            let _ = tx.blocking_send(Err(e));
        }
    });
    Body::Stream(Stream {
        rx,
        left: len,
        sent: 0,
        report,
    })
}

/// `len` bytes of one file from `start`. `open` is the file, already checked.
pub(super) fn stream_file(
    files: Arc<Vec<SharedFile>>,
    index: usize,
    mut open: File,
    (start, len): (u64, u64),
    report: Box<dyn Report>,
) -> Body {
    stream(0, len, report, move |out| {
        let file = &files[index];
        open.seek(SeekFrom::Start(start))?;
        if len > 0 {
            // The last byte waits until the file is known to be the same as when it was shared.
            out.copy(&mut open, len - 1, |_| {})?;
            file.unchanged(&open)?;
            out.copy(&mut open, 1, |_| {})?;
        }
        Ok(())
    })
}

/// Hears how a download is doing.
pub(super) trait Report: Send {
    /// `sent` bytes of this answer have gone to the connection.
    fn progress(&mut self, sent: u64);
    /// The answer is over, `complete` or cut short.
    fn ended(&mut self, complete: bool);
}

/// The body of an answer.
pub(super) enum Body {
    /// A page, or nothing.
    Whole(Bytes),
    /// A download.
    Stream(Stream),
}

pub(super) struct Stream {
    rx: mpsc::Receiver<io::Result<Bytes>>,
    left: u64,
    sent: u64,
    report: Box<dyn Report>,
}

impl Drop for Stream {
    fn drop(&mut self) {
        self.report.ended(self.left == 0);
    }
}

impl Stream {
    fn next(&mut self, cx: &mut Context<'_>) -> Poll<Option<io::Result<Bytes>>> {
        if self.left == 0 {
            return Poll::Ready(None);
        }
        let mut bytes = match ready!(self.rx.poll_recv(cx)) {
            Some(Ok(bytes)) => bytes,
            Some(Err(e)) => return Poll::Ready(Some(Err(e))),
            None => return Poll::Ready(Some(Err(io::ErrorKind::UnexpectedEof.into()))),
        };
        if bytes.len() as u64 > self.left {
            // A range that ends before the ZIP does.
            bytes.truncate(usize::try_from(self.left).unwrap_or(usize::MAX));
        }
        self.left -= bytes.len() as u64;
        self.sent += bytes.len() as u64;
        self.report.progress(self.sent);
        Poll::Ready(Some(Ok(bytes)))
    }
}

impl hyper::body::Body for Body {
    type Data = Bytes;
    type Error = io::Error;

    fn poll_frame(
        self: Pin<&mut Self>,
        cx: &mut Context<'_>,
    ) -> Poll<Option<io::Result<Frame<Bytes>>>> {
        match self.get_mut() {
            Self::Whole(bytes) if bytes.is_empty() => Poll::Ready(None),
            Self::Whole(bytes) => Poll::Ready(Some(Ok(Frame::data(std::mem::take(bytes))))),
            Self::Stream(stream) => stream.next(cx).map(|b| b.map(|r| r.map(Frame::data))),
        }
    }

    fn is_end_stream(&self) -> bool {
        self.size_hint().exact() == Some(0)
    }

    fn size_hint(&self) -> SizeHint {
        SizeHint::with_exact(match self {
            Self::Whole(bytes) => bytes.len() as u64,
            Self::Stream(stream) => stream.left,
        })
    }
}
