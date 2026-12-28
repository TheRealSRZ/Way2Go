//! Files that keep their dates, and files that are already there: what is saved, what goes over
//! the network, and what strangers can find out.

use std::collections::HashMap;
use std::convert::Infallible;
use std::fs::File;
use std::net::{Ipv4Addr, SocketAddr};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, AtomicU64, AtomicUsize, Ordering};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

use aws_lc_rs::digest::{SHA256, digest};
use bytes::Bytes;
use http_body_util::{BodyExt, Full};
use hyper::body::Incoming;
use hyper::service::service_fn;
use hyper::{Request, Response, StatusCode};
use hyper_util::rt::TokioIo;
use tokio::io::{AsyncReadExt, AsyncWriteExt};
use tokio::net::{TcpListener, TcpStream};
use tokio::sync::mpsc::{self, UnboundedReceiver};
use tokio::time::timeout;
use tokio_rustls::{TlsAcceptor, TlsConnector};
use tokio_util::sync::CancellationToken;
use way2go_core::tls::{self, SessionCertificate};
use way2go_core::transfer::protocol::{SameFile, SameRequest, push_batch_header};
use way2go_core::transfer::{
    Connection, FileOffer, OfferRequest, OfferResponse, OutgoingFile, collect_files, connect,
};
use way2go_core::{
    DeviceInfo, DeviceType, Error, Fingerprint, Identity, Receiver, ReceiverConfig, ReceiverEvent,
    Recipient, Result, SendEvent, SendOptions, authenticate_client, authenticate_server,
    send_files,
};

const WAIT: Duration = Duration::from_secs(60);
/// 2001-09-09, with milliseconds.
const DATE: i64 = 1_000_000_000_123;
/// Too large for a batch.
const LARGE: usize = (1 << 20) + 77;
const FEATURES: &[&str] = &["resume", "batch", "skip"];

/// A receiver that accepts every offer, from a sender it trusts or not, and passes its other
/// events on.
struct Pc {
    receiver: Receiver,
    fingerprint: Fingerprint,
    events: UnboundedReceiver<ReceiverEvent>,
    dir: tempfile::TempDir,
}

impl Pc {
    async fn start(trusted: bool, adjust: impl FnOnce(&mut ReceiverConfig, &Path)) -> Self {
        let dir = tempfile::tempdir().unwrap();
        let identity = Arc::new(Identity::generate().unwrap());
        let fingerprint = identity.fingerprint();
        let device = DeviceInfo::new("PC", DeviceType::Desktop);
        let mut config = ReceiverConfig::new(device, dir.path());
        // Other tests, or a virus scanner, keep the disk busy. By default a search that takes too
        // long is given up, and the file gets a numbered copy.
        config.search_time = Duration::from_secs(1);
        adjust(&mut config, dir.path());
        let addr = SocketAddr::from((Ipv4Addr::LOCALHOST, 0));
        let (receiver, mut all) = Receiver::bind(identity, config, addr).await.unwrap();
        let (tx, events) = mpsc::unbounded_channel();
        tokio::spawn(async move {
            while let Some(event) = all.recv().await {
                match event {
                    ReceiverEvent::Offer(offer) if trusted => offer.accept_trusted(),
                    ReceiverEvent::Offer(offer) => offer.accept(),
                    event => {
                        if tx.send(event).is_err() {
                            return;
                        }
                    }
                }
            }
        });
        Self {
            receiver,
            fingerprint,
            events,
            dir,
        }
    }

    fn addr(&self) -> SocketAddr {
        self.receiver.local_addr()
    }

    fn path(&self, name: &str) -> PathBuf {
        self.dir.path().join(name)
    }

    fn put(&self, name: &str, data: &[u8]) {
        write(&self.path(name), data);
    }

    /// Every event up to the end of the transfer.
    async fn log(&mut self) -> Log {
        let mut log = Log::default();
        loop {
            match timeout(WAIT, self.events.recv()).await.unwrap().unwrap() {
                ReceiverEvent::FileReceived {
                    path,
                    already_there,
                    ..
                } => {
                    let name = path.strip_prefix(self.dir.path()).unwrap();
                    let name = name.to_string_lossy().replace('\\', "/");
                    log.saved.insert(name, already_there);
                }
                ReceiverEvent::Progress {
                    file_id, received, ..
                } => {
                    log.progress.insert(file_id, received);
                }
                ReceiverEvent::Interrupted { .. } => log.interrupted += 1,
                ReceiverEvent::FileFailed { error, .. } => panic!("a file failed: {error}"),
                ReceiverEvent::Finished { .. } => {
                    log.finished = true;
                    return log;
                }
                ReceiverEvent::Cancelled { .. } => return log,
                _ => {}
            }
        }
    }
}

/// What a receiver told its app about one transfer.
#[derive(Default, Debug)]
struct Log {
    /// Each saved file's path, and whether it was there already.
    saved: HashMap<String, bool>,
    progress: HashMap<String, u64>,
    interrupted: usize,
    finished: bool,
}

fn write(path: &Path, data: &[u8]) {
    std::fs::create_dir_all(path.parent().unwrap()).unwrap();
    std::fs::write(path, data).unwrap();
}

fn data(size: usize, seed: usize) -> Vec<u8> {
    (0..size)
        .map(|i| (i * 7 + i / 251 + seed).to_le_bytes()[0])
        .collect()
}

fn sha(data: &[u8]) -> [u8; 32] {
    digest(&SHA256, data).as_ref().try_into().unwrap()
}

fn tree(root: &Path) -> Vec<String> {
    let mut out = Vec::new();
    let mut folders = vec![root.to_path_buf()];
    while let Some(folder) = folders.pop() {
        for entry in std::fs::read_dir(folder).unwrap() {
            let path = entry.unwrap().path();
            if path.symlink_metadata().unwrap().is_dir() {
                folders.push(path);
            } else {
                let relative = path.strip_prefix(root).unwrap();
                out.push(relative.to_string_lossy().replace('\\', "/"));
            }
        }
    }
    out.sort();
    out
}

/// The same once no part is left: those of strangers are deleted only after the answer.
async fn settled_tree(root: &Path) -> Vec<String> {
    let settled = async {
        loop {
            let files = tree(root);
            if !files.iter().any(|f| f.ends_with(".way2go-part")) {
                return files;
            }
            tokio::time::sleep(Duration::from_millis(20)).await;
        }
    };
    let settled = timeout(WAIT, settled).await;
    settled.expect("a partial file was left behind")
}

fn set_date(path: &Path, date: SystemTime) {
    let file = File::options().write(true).open(path).unwrap();
    file.set_modified(date).unwrap();
}

fn date(path: &Path) -> SystemTime {
    path.metadata().unwrap().modified().unwrap()
}

fn unix_ms(ms: i64) -> SystemTime {
    UNIX_EPOCH + Duration::from_millis(ms.unsigned_abs())
}

/// Whether two dates are the same for every file system: FAT keeps only every other second.
fn same_date(a: SystemTime, b: SystemTime) -> bool {
    let apart = a.duration_since(b).or_else(|_| b.duration_since(a));
    apart.unwrap() <= Duration::from_secs(2)
}

/// What sending came to.
struct Sent {
    result: Result<()>,
    /// Each confirmed file, and whether it was there already.
    files: HashMap<String, bool>,
    /// Files that had bytes on the way.
    progress: Vec<String>,
    reconnects: usize,
    /// What came right after each reconnect, if it was progress: the file and how much of it.
    resumed: Vec<(String, u64)>,
}

struct Phone {
    identity: Arc<Identity>,
}

impl Phone {
    fn new() -> Self {
        Self {
            identity: Arc::new(Identity::generate().unwrap()),
        }
    }

    async fn send(
        &self,
        addr: SocketAddr,
        to: Fingerprint,
        files: Vec<OutgoingFile>,
        adjust: impl FnOnce(&mut SendOptions),
    ) -> Sent {
        self.send_until(addr, to, files, adjust, CancellationToken::new())
            .await
    }

    async fn send_until(
        &self,
        addr: SocketAddr,
        to: Fingerprint,
        files: Vec<OutgoingFile>,
        adjust: impl FnOnce(&mut SendOptions),
        cancel: CancellationToken,
    ) -> Sent {
        let mut options = SendOptions::new(DeviceInfo::new("Phone", DeviceType::Phone));
        adjust(&mut options);
        let (tx, mut events) = mpsc::unbounded_channel();
        let to = Recipient::Verified(to);
        let sending = send_files(self.identity.clone(), addr, to, files, options, tx, cancel);
        let result = timeout(WAIT, sending).await.unwrap().map(drop);
        let mut sent = Sent {
            result,
            files: HashMap::new(),
            progress: Vec::new(),
            reconnects: 0,
            resumed: Vec::new(),
        };
        let mut reconnected = false;
        while let Ok(event) = events.try_recv() {
            let after_reconnect = std::mem::replace(&mut reconnected, false);
            match event {
                SendEvent::FileSent {
                    file_id,
                    already_there,
                } => {
                    let before = sent.files.insert(file_id, already_there);
                    assert!(before.is_none(), "reported twice");
                }
                SendEvent::Progress {
                    file_id, sent: at, ..
                } => {
                    if after_reconnect {
                        sent.resumed.push((file_id.clone(), at));
                    }
                    sent.progress.push(file_id);
                }
                SendEvent::Reconnecting { .. } => {
                    sent.reconnects += 1;
                    reconnected = true;
                }
                _ => {}
            }
        }
        sent
    }
}

/// A folder `Trip` with these files.
fn trip(files: &[(&str, &[u8])]) -> (tempfile::TempDir, Vec<OutgoingFile>) {
    let src = tempfile::tempdir().unwrap();
    for (name, data) in files {
        write(&src.path().join("Trip").join(name), data);
    }
    let files = collect_files(&[src.path().join("Trip")]).unwrap();
    (src, files)
}

/// A sender written by hand, to say things the real one never says.
struct Raw {
    conn: Connection,
    identity: Arc<Identity>,
    offer: OfferResponse,
}

impl Raw {
    async fn offer(pc: &Pc, files: Vec<FileOffer>, features: &[&str]) -> Self {
        let identity = Arc::new(Identity::generate().unwrap());
        Self::offer_as(identity, pc, files, features).await
    }

    async fn offer_as(
        identity: Arc<Identity>,
        pc: &Pc,
        files: Vec<FileOffer>,
        features: &[&str],
    ) -> Self {
        let mut conn = connect(&identity, pc.addr(), None).await.unwrap();
        let request = OfferRequest {
            sender: DeviceInfo::new("Raw", DeviceType::Desktop),
            files,
            text: None,
            pin: None,
            features: features.iter().map(|&f| f.to_owned()).collect(),
        };
        let offer = conn.offer(&request).await.unwrap();
        Self {
            conn,
            identity,
            offer,
        }
    }

    async fn same(&mut self, files: &[(&str, [u8; 32])]) -> Result<Vec<String>> {
        let files = files.iter().map(|(id, sha256)| SameFile {
            id: (*id).to_owned(),
            sha256: *sha256,
        });
        let asking = self.conn.same(&self.offer.session, files.collect());
        timeout(WAIT, asking).await.unwrap()
    }

    /// Uploads one file on its own.
    async fn upload(&mut self, id: &str, data: &[u8]) -> Result<()> {
        let src = tempfile::NamedTempFile::new().unwrap();
        std::fs::write(src.path(), data).unwrap();
        let (session, token) = (&self.offer.session, &self.offer.tokens[id]);
        let size = data.len() as u64;
        let sha256 = self
            .conn
            .upload(session, id, token, src.path(), size, Arc::new(|_| {}))
            .await?;
        self.conn.complete(session, id, sha256).await
    }

    /// Uploads one file as a batch.
    async fn upload_batch(&mut self, id: &str, data: &[u8]) -> Result<u16> {
        let mut body = Vec::new();
        push_batch_header(&mut body, id, &self.offer.tokens[id]).unwrap();
        body.extend_from_slice(data);
        body.extend_from_slice(&sha(data));
        let results = self.conn.upload_batch(&self.offer.session, body).await?;
        Ok(results[0].status)
    }
}

fn offered(id: &str, size: usize) -> FileOffer {
    FileOffer {
        id: id.to_owned(),
        name: format!("{id}.bin"),
        size: size as u64,
        mime: None,
        path: None,
        modified: None,
    }
}

fn is_status(result: &Result<Vec<String>>, status: &str) -> bool {
    matches!(result, Err(Error::Protocol(m)) if m.contains(status))
}

// ---------------------------------------------------------------------------------------------
// Dates
// ---------------------------------------------------------------------------------------------

#[tokio::test]
async fn dates_are_kept_in_batches_and_single_uploads() {
    for batch in [true, false] {
        let mut pc = Pc::start(false, |_, _| {}).await;
        let (src, _) = trip(&[
            ("small.jpg", &data(3000, 1)),
            ("Day 1/empty", b""),
            ("Day 1/large.mov", &data(LARGE, 2)),
        ]);
        let names = tree(src.path());
        for (n, name) in (0..).zip(&names) {
            set_date(&src.path().join(name), unix_ms(DATE + n * 86_400_000));
        }
        let files = collect_files(&[src.path().join("Trip")]).unwrap();
        assert!(files.iter().all(|f| f.modified.is_some()));
        let sent = Phone::new()
            .send(pc.addr(), pc.fingerprint, files, |o| o.batch = batch)
            .await;
        sent.result.unwrap();
        pc.log().await;
        assert_eq!(settled_tree(pc.dir.path()).await, names);
        for (n, name) in (0..).zip(&names) {
            let date = date(&pc.path(name));
            assert!(
                same_date(date, unix_ms(DATE + n * 86_400_000)),
                "{name}: {date:?}, batch: {batch}"
            );
        }
    }
}

#[tokio::test]
async fn dates_that_make_no_sense_are_not_used() {
    let now = SystemTime::now().duration_since(UNIX_EPOCH).unwrap();
    let now = i64::try_from(now.as_millis()).unwrap();
    let absurd = [
        None,
        Some(0),
        Some(-1),
        Some(i64::MIN),
        Some(i64::MAX),
        Some(315_532_799_999),
        Some(now + 25 * 60 * 60 * 1000),
    ];
    let mut pc = Pc::start(false, |_, _| {}).await;
    for (n, modified) in absurd.into_iter().enumerate() {
        let ids = [format!("a{n}"), format!("b{n}")];
        let files = ids.iter().map(|id| FileOffer {
            modified,
            ..offered(id, 10)
        });
        let mut raw = Raw::offer(&pc, files.collect(), FEATURES).await;
        raw.upload(&ids[0], &data(10, n)).await.unwrap();
        let status = raw.upload_batch(&ids[1], &data(10, n)).await.unwrap();
        assert_eq!(status, 204);
        pc.log().await;
        for id in &ids {
            let date = date(&pc.path(&format!("{id}.bin")));
            let age = SystemTime::now().duration_since(date).unwrap_or_default();
            assert!(age < WAIT, "{modified:?} gave {date:?}");
            assert!(date < SystemTime::now() + WAIT, "{modified:?}");
        }
    }
}

/// Part files are swept by their dates, so one that waits for its sender must not look old.
#[tokio::test]
async fn a_part_that_waits_has_no_old_date() {
    let pc = Pc::start(false, |_, _| {}).await;
    let file = FileOffer {
        modified: Some(DATE),
        ..offered("a", 10)
    };
    let mut raw = Raw::offer(&pc, vec![file], FEATURES).await;
    let src = tempfile::NamedTempFile::new().unwrap();
    std::fs::write(src.path(), data(10, 0)).unwrap();
    let (session, token) = (raw.offer.session.clone(), raw.offer.tokens["a"].clone());
    let sha256 = raw
        .conn
        .upload(&session, "a", &token, src.path(), 10, Arc::new(|_| {}))
        .await
        .unwrap();
    let part = pc.path("a.bin.way2go-part");
    assert!(date(&part).elapsed().unwrap_or_default() < WAIT);
    raw.conn.complete(&session, "a", sha256).await.unwrap();
    assert!(same_date(date(&pc.path("a.bin")), unix_ms(DATE)));
}

/// Windows: a program from someone the user has not verified is checked before it runs.
#[cfg(windows)]
#[tokio::test]
async fn only_files_from_strangers_get_the_mark_of_the_web() {
    for trusted in [true, false] {
        let mut pc = Pc::start(trusted, |_, _| {}).await;
        let (src, _) = trip(&[
            ("small.exe", &data(3000, 1)),
            ("large.exe", &data(LARGE, 2)),
        ]);
        for name in tree(src.path()) {
            set_date(&src.path().join(name), unix_ms(DATE));
        }
        let files = collect_files(&[src.path().join("Trip")]).unwrap();
        let sent = Phone::new()
            .send(pc.addr(), pc.fingerprint, files, |_| {})
            .await;
        sent.result.unwrap();
        pc.log().await;
        for name in ["Trip/small.exe", "Trip/large.exe"] {
            let mark = std::fs::read_to_string(pc.path(&format!("{name}:Zone.Identifier"))).ok();
            let expected = "[ZoneTransfer]\r\nZoneId=3\r\n";
            assert_eq!(mark.as_deref(), (!trusted).then_some(expected), "{name}");
            assert!(same_date(date(&pc.path(name)), unix_ms(DATE)), "{name}");
        }
    }
}

// ---------------------------------------------------------------------------------------------
// The same file again, after it has arrived
// ---------------------------------------------------------------------------------------------

/// From a stranger, and from a trusted device that has to send it anyway.
#[tokio::test]
async fn the_same_file_again_makes_no_second_copy() {
    for trusted in [true, false] {
        for batch in [true, false] {
            let mut pc = Pc::start(trusted, |c, _| c.skip = !trusted).await;
            let contents = [data(3000, 1), Vec::new(), data(LARGE, 2)];
            let names = ["small", "empty", "large"];
            for (name, data) in names.iter().zip(&contents) {
                pc.put(&format!("Trip/{name}"), data);
                set_date(&pc.path(&format!("Trip/{name}")), unix_ms(DATE));
            }
            let before = tree(pc.dir.path());
            let (_src, files) = trip(&[
                (names[0], &contents[0]),
                (names[1], &contents[1]),
                (names[2], &contents[2]),
            ]);
            let sent = Phone::new()
                .send(pc.addr(), pc.fingerprint, files, |o| o.batch = batch)
                .await;
            sent.result.unwrap();
            assert_eq!(sent.files.len(), 3);
            assert!(
                sent.files.values().all(|there| !there),
                "a sender that sent a file must not learn that it was there"
            );
            let log = pc.log().await;
            assert_eq!(log.saved.len(), 3);
            assert!(log.saved.values().all(|there| *there), "{log:?}");
            assert_eq!(settled_tree(pc.dir.path()).await, before);
            for name in names {
                let date = date(&pc.path(&format!("Trip/{name}")));
                assert!(same_date(date, unix_ms(DATE)), "{name} was touched");
            }
        }
    }
}

#[tokio::test]
async fn the_same_name_with_other_content_is_still_numbered() {
    for size in [3000, LARGE] {
        let mut pc = Pc::start(false, |_, _| {}).await;
        pc.put("Trip/a.bin", &data(size, 1));
        let (_src, files) = trip(&[("a.bin", &data(size, 2))]);
        // The second time it finds the numbered copy of the first.
        for there in [false, true] {
            let sent = Phone::new()
                .send(pc.addr(), pc.fingerprint, files.clone(), |_| {})
                .await;
            sent.result.unwrap();
            let log = pc.log().await;
            assert_eq!(log.saved["Trip/a (1).bin"], there, "{log:?}");
            let expected = ["Trip/a (1).bin", "Trip/a.bin"];
            assert_eq!(settled_tree(pc.dir.path()).await, expected);
            let read = |name| std::fs::read(pc.path(name)).unwrap();
            assert_eq!(read("Trip/a.bin"), data(size, 1));
            assert_eq!(read("Trip/a (1).bin"), data(size, 2));
        }
    }
}

#[cfg(unix)]
#[tokio::test]
async fn a_link_to_the_same_content_does_not_count() {
    for trusted in [true, false] {
        let mut pc = Pc::start(trusted, |_, _| {}).await;
        let outside = tempfile::tempdir().unwrap();
        for (id, size) in [("a", 3000), ("b", LARGE)] {
            let target = outside.path().join(id);
            write(&target, &data(size, 1));
            std::os::unix::fs::symlink(&target, pc.path(&format!("{id}.bin"))).unwrap();
        }
        let files = vec![offered("a", 3000), offered("b", LARGE)];
        let mut raw = Raw::offer(&pc, files, FEATURES).await;
        assert_eq!(raw.offer.have, Vec::<String>::new());
        let hashes = [("a", sha(&data(3000, 1))), ("b", sha(&data(LARGE, 1)))];
        assert_eq!(raw.same(&hashes).await.unwrap(), Vec::<String>::new());
        raw.upload_batch("a", &data(3000, 1)).await.unwrap();
        raw.upload("b", &data(LARGE, 1)).await.unwrap();
        let log = pc.log().await;
        assert!(log.saved.values().all(|there| !there), "{log:?}");
        let expected = ["a (1).bin", "a.bin", "b (1).bin", "b.bin"];
        assert_eq!(settled_tree(pc.dir.path()).await, expected);
        for name in ["a (1).bin", "b (1).bin"] {
            assert!(pc.path(name).symlink_metadata().unwrap().is_file());
        }
    }
}

/// Nor is a file outside the save folder found through a link to its folder, or one in the folder
/// that the program itself runs from.
#[cfg(unix)]
#[tokio::test]
async fn nothing_is_looked_up_behind_a_linked_or_protected_folder() {
    let pc = Pc::start(true, |c, dir| c.protected_dirs = vec![dir.join("App")]).await;
    let outside = tempfile::tempdir().unwrap();
    write(&outside.path().join("a.bin"), &data(100, 1));
    std::os::unix::fs::symlink(outside.path(), pc.path("Link")).unwrap();
    pc.put("App/b.bin", &data(100, 1));
    pc.put("Real/c.bin", &data(100, 1));
    let within = |id: &str, folder: &str| FileOffer {
        path: Some(folder.to_owned()),
        ..offered(id, 100)
    };
    let files = vec![
        within("a", "Link/"),
        within("b", "App/"),
        within("c", "Real/"),
        within("d", "Missing/"),
    ];
    let mut raw = Raw::offer(&pc, files, FEATURES).await;
    assert_eq!(raw.offer.have, ["c"]);
    let hash = sha(&data(100, 1));
    let all = [("a", hash), ("b", hash), ("c", hash), ("d", hash)];
    assert_eq!(raw.same(&all).await.unwrap(), ["c"]);
    assert!(!pc.path("Missing").exists());
}

// ---------------------------------------------------------------------------------------------
// Not sending what is there
// ---------------------------------------------------------------------------------------------

#[tokio::test]
async fn a_trusted_sender_sends_only_what_is_missing() {
    for batch in [true, false] {
        let mut pc = Pc::start(true, |_, _| {}).await;
        let (small, large) = (data(3000, 1), data(LARGE, 2));
        let (src, files) = trip(&[
            ("1 small", &small),
            ("2 empty", b""),
            ("3/large", &large),
            ("4 other small", &data(3000, 3)),
            ("5 other large", &data(LARGE, 4)),
            ("6 new", &data(500, 5)),
            ("7 longer", &data(501, 6)),
        ]);
        pc.put("Trip/1 small", &small);
        pc.put("Trip/2 empty", b"");
        // Under a number, behind another file of that name.
        pc.put("Trip/3/large", &data(LARGE, 9));
        pc.put("Trip/3/large (1)", &large);
        pc.put("Trip/4 other small", &data(3000, 9));
        pc.put("Trip/5 other large", &data(LARGE, 9));
        pc.put("Trip/7 longer", &data(500, 6));
        let ids: HashMap<&str, String> = files
            .iter()
            .zip(1..)
            .map(|(f, id)| (f.name.as_str(), id.to_string()))
            .collect();

        let sent = Phone::new()
            .send(pc.addr(), pc.fingerprint, files.clone(), |o| {
                o.batch = batch;
            })
            .await;
        sent.result.unwrap();
        assert_eq!(sent.files.len(), 7);
        let log = pc.log().await;
        assert!(log.finished);
        for (name, there) in [
            ("1 small", true),
            ("2 empty", true),
            ("large", true),
            ("4 other small", false),
            ("5 other large", false),
            ("6 new", false),
            ("7 longer", false),
        ] {
            let id = &ids[name];
            assert_eq!(sent.files[id], there, "{name}");
            // Bytes that never travelled must not count as speed.
            assert_eq!(sent.progress.contains(id), !there, "{name}");
            assert_eq!(log.progress.contains_key(id), !there, "{name}");
        }
        for (path, there) in [
            ("Trip/1 small", true),
            ("Trip/2 empty", true),
            ("Trip/3/large (1)", true),
            ("Trip/4 other small (1)", false),
            ("Trip/5 other large (1)", false),
            ("Trip/6 new", false),
            ("Trip/7 longer (1)", false),
        ] {
            assert_eq!(log.saved.get(path), Some(&there), "{path}: {log:?}");
        }
        assert_eq!(tree(pc.dir.path()).len(), 7 + 4);
        drop(src);
    }
}

/// A folder that is there completely, in several requests, and without resume.
#[tokio::test]
async fn a_whole_folder_that_is_there_costs_no_upload() {
    for resume in [true, false] {
        let mut pc = Pc::start(true, |c, _| c.resume = resume).await;
        let contents: Vec<_> = (0..300)
            .map(|i| (format!("{i:03}"), data(i * 10, i)))
            .collect();
        let files: Vec<_> = contents
            .iter()
            .map(|(n, d)| (n.as_str(), d.as_slice()))
            .collect();
        let (_src, files) = trip(&files);
        for (name, data) in &contents {
            pc.put(&format!("Trip/{name}"), data);
        }
        let sent = Phone::new()
            .send(pc.addr(), pc.fingerprint, files, |_| {})
            .await;
        sent.result.unwrap();
        assert_eq!(sent.files.len(), 300);
        assert!(sent.files.values().all(|there| *there));
        assert!(sent.progress.is_empty() && sent.reconnects == 0);
        assert_eq!(pc.log().await.saved.len(), 300);
        assert_eq!(tree(pc.dir.path()).len(), 300);
    }
}

/// The way 0.5.0 and older send and receive, on either end.
#[tokio::test]
async fn either_side_may_not_know_this() {
    for (sender, receiver) in [(true, false), (false, true), (false, false)] {
        let mut pc = Pc::start(true, |c, _| c.skip = receiver).await;
        let (_src, files) = trip(&[("a", &data(3000, 1)), ("b", &data(LARGE, 2))]);
        pc.put("Trip/a", &data(3000, 1));
        let sent = Phone::new()
            .send(pc.addr(), pc.fingerprint, files, |o| o.skip = sender)
            .await;
        sent.result.unwrap();
        assert_eq!(sent.files.len(), 2);
        assert!(sent.files.values().all(|there| !there));
        assert_eq!(sent.progress.first().map(String::as_str), Some("1"));
        assert!(pc.log().await.saved["Trip/a"]);
        assert_eq!(tree(pc.dir.path()), ["Trip/a", "Trip/b"]);
    }

    // On the wire there is no trace of it for a sender that does not know it.
    let mut pc = Pc::start(true, |_, _| {}).await;
    pc.put("a.bin", &data(10, 0));
    let mut raw = Raw::offer(&pc, vec![offered("a", 10)], &["resume", "batch"]).await;
    let json = serde_json::to_string(&raw.offer).unwrap();
    assert!(!json.contains("have") && !json.contains("skip"), "{json}");
    let result = raw.same(&[("a", sha(&data(10, 0)))]).await;
    assert!(is_status(&result, "404"), "{result:?}");
    raw.upload("a", &data(10, 0)).await.unwrap();
    assert!(pc.log().await.saved["a.bin"]);
    // And an older one gets by without the new fields.
    let old = r#"{"session":"s","tokens":{}}"#;
    let old: OfferResponse = serde_json::from_str(old).unwrap();
    assert_eq!(old.have, Vec::<String>::new());
    let json = serde_json::to_string(&offered("a", 1)).unwrap();
    assert!(!json.contains("modified"), "{json}");
}

/// A stranger gets, word for word, what a trusted sender gets from a device without the files, and
/// asking about them does not help.
#[tokio::test]
async fn a_stranger_learns_nothing() {
    let mut answers = Vec::new();
    for (trusted, there) in [(false, true), (true, false)] {
        let mut pc = Pc::start(trusted, |_, _| {}).await;
        if there {
            pc.put("a.bin", &data(3000, 1));
            pc.put("b.bin", &data(LARGE, 2));
        }
        let files = vec![offered("a", 3000), offered("b", LARGE)];
        let mut raw = Raw::offer(&pc, files, FEATURES).await;
        let hashes = [("a", sha(&data(3000, 1))), ("b", sha(&data(LARGE, 2)))];
        let same = raw.same(&hashes).await.unwrap();
        let status = raw.upload_batch("a", &data(3000, 1)).await.unwrap();
        raw.upload("b", &data(LARGE, 2)).await.unwrap();
        let mut offer = raw.offer.clone();
        offer.session.clear();
        offer.tokens.clear();
        answers.push((serde_json::to_string(&offer).unwrap(), same, status));
        let log = pc.log().await;
        assert!(log.saved.values().all(|t| *t == there), "{log:?}");
    }
    assert_eq!(answers[0], answers[1]);
}

// ---------------------------------------------------------------------------------------------
// Senders that ask in odd ways
// ---------------------------------------------------------------------------------------------

/// Each file is read for the network at most once, whatever the sender claims about it.
#[tokio::test]
async fn a_wrong_hash_can_be_tried_once() {
    let mut pc = Pc::start(true, |_, _| {}).await;
    pc.put("a.bin", &data(3000, 1));
    let mut raw = Raw::offer(&pc, vec![offered("a", 3000)], FEATURES).await;
    assert_eq!(raw.offer.have, ["a"]);
    let right = sha(&data(3000, 1));
    for hash in [[0; 32], right, right] {
        assert_eq!(
            raw.same(&[("a", hash)]).await.unwrap(),
            Vec::<String>::new()
        );
    }
    // It can still be sent as usual.
    raw.upload("a", &data(3000, 1)).await.unwrap();
    assert!(pc.log().await.saved["a.bin"]);
    assert_eq!(tree(pc.dir.path()), ["a.bin"]);
}

/// The file may be gone or different by the time the sender has read its own.
#[tokio::test]
async fn a_file_that_went_away_meanwhile_is_wanted() {
    let mut pc = Pc::start(true, |_, _| {}).await;
    pc.put("a.bin", &data(3000, 1));
    pc.put("b.bin", &data(3000, 1));
    let files = vec![offered("a", 3000), offered("b", 3000)];
    let mut raw = Raw::offer(&pc, files, FEATURES).await;
    assert_eq!(raw.offer.have.len(), 2);
    std::fs::remove_file(pc.path("a.bin")).unwrap();
    pc.put("b.bin", b"changed");
    let hash = sha(&data(3000, 1));
    let same = raw.same(&[("a", hash), ("b", hash)]).await.unwrap();
    assert_eq!(same, Vec::<String>::new());
    for id in ["a", "b"] {
        raw.upload(id, &data(3000, 1)).await.unwrap();
    }
    assert_eq!(pc.log().await.saved.len(), 2);
    assert_eq!(tree(pc.dir.path()), ["a.bin", "b (1).bin", "b.bin"]);
}

/// Sends raw bytes as the body of a `same` request and returns the status line.
async fn post(raw: &Raw, pc: &Pc, body: &[u8]) -> String {
    let tcp = TcpStream::connect(pc.addr()).await.unwrap();
    let mut tls = TlsConnector::from(tls::client_config().unwrap())
        .connect(tls::server_name(), tcp)
        .await
        .unwrap();
    authenticate_client(&mut tls, &raw.identity, None)
        .await
        .unwrap();
    let head = format!(
        "POST /api/v1/transfers/{}/same HTTP/1.1\r\nhost: x\r\ncontent-length: {}\r\n\r\n",
        raw.offer.session,
        body.len()
    );
    tls.write_all(head.as_bytes()).await.unwrap();
    let _ = tls.write_all(body).await;
    let _ = tls.flush().await;
    let mut answer = vec![0; 1000];
    let n = timeout(WAIT, tls.read(&mut answer)).await.unwrap().unwrap();
    let answer = String::from_utf8_lossy(&answer[..n]).into_owned();
    answer.lines().next().unwrap_or_default().to_owned()
}

#[tokio::test]
async fn malformed_and_oversized_requests_do_no_harm() {
    let mut pc = Pc::start(true, |_, _| {}).await;
    pc.put("a.bin", &data(3000, 1));
    let mut files: Vec<_> = (0..200).map(|i| offered(&format!("n{i}"), 5)).collect();
    files.push(offered("a", 3000));
    let mut raw = Raw::offer(&pc, files, FEATURES).await;
    let right = ("a", sha(&data(3000, 1)));

    let hex = "00".repeat(32);
    for body in [
        String::new(),
        "{}".into(),
        "[]".into(),
        "null".into(),
        r#"{"files":{}}"#.into(),
        r#"{"files":[{"id":"a"}]}"#.into(),
        r#"{"files":[{"id":"a","sha256":""}]}"#.into(),
        format!(r#"{{"files":[{{"id":"a","sha256":"{}"}}]}}"#, &hex[2..]),
        format!(r#"{{"files":[{{"id":"a","sha256":"{hex}00"}}]}}"#),
        format!(r#"{{"files":[{{"id":7,"sha256":"{hex}"}}]}}"#),
        format!(r#"{{"files":[{{"id":"a","sha256":"{hex}"}}"#),
        r#"{"files":[]}"#.into(),
    ] {
        let status = post(&raw, &pc, body.as_bytes()).await;
        assert!(status.contains("400"), "{body}: {status}");
    }
    let status = post(&raw, &pc, &vec![b' '; (32 << 10) + 1]).await;
    assert!(status.contains("413"), "{status}");

    // Too many, the same one twice, and one that was never offered.
    let ids: Vec<_> = (0..129).map(|i| format!("n{i}")).collect();
    let many: Vec<_> = ids.iter().map(|id| (id.as_str(), [0; 32])).collect();
    let result = raw.same(&many).await;
    assert!(is_status(&result, "400"), "{result:?}");
    let result = raw.same(&[right, right]).await;
    assert!(is_status(&result, "400"), "{result:?}");
    let result = raw.same(&[right, ("nope", [0; 32])]).await;
    assert!(is_status(&result, "404"), "{result:?}");
    // The most that is allowed, with ids of full length, fits.
    let largest = SameRequest {
        files: vec![
            SameFile {
                id: "x".repeat(64),
                sha256: [0xff; 32],
            };
            128
        ],
    };
    assert!(serde_json::to_vec(&largest).unwrap().len() <= 32 << 10);

    // Another device, even with the right session, and a session that never was.
    let thief = Identity::generate().unwrap();
    let mut other = connect(&thief, pc.addr(), None).await.unwrap();
    let ask = || {
        vec![SameFile {
            id: "a".into(),
            sha256: right.1,
        }]
    };
    let result = other.same(&raw.offer.session, ask()).await;
    assert!(matches!(result, Err(Error::Declined)), "{result:?}");
    let result = raw.conn.same("0000", ask()).await;
    assert!(matches!(result, Err(Error::Cancelled)), "{result:?}");

    // None of it used up the one time that the file may be asked about.
    assert_eq!(raw.same(&many[..128]).await.unwrap(), Vec::<String>::new());
    assert_eq!(raw.same(&[right]).await.unwrap(), ["a"]);
    let received = pc.events.recv().await;
    assert!(
        matches!(
            &received,
            Some(ReceiverEvent::FileReceived {
                already_there: true,
                ..
            })
        ),
        "{received:?}"
    );
}

/// The answer was lost: asking again gets the same one, also once the transfer is over.
#[tokio::test]
async fn asking_again_gets_the_same_answer() {
    let mut pc = Pc::start(true, |_, _| {}).await;
    pc.put("a.bin", &data(3000, 1));
    pc.put("b.bin", &data(3000, 2));
    pc.put("c.bin", &data(3000, 3));
    let files = vec![offered("a", 3000), offered("b", 3000), offered("c", 3000)];
    let mut raw = Raw::offer(&pc, files, FEATURES).await;
    let (a, b) = (sha(&data(3000, 1)), sha(&data(3000, 2)));
    let c = sha(&data(3000, 3));
    for _ in 0..3 {
        // `c` turns out to be different.
        let same = raw.same(&[("a", a), ("c", [1; 32])]).await.unwrap();
        assert_eq!(same, ["a"]);
    }
    // One that is there cannot be sent as well, nor with another hash.
    assert_eq!(raw.upload_batch("a", &data(3000, 1)).await.unwrap(), 204);
    assert_eq!(raw.upload_batch("a", &data(3000, 7)).await.unwrap(), 409);
    raw.upload("c", &data(3000, 3)).await.unwrap();
    assert_eq!(raw.same(&[("b", b)]).await.unwrap(), ["b"]);
    let log = pc.log().await;
    assert_eq!(log.saved.len(), 3);
    assert!(log.saved.values().all(|there| *there), "{log:?}");
    // The session has ended.
    let all = [("a", a), ("b", b), ("c", c)];
    assert_eq!(raw.same(&all).await.unwrap(), ["a", "b", "c"]);
    let result = raw.same(&[("a", [0; 32]), ("b", b), ("c", c)]).await;
    assert_eq!(result.unwrap(), ["b", "c"]);
    assert_eq!(tree(pc.dir.path()), ["a.bin", "b.bin", "c.bin"]);
}

/// Takes seconds to read. No room on the disk is used where files can have holes.
const HUGE: u64 = 4 << 30;

fn huge_file(path: &Path) {
    File::create(path).unwrap().set_len(HUGE).unwrap();
}

fn huge_offer(id: &str) -> FileOffer {
    FileOffer {
        size: HUGE,
        ..offered(id, 0)
    }
}

/// Asks about the huge file on a task of its own.
async fn ask_about_huge(
    raw: &Raw,
    pc: &Pc,
) -> tokio::task::JoinHandle<(Result<Vec<String>>, Connection)> {
    let mut conn = connect(&raw.identity, pc.addr(), None).await.unwrap();
    let session = raw.offer.session.clone();
    let asking = tokio::spawn(async move {
        let ask = SameFile {
            id: "a".into(),
            sha256: [1; 32],
        };
        (conn.same(&session, vec![ask]).await, conn)
    });
    tokio::time::sleep(Duration::from_millis(300)).await;
    assert!(!asking.is_finished(), "not huge enough");
    asking
}

#[tokio::test]
async fn cancelling_stops_the_reading() {
    for by_sender in [true, false] {
        let mut pc = Pc::start(true, |_, _| {}).await;
        huge_file(&pc.path("a.bin"));
        let mut raw = Raw::offer(&pc, vec![huge_offer("a")], FEATURES).await;
        let asking = ask_about_huge(&raw, &pc).await;
        let started = Instant::now();
        if by_sender {
            raw.conn.cancel(&raw.offer.session).await.unwrap();
        } else {
            assert!(pc.receiver.cancel(&raw.offer.session));
        }
        let (result, _) = timeout(WAIT, asking).await.unwrap().unwrap();
        assert!(matches!(result, Err(Error::Cancelled)), "{result:?}");
        assert!(started.elapsed() < Duration::from_secs(2));
        let log = pc.log().await;
        assert!(!log.finished && log.saved.is_empty(), "{log:?}");
        assert_eq!(tree(pc.dir.path()), ["a.bin"]);
    }
}

/// The user of the sending device cancels while that one reads its own file.
#[tokio::test]
async fn cancelling_stops_the_senders_reading_too() {
    let mut pc = Pc::start(true, |_, _| {}).await;
    huge_file(&pc.path("a.bin"));
    let src = tempfile::tempdir().unwrap();
    huge_file(&src.path().join("a.bin"));
    let files = collect_files(&[src.path().join("a.bin")]).unwrap();
    let cancel = CancellationToken::new();
    let stop = cancel.clone();
    tokio::spawn(async move {
        tokio::time::sleep(Duration::from_millis(500)).await;
        stop.cancel();
    });
    let started = Instant::now();
    let sent = Phone::new()
        .send_until(pc.addr(), pc.fingerprint, files, |_| {}, cancel)
        .await;
    assert!(matches!(sent.result, Err(Error::Cancelled)));
    assert!(started.elapsed() < Duration::from_secs(4));
    assert!(sent.files.is_empty());
    assert!(!pc.log().await.finished);
}

/// The sending app dies while this device reads: it may start over, and the reading stops then.
#[tokio::test]
async fn a_sender_that_died_meanwhile_may_start_over() {
    let mut pc = Pc::start(true, |_, _| {}).await;
    huge_file(&pc.path("a.bin"));
    let raw = Raw::offer(&pc, vec![huge_offer("a")], FEATURES).await;
    let asking = ask_about_huge(&raw, &pc).await;
    // Another request waits for the first instead of reading the file as well.
    let second = ask_about_huge(&raw, &pc).await;
    second.abort();
    asking.abort();
    tokio::time::sleep(Duration::from_millis(300)).await;
    let identity = raw.identity.clone();
    let mut again = Raw::offer_as(identity, &pc, vec![offered("b", 5)], FEATURES).await;
    let log = pc.log().await;
    assert!(!log.finished && log.saved.is_empty(), "{log:?}");
    again.upload("b", &data(5, 1)).await.unwrap();
    assert!(pc.log().await.finished);
}

/// The sender dies while it reads its own files, before it has asked anything: the same device may
/// start over at once, and others still find this one busy.
#[tokio::test]
async fn a_sender_that_died_before_asking_may_start_over() {
    let mut pc = Pc::start(true, |_, _| {}).await;
    pc.put("a.bin", &data(3000, 1));
    let raw = Raw::offer(&pc, vec![offered("a", 3000)], FEATURES).await;
    assert_eq!(raw.offer.have, ["a"]);
    let identity = raw.identity.clone();
    let again = OfferRequest {
        sender: DeviceInfo::new("Raw", DeviceType::Desktop),
        files: vec![offered("b", 5)],
        text: None,
        pin: None,
        features: FEATURES.iter().map(|&f| f.to_owned()).collect(),
    };
    // Not while it still has a connection.
    let mut second = connect(&identity, pc.addr(), None).await.unwrap();
    let refused = second.offer(&again).await;
    assert!(matches!(refused, Err(Error::Busy)), "{refused:?}");
    drop((raw, second));
    tokio::time::sleep(Duration::from_millis(300)).await;

    let stranger = Identity::generate().unwrap();
    let mut other = connect(&stranger, pc.addr(), None).await.unwrap();
    let refused = other.offer(&again).await;
    assert!(matches!(refused, Err(Error::Busy)), "{refused:?}");

    let mut raw = Raw::offer_as(identity, &pc, vec![offered("b", 5)], FEATURES).await;
    assert!(!pc.log().await.finished);
    raw.upload("b", &data(5, 1)).await.unwrap();
    assert!(pc.log().await.finished);
}

/// A sender that reads for longer than the receiver waits asks about its file meanwhile, and that
/// keeps the transfer. Only asking who this is does not.
#[tokio::test]
async fn asking_about_a_file_keeps_the_transfer_and_info_does_not() {
    let limit = Duration::from_secs(2);
    let mut pc = Pc::start(true, |c, _| c.resume_window = limit).await;
    pc.put("a.bin", &data(3000, 1));
    let mut raw = Raw::offer(&pc, vec![offered("a", 3000)], FEATURES).await;
    let (session, token) = (raw.offer.session.clone(), raw.offer.tokens["a"].clone());
    for _ in 0..8 {
        tokio::time::sleep(limit / 4).await;
        let status = raw.conn.upload_status(&session, "a", &token).await;
        assert_eq!(status.unwrap().bytes, 0);
    }
    for _ in 0..6 {
        tokio::time::sleep(limit / 4).await;
        raw.conn.info().await.unwrap();
    }
    let log = pc.log().await;
    assert!(!log.finished && log.saved.is_empty(), "{log:?}");
    let result = raw.conn.upload_status(&session, "a", &token).await;
    assert!(result.is_err(), "{result:?}");
}

/// The same with the real sender, which takes 11 seconds to read its file.
#[cfg(unix)]
#[tokio::test]
async fn a_slow_reader_keeps_its_transfer() {
    use std::io::Write;

    const PIECE: usize = 16 << 20;
    let mut pc = Pc::start(true, |c, _| c.resume_window = Duration::from_secs(8)).await;
    let size = 3 * PIECE as u64;
    let there = File::create(pc.path("a.bin")).unwrap();
    there.set_len(size).unwrap();
    let src = tempfile::tempdir().unwrap();
    let source = src.path().join("a.bin");
    let made = std::process::Command::new("mkfifo").arg(&source).status();
    assert!(made.unwrap().success());
    let file = OutgoingFile {
        source: source.clone(),
        name: "a.bin".into(),
        folder: None,
        size,
        modified: None,
    };
    std::thread::spawn(move || {
        let mut pipe = File::options().write(true).open(source).unwrap();
        for piece in 0..3 {
            if piece > 0 {
                std::thread::sleep(Duration::from_millis(5500));
            }
            // It may have given up, which the test finds out by itself.
            let _ = pipe.write_all(&vec![0; PIECE]);
        }
    });
    let sent = Phone::new()
        .send(pc.addr(), pc.fingerprint, vec![file], |_| {})
        .await;
    sent.result.unwrap();
    assert_eq!((sent.files["1"], sent.reconnects), (true, 0));
    assert!(pc.log().await.finished);
}

/// Two files of one offer with the same content stay two files, whichever comes first, also when
/// one is offered under the name that the other gets because its own is taken.
#[tokio::test]
async fn files_of_one_offer_never_become_one() {
    let content = data(3000, 1);
    let numbered = |id: &str, name: &str| FileOffer {
        name: name.to_owned(),
        ..offered(id, 3000)
    };
    let files = || vec![numbered("a", "a.bin"), numbered("b", "a (1).bin")];
    let first_a = ["a (1) (1).bin", "a (1).bin", "a.bin"];
    let first_b = ["a (1).bin", "a (2).bin", "a.bin"];
    for (trusted, batch) in [(true, true), (true, false), (false, true), (false, false)] {
        for (order, expected) in [(["a", "b"], first_a), (["b", "a"], first_b)] {
            let mut pc = Pc::start(trusted, |_, _| {}).await;
            pc.put("a.bin", &data(3000, 2));
            let mut raw = Raw::offer(&pc, files(), FEATURES).await;
            for id in order {
                if batch {
                    let status = raw.upload_batch(id, &content).await;
                    assert_eq!(status.unwrap(), 204);
                } else {
                    raw.upload(id, &content).await.unwrap();
                }
            }
            let log = pc.log().await;
            assert_eq!(log.saved.len(), 2, "{log:?}");
            assert!(log.saved.values().all(|there| !there), "{log:?}");
            assert_eq!(settled_tree(pc.dir.path()).await, expected);
        }
    }

    // Nor does a file that is there count for both.
    let mut pc = Pc::start(true, |_, _| {}).await;
    pc.put("a.bin", &data(3000, 2));
    pc.put("a (1).bin", &content);
    let mut raw = Raw::offer(&pc, files(), FEATURES).await;
    let hash = sha(&content);
    let same = raw.same(&[("a", hash), ("b", hash)]).await.unwrap();
    assert_eq!(same, ["b"]);
    raw.upload("a", &content).await.unwrap();
    assert!(pc.log().await.finished);
    assert_eq!(tree(pc.dir.path()), first_b);
}

// ---------------------------------------------------------------------------------------------
// Bad connections
// ---------------------------------------------------------------------------------------------

/// A relay to `target` that counts the bytes to it, and once cuts the connection when they reach
/// `cut_at`: before passing them on, or instead of passing back the answer to them.
async fn relay(target: SocketAddr, cut_at: u64, lose_answer: bool) -> (SocketAddr, Arc<AtomicU64>) {
    let listener = TcpListener::bind((Ipv4Addr::LOCALHOST, 0)).await.unwrap();
    let addr = listener.local_addr().unwrap();
    let count = Arc::new(AtomicU64::new(0));
    let counter = count.clone();
    let armed = Arc::new(AtomicBool::new(true));
    tokio::spawn(async move {
        while let Ok((client, _)) = listener.accept().await {
            let server = TcpStream::connect(target).await.unwrap();
            let (up, up_too, armed) = (counter.clone(), counter.clone(), armed.clone());
            let armed_too = armed.clone();
            tokio::spawn(async move {
                let (mut client_rx, mut client_tx) = client.into_split();
                let (mut server_rx, mut server_tx) = server.into_split();
                let forth = async move {
                    let mut buf = vec![0u8; 4 << 10];
                    while let Ok(n @ 1..) = client_rx.read(&mut buf).await {
                        let total = up.fetch_add(n as u64, Ordering::SeqCst) + n as u64;
                        if !lose_answer && total >= cut_at && armed.swap(false, Ordering::SeqCst) {
                            return;
                        }
                        if server_tx.write_all(&buf[..n]).await.is_err() {
                            return;
                        }
                    }
                };
                let back = async move {
                    let mut buf = vec![0u8; 16 << 10];
                    while let Ok(n @ 1..) = server_rx.read(&mut buf).await {
                        if lose_answer
                            && up_too.load(Ordering::SeqCst) >= cut_at
                            && armed_too.swap(false, Ordering::SeqCst)
                        {
                            return;
                        }
                        if client_tx.write_all(&buf[..n]).await.is_err() {
                            return;
                        }
                    }
                };
                tokio::select! {
                    () = forth => {}
                    () = back => {}
                }
            });
        }
    });
    (addr, count)
}

#[tokio::test]
async fn a_connection_that_drops_while_asking_costs_nothing() {
    let contents: Vec<_> = (0..100)
        .map(|i| (format!("{i:03}"), data(5000, i)))
        .collect();
    let files: Vec<_> = contents
        .iter()
        .map(|(n, d)| (n.as_str(), d.as_slice()))
        .collect();
    let (_src, files) = trip(&files);
    // The first time only to see how much goes to the receiver: the question is the last of it.
    let mut whole = u64::MAX;
    for (before_end, lose_answer) in [(0, false), (200, true), (5000, false)] {
        let mut pc = Pc::start(true, |_, _| {}).await;
        for (name, data) in &contents {
            pc.put(&format!("Trip/{name}"), data);
        }
        let first = whole == u64::MAX;
        let (addr, count) = relay(pc.addr(), whole - before_end, lose_answer).await;
        let sent = Phone::new()
            .send(addr, pc.fingerprint, files.clone(), |_| {})
            .await;
        sent.result.unwrap();
        assert_eq!(sent.reconnects, usize::from(!first));
        assert_eq!(sent.files.len(), 100);
        assert!(sent.files.values().all(|there| *there));
        assert_eq!(sent.progress, Vec::<String>::new());
        assert_eq!(pc.log().await.saved.len(), 100);
        assert_eq!(tree(pc.dir.path()).len(), 100);
        if first {
            whole = count.load(Ordering::SeqCst);
        }
    }
}

/// The app shows the first file as reconnecting. If that file is not there after all it goes back in
/// the queue, and the app must not show this until its turn comes.
#[tokio::test]
async fn a_file_is_not_left_reconnecting_when_it_turns_out_to_be_missing() {
    let named: Vec<_> = (0..100)
        .map(|i| (format!("{i:03}"), data(5000, i)))
        .collect();
    let files: Vec<_> = named
        .iter()
        .map(|(n, d)| (n.as_str(), d.as_slice()))
        .collect();
    let (_src, files) = trip(&files);
    // The first time only to see how much goes to the receiver up to the end of the question.
    let mut asked = u64::MAX;
    for there in [true, false] {
        let mut pc = Pc::start(true, |_, _| {}).await;
        for (i, (name, content)) in named.iter().enumerate() {
            let other = data(5000, i + 1);
            pc.put(
                &format!("Trip/{name}"),
                if there { content } else { &other },
            );
        }
        let (addr, count) = relay(pc.addr(), asked - 2000, false).await;
        let sent = Phone::new()
            .send(addr, pc.fingerprint, files.clone(), |_| {})
            .await;
        sent.result.unwrap();
        assert!(pc.log().await.finished);
        if there {
            assert_eq!(sent.reconnects, 0);
            asked = count.load(Ordering::SeqCst);
        } else {
            assert_eq!(sent.reconnects, 1);
            assert_eq!(sent.resumed.len(), 1);
            assert_eq!(sent.resumed[0].1, 0, "{:?}", sent.resumed);
        }
    }
}

/// One transfer with everything: files that are there, a batch, and a large file whose connection
/// drops.
#[tokio::test]
async fn it_goes_together_with_batches_and_resume() {
    let mut pc = Pc::start(true, |_, _| {}).await;
    let (there, huge) = (data(LARGE, 1), data(6 << 20, 2));
    let small: Vec<_> = (0..50).map(|i| (format!("s{i}"), data(900, i))).collect();
    let mut files: Vec<(&str, &[u8])> = vec![("a there", &there), ("b huge", &huge)];
    files.extend(small.iter().map(|(n, d)| (n.as_str(), d.as_slice())));
    let (src, files) = trip(&files);
    pc.put("Trip/a there", &there);
    for (name, data) in small.iter().take(20) {
        pc.put(&format!("Trip/{name}"), data);
    }
    let (addr, _) = relay(pc.addr(), 3 << 20, false).await;
    let sent = Phone::new().send(addr, pc.fingerprint, files, |_| {}).await;
    sent.result.unwrap();
    assert!(sent.reconnects >= 1);
    assert_eq!(sent.files.len(), 52);
    assert_eq!(sent.files.values().filter(|there| **there).count(), 21);
    let log = pc.log().await;
    assert!(log.finished && log.interrupted >= 1);
    assert_eq!(log.saved.values().filter(|there| **there).count(), 21);
    let names = tree(src.path());
    assert_eq!(tree(pc.dir.path()), names);
    for name in names {
        let read = |root: &Path| std::fs::read(root.join(&name)).unwrap();
        assert!(read(src.path()) == read(pc.dir.path()), "{name}");
    }
}

// ---------------------------------------------------------------------------------------------
// Receivers that lie
// ---------------------------------------------------------------------------------------------

/// How a dishonest receiver answers the question about the files.
#[derive(Clone, Copy, Debug)]
enum Lie {
    /// It has none of them after all.
    None,
    /// It has files that nobody asked about.
    Others,
    /// It never heard of the question.
    Unknown,
    /// Something that is not an answer.
    Garbage,
}

/// A receiver that says it may have every file and then takes whatever comes. Returns how often it
/// was asked, and the files that were uploaded.
async fn dishonest_device(
    lie: Lie,
) -> (
    SocketAddr,
    Fingerprint,
    Arc<AtomicUsize>,
    Arc<Mutex<Vec<String>>>,
) {
    let identity = Arc::new(Identity::generate().unwrap());
    let fingerprint = identity.fingerprint();
    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    let certificate = SessionCertificate::generate().unwrap();
    let acceptor = TlsAcceptor::from(tls::server_config(&certificate).unwrap());
    let asked = Arc::new(AtomicUsize::new(0));
    let uploads = Arc::new(Mutex::new(Vec::new()));
    let (counter, uploaded) = (asked.clone(), uploads.clone());
    tokio::spawn(async move {
        while let Ok((tcp, _)) = listener.accept().await {
            let (acceptor, identity) = (acceptor.clone(), identity.clone());
            let (counter, uploaded) = (counter.clone(), uploaded.clone());
            tokio::spawn(async move {
                let mut tls = acceptor.accept(tcp).await.unwrap();
                authenticate_server(&mut tls, &identity, None)
                    .await
                    .unwrap();
                let service = service_fn(move |req: Request<Incoming>| {
                    let (counter, uploaded) = (counter.clone(), uploaded.clone());
                    async move {
                        let path = req.uri().path().to_owned();
                        let is_upload = req.method() == hyper::Method::PUT;
                        let body = req.into_body().collect().await.unwrap().to_bytes();
                        let (status, answer) = if path.ends_with("/transfers") {
                            let offer: OfferRequest = serde_json::from_slice(&body).unwrap();
                            let ids = offer.files.into_iter().map(|f| f.id);
                            let mut have: Vec<_> = ids.collect();
                            let tokens = have.iter().map(|id| (id.clone(), "t".into())).collect();
                            have.extend((0..1000).map(|n| format!("x{n}")));
                            let answer = OfferResponse {
                                session: "s".into(),
                                tokens,
                                features: vec!["skip".into()],
                                have,
                            };
                            (200, serde_json::to_string(&answer).unwrap())
                        } else if path.ends_with("/same") {
                            counter.fetch_add(1, Ordering::SeqCst);
                            match lie {
                                Lie::None => (200, r#"{"same":[]}"#.to_owned()),
                                Lie::Others => (200, r#"{"same":["x1","x2",""]}"#.to_owned()),
                                Lie::Unknown => (404, r#"{"error":"not found"}"#.to_owned()),
                                Lie::Garbage => (200, "{same".to_owned()),
                            }
                        } else {
                            if is_upload {
                                let id = path.rsplit('/').next().unwrap().to_owned();
                                uploaded.lock().unwrap().push(id);
                            }
                            (204, String::new())
                        };
                        let mut response = Response::new(Full::new(Bytes::from(answer)));
                        *response.status_mut() = StatusCode::from_u16(status).unwrap();
                        response
                            .headers_mut()
                            .insert("content-type", "application/json".parse().unwrap());
                        Ok::<_, Infallible>(response)
                    }
                });
                let _ = hyper::server::conn::http1::Builder::new()
                    .serve_connection(TokioIo::new(tls), service)
                    .await;
            });
        }
    });
    (addr, fingerprint, asked, uploads)
}

/// It gets each question once and then every file. Nothing is left out that it did not name.
#[tokio::test]
async fn a_receiver_that_lies_is_asked_once_and_gets_everything() {
    let (_src, files) = trip(&[("a", &data(3000, 1)), ("b", &data(LARGE, 2)), ("c", b"")]);
    for lie in [Lie::None, Lie::Others, Lie::Unknown, Lie::Garbage] {
        let (addr, fingerprint, asked, uploads) = dishonest_device(lie).await;
        let sent = Phone::new()
            .send(addr, fingerprint, files.clone(), |_| {})
            .await;
        sent.result.unwrap();
        assert_eq!(sent.files.len(), 3, "{lie:?}");
        assert!(sent.files.values().all(|there| !there), "{lie:?}");
        assert_eq!(asked.load(Ordering::SeqCst), 1, "{lie:?}");
        let mut uploads = uploads.lock().unwrap().clone();
        uploads.sort();
        assert_eq!(uploads, ["1", "2", "3"], "{lie:?}");
    }
}

/// A file that shrank since it was offered ends the transfer, as when it is uploaded.
#[tokio::test]
async fn a_file_that_shrank_is_not_asked_about_for_ever() {
    let pc = Pc::start(true, |_, _| {}).await;
    pc.put("Trip/a", &data(3000, 1));
    let (src, files) = trip(&[("a", &data(3000, 1))]);
    write(&src.path().join("Trip/a"), b"short");
    let sent = Phone::new()
        .send(pc.addr(), pc.fingerprint, files, |_| {})
        .await;
    assert!(matches!(sent.result, Err(Error::Io(_))));
    assert_eq!((sent.files.len(), sent.reconnects), (0, 0));
}

/// A large file is hashed in pieces, so the hash that is compared is that of the whole.
#[tokio::test]
async fn large_files_are_compared_as_a_whole() {
    let mut pc = Pc::start(true, |_, _| {}).await;
    let mut content = data(20 << 20, 1);
    pc.put("Trip/same", &content);
    pc.put("Trip/end", &content);
    let same = content.clone();
    *content.last_mut().unwrap() ^= 1;
    let (_src, files) = trip(&[("end", &content), ("same", &same)]);
    let sent = Phone::new()
        .send(pc.addr(), pc.fingerprint, files, |_| {})
        .await;
    sent.result.unwrap();
    assert!(!sent.files["1"] && sent.files["2"]);
    let log = pc.log().await;
    assert!(log.saved["Trip/same"] && !log.saved["Trip/end (1)"]);
}
