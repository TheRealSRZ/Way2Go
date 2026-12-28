//! Many small files in one request, with well-behaved, broken and hostile senders.

use std::net::{Ipv4Addr, SocketAddr};
use std::path::Path;
use std::sync::Arc;
use std::time::{Duration, Instant};

use aws_lc_rs::digest::{SHA256, digest};
use tokio::io::{AsyncReadExt, AsyncWriteExt};
use tokio::net::{TcpListener, TcpStream};
use tokio::sync::mpsc::{self, UnboundedReceiver};
use tokio::time::timeout;
use tokio_util::sync::CancellationToken;
use way2go_core::transfer::protocol::{BatchResult, push_batch_header};
use way2go_core::transfer::{
    Connection, FileOffer, OfferRequest, OfferResponse, OutgoingFile, collect_files, connect,
};
use way2go_core::{
    DeviceInfo, DeviceType, Error, Identity, Receiver, ReceiverConfig, ReceiverEvent, Recipient,
    Result, SendEvent, SendOptions, send_files,
};

const WAIT: Duration = Duration::from_secs(30);

/// A receiver that accepts every offer and passes its other events on.
struct Pc {
    receiver: Receiver,
    recipient: Recipient,
    events: UnboundedReceiver<ReceiverEvent>,
    dir: tempfile::TempDir,
}

impl Pc {
    async fn start(adjust: impl FnOnce(&mut ReceiverConfig)) -> Self {
        let dir = tempfile::tempdir().unwrap();
        let identity = Arc::new(Identity::generate().unwrap());
        let recipient = Recipient::Verified(identity.fingerprint());
        let device = DeviceInfo::new("PC", DeviceType::Desktop);
        let mut config = ReceiverConfig::new(device, dir.path());
        adjust(&mut config);
        let addr = SocketAddr::from((Ipv4Addr::LOCALHOST, 0));
        let (receiver, mut all) = Receiver::bind(identity, config, addr).await.unwrap();
        let (tx, events) = mpsc::unbounded_channel();
        tokio::spawn(async move {
            while let Some(event) = all.recv().await {
                if let ReceiverEvent::Offer(offer) = event {
                    offer.accept();
                } else if tx.send(event).is_err() {
                    return;
                }
            }
        });
        Self {
            receiver,
            recipient,
            events,
            dir,
        }
    }

    /// Every event up to the end of the transfer.
    async fn log(&mut self) -> Vec<ReceiverEvent> {
        let mut log = Vec::new();
        loop {
            let event = timeout(WAIT, self.events.recv()).await.unwrap().unwrap();
            let over = matches!(
                event,
                ReceiverEvent::Finished { .. } | ReceiverEvent::Cancelled { .. }
            );
            log.push(event);
            if over {
                return log;
            }
        }
    }

    /// Waits for the first event that `wanted` picks something from.
    async fn wait_for<T>(&mut self, wanted: impl Fn(&ReceiverEvent) -> Option<T>) -> T {
        timeout(WAIT, async {
            loop {
                if let Some(found) = wanted(&self.events.recv().await.unwrap()) {
                    return found;
                }
            }
        })
        .await
        .unwrap()
    }

    /// Everything in the save folder, as sorted relative paths, once no partial file is left.
    async fn settled_files(&self) -> Vec<String> {
        timeout(WAIT, async {
            loop {
                let files = tree(self.dir.path());
                if !files.iter().any(|f| f.ends_with(".way2go-part")) {
                    return files;
                }
                tokio::time::sleep(Duration::from_millis(20)).await;
            }
        })
        .await
        .expect("a partial file was left behind")
    }
}

fn tree(root: &Path) -> Vec<String> {
    let mut out = Vec::new();
    let mut folders = vec![root.to_path_buf()];
    while let Some(folder) = folders.pop() {
        for entry in std::fs::read_dir(folder).unwrap() {
            let path = entry.unwrap().path();
            if path.is_dir() {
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

fn data(size: usize, seed: usize) -> Vec<u8> {
    (0..size)
        .map(|i| (i * 7 + i / 251 + seed).to_le_bytes()[0])
        .collect()
}

/// A folder `Trip` with files of these sizes, 50 to a subfolder.
fn folder(sizes: &[usize]) -> (tempfile::TempDir, Vec<OutgoingFile>) {
    let src = tempfile::tempdir().unwrap();
    let trip = src.path().join("Trip");
    for (i, &size) in sizes.iter().enumerate() {
        let dir = trip.join(format!("{:02}", i / 50));
        std::fs::create_dir_all(&dir).unwrap();
        std::fs::write(dir.join(format!("{i:04}.bin")), data(size, i)).unwrap();
    }
    let files = collect_files(&[trip]).unwrap();
    assert_eq!(files.len(), sizes.len());
    (src, files)
}

/// Checks that `dir` holds exactly the files of `src`, byte for byte.
fn assert_same(src: &Path, dir: &Path) {
    let names = tree(src);
    assert_eq!(tree(dir), names);
    for name in names {
        let (sent, saved) = (src.join(&name), dir.join(&name));
        assert!(
            std::fs::read(sent).unwrap() == std::fs::read(saved).unwrap(),
            "{name} differs"
        );
    }
}

struct Sending {
    task: tokio::task::JoinHandle<Result<()>>,
    events: UnboundedReceiver<SendEvent>,
    cancel: CancellationToken,
}

fn start_sending(
    addr: SocketAddr,
    pc: &Pc,
    files: Vec<OutgoingFile>,
    adjust: impl FnOnce(&mut SendOptions),
) -> Sending {
    let mut options = SendOptions::new(DeviceInfo::new("Phone", DeviceType::Phone));
    adjust(&mut options);
    let (tx, events) = mpsc::unbounded_channel();
    let cancel = CancellationToken::new();
    let identity = Arc::new(Identity::generate().unwrap());
    let recipient = pc.recipient.clone();
    let stop = cancel.clone();
    let task = tokio::spawn(async move {
        send_files(identity, addr, recipient, files, options, tx, stop)
            .await
            .map(drop)
    });
    Sending {
        task,
        events,
        cancel,
    }
}

impl Sending {
    /// Waits for the end: the result, the ids reported as sent, and how often it reconnected.
    async fn end(mut self) -> (Result<()>, Vec<String>, usize) {
        let result = timeout(WAIT, self.task).await.unwrap().unwrap();
        let mut sent = Vec::new();
        let mut reconnects = 0;
        while let Ok(event) = self.events.try_recv() {
            match event {
                SendEvent::FileSent { file_id, .. } => sent.push(file_id),
                SendEvent::Reconnecting { .. } => reconnects += 1,
                _ => {}
            }
        }
        (result, sent, reconnects)
    }
}

/// Fails if any file was reported twice or not at all.
fn assert_all_once(mut ids: Vec<String>, count: usize) {
    ids.sort();
    ids.dedup();
    assert_eq!(ids.len(), count);
}

fn received(log: &[ReceiverEvent]) -> Vec<String> {
    log.iter()
        .filter_map(|e| match e {
            ReceiverEvent::FileReceived { file_id, .. } => Some(file_id.clone()),
            _ => None,
        })
        .collect()
}

/// Sizes that touch every limit: empty, tiny, and just at and just over what fits a batch.
fn varied() -> Vec<usize> {
    let mut sizes: Vec<usize> = (0..300).map(|i| i * 97 % 9000).collect();
    sizes.extend([
        0,
        1,
        256 << 10,
        (1 << 20) - 1,
        1 << 20,
        (1 << 20) + 1,
        3 << 20,
    ]);
    sizes
}

#[tokio::test]
async fn a_folder_arrives_intact_with_events_for_every_file() {
    let mut pc = Pc::start(|_| {}).await;
    let sizes = varied();
    let (src, files) = folder(&sizes);
    let sending = start_sending(pc.receiver.local_addr(), &pc, files, |_| {});
    let (result, sent, reconnects) = sending.end().await;
    result.unwrap();
    assert_eq!(reconnects, 0);
    assert_eq!(sent.len(), sizes.len());
    assert_all_once(sent, sizes.len());

    let log = pc.log().await;
    assert_eq!(received(&log).len(), sizes.len());
    assert_all_once(received(&log), sizes.len());
    assert!(matches!(log.last(), Some(ReceiverEvent::Finished { .. })));
    let progress = log
        .iter()
        .filter(|e| matches!(e, ReceiverEvent::Progress { .. }))
        .count();
    assert!(progress < sizes.len() + 10, "{progress} progress events");
    assert_same(src.path(), pc.dir.path());
}

/// The way 0.3.3 and older send and receive, on either end.
#[tokio::test]
async fn either_side_may_not_know_batches() {
    for (sender, receiver) in [(true, false), (false, true), (false, false)] {
        for resume in [true, false] {
            let mut pc = Pc::start(|c| {
                c.batch = receiver;
                c.resume = resume;
            })
            .await;
            let (src, files) = folder(&[10, 0, 5000, 2 << 20]);
            let sending = start_sending(pc.receiver.local_addr(), &pc, files, |o| {
                o.batch = sender;
            });
            let (result, sent, _) = sending.end().await;
            result.unwrap();
            assert_all_once(sent, 4);
            assert_eq!(received(&pc.log().await).len(), 4);
            assert_same(src.path(), pc.dir.path());
        }
    }
}

/// Batches do not depend on resume.
#[tokio::test]
async fn batches_work_without_resume() {
    let mut pc = Pc::start(|c| c.resume = false).await;
    let (src, files) = folder(&[100; 200]);
    let sending = start_sending(pc.receiver.local_addr(), &pc, files, |o| o.retries = 0);
    sending.end().await.0.unwrap();
    assert_eq!(received(&pc.log().await).len(), 200);
    assert_same(src.path(), pc.dir.path());
}

/// What the relay does to one connection.
#[derive(Clone, Copy)]
enum Fault {
    /// Close it once this many bytes have gone to the receiver.
    Cut(u64),
    /// Stop passing anything on, but keep it open, as when Wi-Fi drops without a reset.
    Freeze(u64),
    /// Pass everything to the receiver, but lose the answer that starts after this many bytes
    /// have gone to it.
    LoseAnswer(u64),
}

/// A relay to `target` with a round trip of `rtt`, and with `fault` on the connection that first
/// gets to it.
async fn relay(target: SocketAddr, rtt: Duration, fault: Option<Fault>) -> SocketAddr {
    use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};

    let listener = TcpListener::bind((Ipv4Addr::LOCALHOST, 0)).await.unwrap();
    let addr = listener.local_addr().unwrap();
    let armed = Arc::new(AtomicBool::new(fault.is_some()));
    tokio::spawn(async move {
        while let Ok((client, _)) = listener.accept().await {
            let server = TcpStream::connect(target).await.unwrap();
            let armed = armed.clone();
            tokio::spawn(async move {
                let (mut client_rx, mut client_tx) = client.into_split();
                let (mut server_rx, mut server_tx) = server.into_split();
                let up = Arc::new(AtomicU64::new(0));
                let (sent, back_armed) = (up.clone(), armed.clone());
                let mut back = tokio::spawn(async move {
                    let mut buf = vec![0u8; 16 << 10];
                    while let Ok(n @ 1..) = server_rx.read(&mut buf).await {
                        if let Some(Fault::LoseAnswer(at)) = fault
                            && sent.load(Ordering::SeqCst) >= at
                            && back_armed.swap(false, Ordering::SeqCst)
                        {
                            return;
                        }
                        tokio::time::sleep(rtt).await;
                        if client_tx.write_all(&buf[..n]).await.is_err() {
                            return;
                        }
                    }
                });
                let forth = async {
                    let mut buf = vec![0u8; 4 << 10];
                    while let Ok(n @ 1..) = client_rx.read(&mut buf).await {
                        let total = up.fetch_add(n as u64, Ordering::SeqCst) + n as u64;
                        match fault {
                            Some(Fault::Cut(at)) if total >= at => {
                                if armed.swap(false, Ordering::SeqCst) {
                                    return;
                                }
                            }
                            Some(Fault::Freeze(at))
                                if total >= at && armed.swap(false, Ordering::SeqCst) =>
                            {
                                std::future::pending::<()>().await;
                            }
                            _ => {}
                        }
                        if server_tx.write_all(&buf[..n]).await.is_err() {
                            return;
                        }
                    }
                };
                tokio::select! {
                    () = forth => {}
                    _ = &mut back => {}
                }
                back.abort();
            });
        }
    });
    addr
}

#[tokio::test]
async fn a_slow_answer_is_waited_for_once_and_not_for_every_file() {
    let mut pc = Pc::start(|_| {}).await;
    // Two round trips each, three at a time, would take 40 seconds. Saving the files takes a few
    // on a slow disk, however they are sent.
    let (src, files) = folder(&[500; 300]);
    let addr = relay(pc.receiver.local_addr(), Duration::from_millis(200), None).await;
    let started = Instant::now();
    start_sending(addr, &pc, files, |_| {})
        .end()
        .await
        .0
        .unwrap();
    let took = started.elapsed();
    assert!(took < Duration::from_secs(20), "took {took:?}");
    pc.log().await;
    assert_same(src.path(), pc.dir.path());
}

/// Sends 120 files of 20 KB through a relay with `fault`: all must arrive exactly once.
async fn survives(fault: Fault, parallel: usize) -> Vec<ReceiverEvent> {
    let mut pc = Pc::start(|_| {}).await;
    let (src, files) = folder(&[20_000; 120]);
    let addr = relay(pc.receiver.local_addr(), Duration::ZERO, Some(fault)).await;
    let sending = start_sending(addr, &pc, files, |o| {
        o.stall_timeout = Duration::from_secs(1);
        o.parallel = parallel;
    });
    let (result, sent, reconnects) = sending.end().await;
    result.unwrap();
    assert!(reconnects >= 1);
    assert_eq!(sent.len(), 120);
    assert_all_once(sent, 120);
    let log = pc.log().await;
    assert_eq!(received(&log).len(), 120, "a file was saved twice");
    let failed = |e: &ReceiverEvent| matches!(e, ReceiverEvent::FileFailed { .. });
    assert!(!log.iter().any(failed), "{log:?}");
    assert_same(src.path(), pc.dir.path());
    log
}

#[tokio::test]
async fn a_dropped_connection_costs_no_file() {
    let log = survives(Fault::Cut(1_200_000), 3).await;
    assert!(
        log.iter()
            .any(|e| matches!(e, ReceiverEvent::Interrupted { .. })),
        "the receiving app was not told"
    );
}

#[tokio::test]
async fn a_silently_dead_connection_costs_no_file() {
    survives(Fault::Freeze(1_200_000), 1).await;
}

/// Everything was saved and the session is over, but the sender never heard.
#[tokio::test]
async fn a_lost_answer_costs_no_file() {
    survives(Fault::LoseAnswer(2_400_000), 1).await;
}

#[tokio::test]
async fn retries_of_a_batch_are_bounded() {
    let pc = Pc::start(|_| {}).await;
    let (_src, files) = folder(&[20_000; 60]);
    let addr = relay(
        pc.receiver.local_addr(),
        Duration::ZERO,
        Some(Fault::Freeze(500_000)),
    )
    .await;
    let sending = start_sending(addr, &pc, files, |o| {
        o.stall_timeout = Duration::from_secs(1);
        o.retries = 0;
    });
    let (result, sent, reconnects) = sending.end().await;
    assert!(matches!(result, Err(Error::Timeout)), "{result:?}");
    assert_eq!((sent.len(), reconnects), (0, 0));
}

#[tokio::test]
async fn cancelling_from_either_side_ends_a_batch_under_way() {
    for by_sender in [true, false] {
        let mut pc = Pc::start(|_| {}).await;
        let (_src, files) = folder(&[20_000; 120]);
        let addr = relay(
            pc.receiver.local_addr(),
            Duration::ZERO,
            Some(Fault::Freeze(1_200_000)),
        )
        .await;
        let sending = start_sending(addr, &pc, files, |o| {
            o.stall_timeout = Duration::from_secs(2);
        });
        let session = pc
            .wait_for(|e| match e {
                ReceiverEvent::FileReceived { session, .. } => Some(session.clone()),
                _ => None,
            })
            .await;
        if by_sender {
            sending.cancel.cancel();
        } else {
            assert!(pc.receiver.cancel(&session));
        }
        let (result, sent, _) = sending.end().await;
        assert!(matches!(result, Err(Error::Cancelled)), "{result:?}");
        assert!(sent.is_empty(), "nothing was confirmed: {sent:?}");
        let log = pc.log().await;
        assert!(
            matches!(log.last(), Some(ReceiverEvent::Cancelled { by_peer, .. }) if *by_peer == by_sender)
        );
        // Whole files that arrived before stay, as with single uploads.
        assert!(pc.settled_files().await.len() < 120);
    }
}

#[tokio::test]
async fn stopping_the_receiver_leaves_no_partial_file() {
    let mut pc = Pc::start(|_| {}).await;
    let (_src, files) = folder(&[20_000; 120]);
    let sending = start_sending(pc.receiver.local_addr(), &pc, files, |_| {});
    pc.wait_for(|e| matches!(e, ReceiverEvent::Progress { .. }).then_some(()))
        .await;
    let Pc { receiver, dir, .. } = pc;
    drop(receiver);
    sending.task.abort();
    timeout(WAIT, async {
        while tree(dir.path()).iter().any(|f| f.ends_with("-part")) {
            tokio::time::sleep(Duration::from_millis(20)).await;
        }
    })
    .await
    .unwrap();
}

/// A file that is no longer what was offered ends the transfer at once: reconnecting cannot help.
#[tokio::test]
async fn a_file_that_shrank_is_never_reported_as_sent() {
    let mut pc = Pc::start(|_| {}).await;
    let (src, files) = folder(&[1000; 20]);
    std::fs::write(src.path().join("Trip/00/0010.bin"), b"short").unwrap();
    let sending = start_sending(pc.receiver.local_addr(), &pc, files, |_| {});
    let (result, sent, reconnects) = sending.end().await;
    assert!(
        matches!(&result, Err(Error::Io(e)) if e.kind() == std::io::ErrorKind::UnexpectedEof),
        "{result:?}"
    );
    assert_eq!((sent.len(), reconnects), (0, 0));
    pc.log().await;
    let saved = pc.settled_files().await;
    assert!(!saved.iter().any(|f| f.contains("0010")), "{saved:?}");
}

/// A sender written by hand, to say things the real one never says.
struct Raw {
    conn: Connection,
    identity: Identity,
    offer: OfferResponse,
    sizes: Vec<usize>,
}

impl Raw {
    async fn new(pc: &Pc, sizes: &[usize], features: &[&str]) -> Self {
        Self::named(pc, sizes, features, |i| format!("f{i}.bin"), None).await
    }

    async fn named(
        pc: &Pc,
        sizes: &[usize],
        features: &[&str],
        name: impl Fn(usize) -> String,
        path: Option<&str>,
    ) -> Self {
        let identity = Identity::generate().unwrap();
        let addr = pc.receiver.local_addr();
        let mut conn = connect(&identity, addr, None).await.unwrap();
        let files = sizes.iter().enumerate().map(|(i, &size)| FileOffer {
            id: format!("id{i}"),
            name: name(i),
            size: size as u64,
            mime: None,
            path: path.map(str::to_owned),
            modified: None,
        });
        let request = OfferRequest {
            text: None,
            sender: DeviceInfo::new("Raw", DeviceType::Desktop),
            files: files.collect(),
            pin: None,
            features: features.iter().map(|&f| f.to_owned()).collect(),
        };
        let offer = conn.offer(&request).await.unwrap();
        Self {
            conn,
            identity,
            offer,
            sizes: sizes.to_vec(),
        }
    }

    fn token(&self, i: usize) -> &str {
        &self.offer.tokens[&format!("id{i}")]
    }

    /// File `i` as it belongs in a batch.
    fn frame(&self, i: usize) -> Vec<u8> {
        let mut out = Vec::new();
        push_batch_header(&mut out, &format!("id{i}"), self.token(i)).unwrap();
        let data = data(self.sizes[i], i);
        out.extend_from_slice(&data);
        out.extend_from_slice(digest(&SHA256, &data).as_ref());
        out
    }

    fn frames(&self, which: impl IntoIterator<Item = usize>) -> Vec<u8> {
        which.into_iter().flat_map(|i| self.frame(i)).collect()
    }

    /// Sends a batch, on a new connection if the last one was closed.
    async fn send(&mut self, pc: &Pc, body: Vec<u8>) -> Result<Vec<BatchResult>> {
        if self.conn.info().await.is_err() {
            self.conn = connect(&self.identity, pc.receiver.local_addr(), None)
                .await
                .unwrap();
        }
        timeout(WAIT, self.conn.upload_batch(&self.offer.session, body))
            .await
            .unwrap()
    }
}

fn statuses(results: &[BatchResult]) -> Vec<u16> {
    results.iter().map(|r| r.status).collect()
}

fn is_status(result: &Result<Vec<BatchResult>>, status: &str) -> bool {
    matches!(result, Err(Error::Protocol(m)) if m.contains(status))
}

const FEATURES: &[&str] = &["resume", "batch"];

#[tokio::test]
async fn one_bad_file_does_not_take_the_others_with_it() {
    let mut pc = Pc::start(|_| {}).await;
    let mut raw = Raw::new(&pc, &[3000; 4], FEATURES).await;
    assert_eq!(raw.offer.features, FEATURES);
    let mut body = raw.frames(0..4);
    // Flip one byte inside the second file.
    let at = raw.frame(0).len() + 200;
    body[at] ^= 1;
    let results = raw.send(&pc, body).await.unwrap();
    assert_eq!(statuses(&results), [204, 422, 204, 204]);
    assert!(results[1].error.is_some());
    let log = pc.log().await;
    let failed = |e: &&ReceiverEvent| matches!(e, ReceiverEvent::FileFailed { .. });
    assert_eq!(log.iter().filter(failed).count(), 1);
    assert_eq!(received(&log).len(), 3);
    assert_eq!(
        pc.settled_files().await,
        ["f0.bin", "f2.bin", "f3.bin"],
        "the damaged file must not be saved"
    );
}

/// A link that another program planted in the save folder refuses only what goes through it.
#[cfg(unix)]
#[tokio::test]
async fn a_planted_link_is_not_followed() {
    let pc = Pc::start(|_| {}).await;
    let outside = tempfile::tempdir().unwrap();
    std::os::unix::fs::symlink(outside.path(), pc.dir.path().join("Trip")).unwrap();
    let mut raw = Raw::named(&pc, &[10], FEATURES, |_| "x".into(), Some("Trip/")).await;
    let results = raw.send(&pc, raw.frames(0..1)).await.unwrap();
    assert_eq!(statuses(&results), [400]);
    assert_eq!(tree(outside.path()), Vec::<String>::new());
}

#[tokio::test]
async fn files_stay_out_of_protected_folders_and_replace_nothing() {
    let dir = tempfile::tempdir().unwrap();
    let app = dir.path().join("Way2Go");
    std::fs::create_dir(&app).unwrap();
    std::fs::write(dir.path().join("f0.bin"), b"mine").unwrap();
    let pc = Pc::start(|c| {
        c.save_dir = dir.path().to_path_buf();
        c.protected_dirs = vec![app.clone()];
    })
    .await;
    let mut raw = Raw::named(&pc, &[10], FEATURES, |_| "evil.dll".into(), Some("Way2Go/")).await;
    let results = raw.send(&pc, raw.frames(0..1)).await.unwrap();
    assert_eq!(statuses(&results), [400]);
    let mut raw = Raw::new(&pc, &[10], FEATURES).await;
    let results = raw.send(&pc, raw.frames(0..1)).await.unwrap();
    assert_eq!(statuses(&results), [204]);
    assert_eq!(tree(dir.path()), ["f0 (1).bin", "f0.bin"]);
    assert_eq!(std::fs::read(dir.path().join("f0.bin")).unwrap(), b"mine");
}

#[tokio::test]
async fn malformed_batches_are_refused_and_do_no_harm() {
    let mut pc = Pc::start(|_| {}).await;
    let mut raw = Raw::new(&pc, &[300, 400, 0], FEATURES).await;
    let good = raw.frame(0);
    let cut = |n: usize| good[..n].to_vec();
    let mut long_token = vec![3];
    long_token.extend_from_slice(b"id0\xff");
    long_token.extend_from_slice(&[b'a'; 255]);
    let bodies = [
        vec![],
        vec![0],
        vec![255; 300],
        vec![3, b'i', b'd', 0xff, 1, b'x'],
        long_token,
        cut(1),
        cut(3),
        cut(20),
        // Inside the file, and inside its hash.
        cut(100),
        cut(good.len() - 1),
    ];
    for (n, body) in bodies.into_iter().enumerate() {
        let result = raw.send(&pc, body).await;
        assert!(is_status(&result, "400"), "body {n}: {result:?}");
    }
    // Rubbish after a good file: that file is safe, and the request ends.
    let mut body = raw.frame(1);
    body.extend_from_slice(b"\x09");
    let result = raw.send(&pc, body).await;
    assert!(is_status(&result, "400"), "{result:?}");

    // None of it did any lasting harm.
    let results = raw.send(&pc, raw.frames(0..3)).await.unwrap();
    assert_eq!(statuses(&results), [204, 204, 204]);
    let log = pc.log().await;
    assert_eq!(received(&log).len(), 3);
    assert_eq!(
        pc.settled_files().await,
        ["f0.bin", "f1.bin", "f2.bin"],
        "saved twice or left behind"
    );
}

#[tokio::test]
async fn limits_on_a_batch_are_kept() {
    let pc = Pc::start(|_| {}).await;
    let mut sizes = vec![1; 200];
    sizes.push((1 << 20) + 1);
    let mut raw = Raw::new(&pc, &sizes, FEATURES).await;
    // Too large a file, too many files, and too long a body.
    let result = raw.send(&pc, raw.frame(200)[..500].to_vec()).await;
    assert!(is_status(&result, "too large for a batch"), "{result:?}");
    let result = raw.send(&pc, raw.frames(0..129)).await;
    assert!(is_status(&result, "too many files"), "{result:?}");
    // Refused by its Content-Length; the sender may only see the connection close.
    assert!(raw.send(&pc, vec![1; 9 << 20]).await.is_err());
}

#[tokio::test]
async fn a_batch_needs_the_right_device_token_and_agreement() {
    let pc = Pc::start(|_| {}).await;
    let mut raw = Raw::new(&pc, &[50, 60, 70], FEATURES).await;
    let session = raw.offer.session.clone();

    // Another device, even with the right session and tokens.
    let thief = Identity::generate().unwrap();
    let mut other = connect(&thief, pc.receiver.local_addr(), None)
        .await
        .unwrap();
    let result = other.upload_batch(&session, raw.frames(0..3)).await;
    assert!(matches!(result, Err(Error::Declined)), "{result:?}");
    let result = raw.conn.upload_batch("0000", raw.frames(0..3)).await;
    assert!(matches!(result, Err(Error::Cancelled)), "{result:?}");

    // A wrong token, another file's token and an unknown file end the batch where they are.
    let mut wrong = Vec::new();
    push_batch_header(&mut wrong, "id1", raw.token(2)).unwrap();
    wrong.extend(vec![0; 500]);
    let mut body = raw.frame(0);
    body.extend_from_slice(&wrong);
    let result = raw.send(&pc, body).await;
    assert!(matches!(result, Err(Error::Declined)), "{result:?}");
    let mut unknown = Vec::new();
    push_batch_header(&mut unknown, "id9", raw.token(1)).unwrap();
    let result = raw.send(&pc, unknown).await;
    assert!(is_status(&result, "404"), "{result:?}");
    assert_eq!(pc.settled_files().await, ["f0.bin"]);
}

#[tokio::test]
async fn batches_are_refused_unless_agreed_on() {
    let pc = Pc::start(|_| {}).await;
    let mut raw = Raw::new(&pc, &[50], &["resume"]).await;
    assert_eq!(raw.offer.features, ["resume"]);
    let result = raw.send(&pc, raw.frames(0..1)).await;
    assert!(is_status(&result, "404"), "{result:?}");

    let pc = Pc::start(|c| c.batch = false).await;
    let raw = Raw::new(&pc, &[50], FEATURES).await;
    assert_eq!(raw.offer.features, ["resume"]);
}

/// A sender that missed an answer may send the same files again, but cannot change them.
#[tokio::test]
async fn sending_a_saved_file_again_saves_it_once() {
    let pc = Pc::start(|_| {}).await;
    let mut raw = Raw::new(&pc, &[900, 900, 900], FEATURES).await;
    let first = raw.send(&pc, raw.frames([0, 1, 0])).await.unwrap();
    // The repeat inside one batch is skipped, whether or not the first has been saved by then.
    assert_eq!(statuses(&first)[..2], [204, 204]);
    assert!([204, 409].contains(&first[2].status), "{first:?}");
    let again = raw.send(&pc, raw.frames([0, 1])).await.unwrap();
    assert_eq!(statuses(&again), [204, 204]);

    let changed = data(900, 77);
    let mut body = Vec::new();
    push_batch_header(&mut body, "id0", raw.token(0)).unwrap();
    body.extend_from_slice(&changed);
    body.extend_from_slice(digest(&SHA256, &changed).as_ref());
    let results = raw.send(&pc, body).await.unwrap();
    assert_eq!(statuses(&results), [409]);
    assert_eq!(pc.settled_files().await, ["f0.bin", "f1.bin"]);
    assert_eq!(
        std::fs::read(pc.dir.path().join("f0.bin")).unwrap(),
        data(900, 0)
    );
}

/// The sending app died during a batch: when it comes back with a new offer, it is not told that
/// the receiver is busy.
#[tokio::test]
async fn a_sender_that_gave_up_on_a_batch_may_start_over() {
    let mut pc = Pc::start(|_| {}).await;
    let (_src, files) = folder(&[20_000; 60]);
    let addr = relay(
        pc.receiver.local_addr(),
        Duration::ZERO,
        Some(Fault::Cut(600_000)),
    )
    .await;
    let identity = Arc::new(Identity::generate().unwrap());
    let options = SendOptions::new(DeviceInfo::new("Phone", DeviceType::Phone));
    let recipient = pc.recipient.clone();
    let send = |addr| {
        let (tx, _) = mpsc::unbounded_channel();
        tokio::spawn(send_files(
            identity.clone(),
            addr,
            recipient.clone(),
            files.clone(),
            options.clone(),
            tx,
            CancellationToken::new(),
        ))
    };
    let first = send(addr);
    pc.wait_for(|e| matches!(e, ReceiverEvent::Interrupted { .. }).then_some(()))
        .await;
    first.abort();
    let second = send(pc.receiver.local_addr());
    timeout(WAIT, second).await.unwrap().unwrap().unwrap();
}
