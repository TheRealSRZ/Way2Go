//! Full encrypted transfers between two instances on 127.0.0.1, as Phase 1 requires.

use std::net::{Ipv4Addr, SocketAddr};
use std::path::{Path, PathBuf};
use std::sync::Arc;
use std::time::Duration;

use tokio::sync::mpsc::{self, UnboundedReceiver};
use tokio::time::timeout;
use tokio_util::sync::CancellationToken;
use way2go_core::transfer::{FileOffer, OfferRequest, OutgoingFile, collect_files, connect};
use way2go_core::{
    DeviceInfo, DeviceType, Error, Fingerprint, Identity, Receiver, ReceiverConfig, ReceiverEvent,
    SendEvent, SendOptions, send_files,
};

const WAIT: Duration = Duration::from_secs(20);

struct TestReceiver {
    receiver: Receiver,
    events: UnboundedReceiver<ReceiverEvent>,
    fingerprint: Fingerprint,
    dir: tempfile::TempDir,
}

impl TestReceiver {
    async fn start(pin: Option<&str>) -> Self {
        Self::start_in(tempfile::tempdir().unwrap(), pin).await
    }

    /// Starts a receiver saving into an existing folder.
    async fn start_in(dir: tempfile::TempDir, pin: Option<&str>) -> Self {
        let identity = Arc::new(Identity::generate().unwrap());
        let fingerprint = identity.fingerprint();
        let mut config = ReceiverConfig::new(
            DeviceInfo::new("Receiver PC", DeviceType::Desktop),
            dir.path(),
        );
        config.pin = pin.map(str::to_owned);
        let (receiver, events) =
            Receiver::bind(identity, config, SocketAddr::from((Ipv4Addr::LOCALHOST, 0)))
                .await
                .unwrap();
        Self {
            receiver,
            events,
            fingerprint,
            dir,
        }
    }

    fn addr(&self) -> SocketAddr {
        self.receiver.local_addr()
    }

    /// Answers every offer with `accept` and collects all events until `stop` matches one.
    fn answer_offers(
        mut self,
        accept: bool,
        stop: fn(&ReceiverEvent) -> bool,
    ) -> tokio::task::JoinHandle<(Self, Vec<String>)> {
        tokio::spawn(async move {
            let mut log = Vec::new();
            while let Some(event) = self.events.recv().await {
                log.push(format!("{event:?}"));
                let done = stop(&event);
                if let ReceiverEvent::Offer(offer) = event {
                    if accept {
                        offer.accept();
                    } else {
                        offer.decline();
                    }
                }
                if done {
                    break;
                }
            }
            (self, log)
        })
    }
}

fn is_finished(e: &ReceiverEvent) -> bool {
    matches!(e, ReceiverEvent::Finished { .. })
}

fn sender() -> (Arc<Identity>, SendOptions) {
    (
        Arc::new(Identity::generate().unwrap()),
        SendOptions::new(DeviceInfo::new("Sender PC", DeviceType::Desktop)),
    )
}

/// Deterministic, non-repeating-looking test data.
fn pattern(len: usize, seed: u8) -> Vec<u8> {
    (0..len)
        .map(|i| (i as u64).wrapping_mul(2_654_435_761).to_be_bytes()[4] ^ seed)
        .collect()
}

fn write(path: &Path, data: &[u8]) {
    std::fs::create_dir_all(path.parent().unwrap()).unwrap();
    std::fs::write(path, data).unwrap();
}

/// Every regular file under `dir`, as sorted relative paths with `/`.
fn tree(dir: &Path) -> Vec<String> {
    fn walk(root: &Path, dir: &Path, out: &mut Vec<String>) {
        for entry in std::fs::read_dir(dir).unwrap() {
            let path = entry.unwrap().path();
            if path.is_dir() {
                walk(root, &path, out);
            } else {
                let rel = path.strip_prefix(root).unwrap();
                out.push(rel.to_string_lossy().replace('\\', "/"));
            }
        }
    }
    let mut out = Vec::new();
    walk(dir, dir, &mut out);
    out.sort();
    out
}

async fn send(
    identity: Arc<Identity>,
    addr: SocketAddr,
    expected: Option<Fingerprint>,
    files: Vec<OutgoingFile>,
    options: SendOptions,
) -> (
    way2go_core::Result<way2go_core::Authenticated>,
    Vec<SendEvent>,
) {
    let (tx, mut rx) = mpsc::unbounded_channel();
    let result = timeout(
        WAIT,
        send_files(
            identity,
            addr,
            expected,
            files,
            options,
            tx,
            CancellationToken::new(),
        ),
    )
    .await
    .expect("send timed out");
    let mut events = Vec::new();
    while let Ok(e) = rx.try_recv() {
        events.push(e);
    }
    (result, events)
}

#[tokio::test]
async fn sends_files_and_a_folder_intact() {
    let src = tempfile::tempdir().unwrap();
    let big = pattern(5 * 1024 * 1024 + 123, 7);
    write(&src.path().join("notes.txt"), b"hello from way2go");
    write(&src.path().join("empty.bin"), b"");
    write(&src.path().join("big.bin"), &big);
    write(
        &src.path().join("Trip/day1/photo.jpg"),
        &pattern(300_000, 1),
    );
    write(&src.path().join("Trip/readme.md"), b"# trip");
    let files = collect_files(&[
        src.path().join("notes.txt"),
        src.path().join("empty.bin"),
        src.path().join("big.bin"),
        src.path().join("Trip"),
    ])
    .unwrap();
    assert_eq!(files.len(), 5);

    let rx = TestReceiver::start(None).await;
    let (addr, receiver_fp) = (rx.addr(), rx.fingerprint);
    let handle = rx.answer_offers(true, is_finished);
    let (identity, options) = sender();
    let sender_fp = identity.fingerprint();
    let (result, events) = send(identity, addr, Some(receiver_fp), files, options).await;
    let peer = result.unwrap();
    assert_eq!(peer.peer_fingerprint, receiver_fp);

    let (rx, log) = timeout(WAIT, handle).await.unwrap().unwrap();
    let saved = rx.dir.path();
    assert_eq!(
        tree(saved),
        [
            "Trip/day1/photo.jpg",
            "Trip/readme.md",
            "big.bin",
            "empty.bin",
            "notes.txt"
        ]
    );
    assert_eq!(std::fs::read(saved.join("big.bin")).unwrap(), big);
    assert_eq!(
        std::fs::read(saved.join("notes.txt")).unwrap(),
        b"hello from way2go"
    );
    assert_eq!(std::fs::read(saved.join("empty.bin")).unwrap().len(), 0);

    let sent = events
        .iter()
        .filter(|e| matches!(e, SendEvent::FileSent { .. }))
        .count();
    assert_eq!(sent, 5);
    assert!(matches!(events[0], SendEvent::Connected(_)));
    let received = log.iter().filter(|l| l.starts_with("FileReceived")).count();
    assert_eq!(received, 5, "{log:#?}");
    // The receiver saw the sender's proven fingerprint in the offer.
    assert!(log[0].contains(&sender_fp.to_hex()), "{}", log[0]);
}

#[tokio::test]
async fn existing_files_are_never_replaced() {
    let src = tempfile::tempdir().unwrap();
    write(&src.path().join("a.txt"), b"new");
    let rx = TestReceiver::start(None).await;
    write(&rx.dir.path().join("a.txt"), b"old");
    let addr = rx.addr();
    let handle = rx.answer_offers(true, is_finished);
    let (identity, options) = sender();
    let files = collect_files(&[src.path().join("a.txt")]).unwrap();
    send(identity, addr, None, files, options).await.0.unwrap();

    let (rx, _) = timeout(WAIT, handle).await.unwrap().unwrap();
    assert_eq!(std::fs::read(rx.dir.path().join("a.txt")).unwrap(), b"old");
    assert_eq!(
        std::fs::read(rx.dir.path().join("a (1).txt")).unwrap(),
        b"new"
    );
}

#[tokio::test]
async fn declined_offer_writes_nothing() {
    let src = tempfile::tempdir().unwrap();
    write(&src.path().join("a.txt"), b"data");
    let rx = TestReceiver::start(None).await;
    let addr = rx.addr();
    let handle = rx.answer_offers(false, |e| matches!(e, ReceiverEvent::Offer(_)));
    let (identity, options) = sender();
    let files = collect_files(&[src.path().join("a.txt")]).unwrap();
    let (result, _) = send(identity, addr, None, files, options).await;
    assert!(matches!(result, Err(Error::Declined)), "{result:?}");
    let (rx, _) = timeout(WAIT, handle).await.unwrap().unwrap();
    assert_eq!(tree(rx.dir.path()), Vec::<String>::new());
}

#[tokio::test]
async fn pin_is_required_and_rate_limited() {
    let src = tempfile::tempdir().unwrap();
    write(&src.path().join("a.txt"), b"data");
    let files = collect_files(&[src.path().join("a.txt")]).unwrap();
    let rx = TestReceiver::start(Some("4821")).await;
    let addr = rx.addr();
    let handle = rx.answer_offers(true, is_finished);
    let (identity, mut options) = sender();

    let (result, _) = send(identity.clone(), addr, None, files.clone(), options.clone()).await;
    assert!(matches!(result, Err(Error::PinRequired)), "{result:?}");

    options.pin = Some("4821".into());
    send(identity.clone(), addr, None, files.clone(), options.clone())
        .await
        .0
        .unwrap();
    // Keep the receiver running for the next offers.
    let (_rx, _) = timeout(WAIT, handle).await.unwrap().unwrap();

    options.pin = Some("0000".into());
    for _ in 0..5 {
        let (result, _) = send(identity.clone(), addr, None, files.clone(), options.clone()).await;
        assert!(matches!(result, Err(Error::PinRequired)), "{result:?}");
    }
    options.pin = Some("4821".into());
    let (result, _) = send(identity, addr, None, files, options).await;
    assert!(matches!(result, Err(Error::RateLimited)), "{result:?}");
}

#[tokio::test]
async fn wrong_receiver_fingerprint_is_refused() {
    let src = tempfile::tempdir().unwrap();
    write(&src.path().join("a.txt"), b"data");
    let rx = TestReceiver::start(None).await;
    let (identity, options) = sender();
    let someone_else = Identity::generate().unwrap().fingerprint();
    let files = collect_files(&[src.path().join("a.txt")]).unwrap();
    let (result, _) = send(identity, rx.addr(), Some(someone_else), files, options).await;
    assert!(
        matches!(result, Err(Error::FingerprintMismatch)),
        "{result:?}"
    );
}

fn offer(name: &str, path: Option<&str>, size: u64) -> OfferRequest {
    offer_many(&[(name, path, size)])
}

fn offer_many(files: &[(&str, Option<&str>, u64)]) -> OfferRequest {
    OfferRequest {
        sender: DeviceInfo::new("Raw client", DeviceType::Desktop),
        files: files
            .iter()
            .enumerate()
            .map(|(i, (name, path, size))| FileOffer {
                id: (i + 1).to_string(),
                name: (*name).into(),
                size: *size,
                mime: None,
                path: path.map(str::to_owned),
            })
            .collect(),
        pin: None,
    }
}

#[tokio::test]
async fn unsafe_paths_are_rejected_before_asking_the_user() {
    let rx = TestReceiver::start(None).await;
    let identity = Identity::generate().unwrap();
    let mut conn = connect(&identity, rx.addr(), Some(rx.fingerprint))
        .await
        .unwrap();
    for (name, path) in [
        ("../evil.txt", None),
        ("evil.txt", Some("../../")),
        ("CON", None),
        ("a::$DATA", None),
        ("\u{FF0E}\u{FF0E}", None),
        ("x", Some("a\u{2215}b/")),
        ("PROGRA~1", None),
        ("COM\u{B2}.txt", None),
    ] {
        let result = conn.offer(&offer(name, path, 1)).await;
        assert!(
            matches!(&result, Err(Error::Protocol(m)) if m.contains("400")),
            "{name:?} {path:?}: {result:?}"
        );
    }
    for files in [
        &[("a.txt", None, 1), ("A.TXT", None, 1)][..],
        &[("caf\u{E9}", None, 1), ("cafe\u{301}", None, 1)],
        &[("Trip", None, 1), ("x", Some("trip/"), 1)],
        &[("a", None, u64::MAX), ("b", None, 1)],
    ] {
        let result = conn.offer(&offer_many(files)).await;
        assert!(
            matches!(&result, Err(Error::Protocol(m)) if m.contains("400")),
            "{files:?}: {result:?}"
        );
    }
    let mut events = rx.events;
    assert!(
        events.try_recv().is_err(),
        "the user was asked about a bad offer"
    );
}

#[tokio::test]
async fn info_reports_the_receiver() {
    let rx = TestReceiver::start(None).await;
    let identity = Identity::generate().unwrap();
    let mut conn = connect(&identity, rx.addr(), None).await.unwrap();
    let info = conn.info().await.unwrap();
    assert_eq!(info.device.name, "Receiver PC");
    assert_eq!(info.fingerprint, rx.fingerprint);
    assert_eq!(info.suite, "w2g-pq1");
    assert_eq!(conn.peer().peer_fingerprint, rx.fingerprint);
}

#[tokio::test]
async fn settings_change_while_running() {
    let src = tempfile::tempdir().unwrap();
    write(&src.path().join("a.txt"), b"to the new folder");
    let rx = TestReceiver::start(None).await;
    let moved = rx.dir.path().join("Elsewhere");
    rx.receiver
        .update(
            DeviceInfo::new("Renamed PC", DeviceType::Desktop),
            &moved,
            Some("2468".into()),
        )
        .unwrap();
    assert!(moved.is_dir(), "the new folder is created");

    let identity = Identity::generate().unwrap();
    let mut conn = connect(&identity, rx.addr(), None).await.unwrap();
    assert_eq!(conn.info().await.unwrap().device.name, "Renamed PC");

    let addr = rx.addr();
    let handle = rx.answer_offers(true, is_finished);
    let (identity, mut options) = sender();
    let files = collect_files(&[src.path().join("a.txt")]).unwrap();
    let (result, _) = send(identity.clone(), addr, None, files.clone(), options.clone()).await;
    assert!(matches!(result, Err(Error::PinRequired)), "{result:?}");
    options.pin = Some("2468".into());
    send(identity, addr, None, files, options).await.0.unwrap();

    let (rx, _) = timeout(WAIT, handle).await.unwrap().unwrap();
    assert_eq!(
        std::fs::read(moved.join("a.txt")).unwrap(),
        b"to the new folder"
    );
    assert!(!rx.dir.path().join("a.txt").exists());
}

#[tokio::test]
async fn hash_mismatch_discards_the_file() {
    let src = tempfile::tempdir().unwrap();
    write(&src.path().join("a.txt"), b"payload");
    let rx = TestReceiver::start(None).await;
    let addr = rx.addr();
    let handle = rx.answer_offers(true, is_finished);
    let identity = Identity::generate().unwrap();
    let mut conn = connect(&identity, addr, None).await.unwrap();
    let accepted = conn.offer(&offer("a.txt", None, 7)).await.unwrap();
    let token = &accepted.tokens["1"];
    let sha = conn
        .upload(
            &accepted.session,
            "1",
            token,
            &src.path().join("a.txt"),
            7,
            Arc::new(|_| {}),
        )
        .await
        .unwrap();
    let mut wrong = sha;
    wrong[0] ^= 1;
    let result = conn.complete(&accepted.session, "1", wrong).await;
    assert!(matches!(result, Err(Error::HashMismatch)), "{result:?}");

    let (rx, log) = timeout(WAIT, handle).await.unwrap().unwrap();
    assert!(log.iter().any(|l| l.starts_with("FileFailed")), "{log:#?}");
    assert_eq!(tree(rx.dir.path()), Vec::<String>::new());
}

#[tokio::test]
async fn another_device_cannot_use_the_tokens() {
    let src = tempfile::tempdir().unwrap();
    write(&src.path().join("a.txt"), b"payload");
    let rx = TestReceiver::start(None).await;
    let addr = rx.addr();
    let _handle = rx.answer_offers(true, is_finished);
    let alice = Identity::generate().unwrap();
    let mallory = Identity::generate().unwrap();
    let mut conn = connect(&alice, addr, None).await.unwrap();
    let accepted = conn.offer(&offer("a.txt", None, 7)).await.unwrap();

    let mut stolen = connect(&mallory, addr, None).await.unwrap();
    let result = stolen
        .upload(
            &accepted.session,
            "1",
            &accepted.tokens["1"],
            &src.path().join("a.txt"),
            7,
            Arc::new(|_| {}),
        )
        .await;
    assert!(matches!(result, Err(Error::Declined)), "{result:?}");

    // The right device with a wrong token is refused too.
    let result = conn
        .upload(
            &accepted.session,
            "1",
            "00000000000000000000000000000000",
            &src.path().join("a.txt"),
            7,
            Arc::new(|_| {}),
        )
        .await;
    assert!(result.is_err(), "{result:?}");
}

#[tokio::test]
async fn second_sender_gets_busy_while_an_offer_waits() {
    let mut rx = TestReceiver::start(None).await;
    let addr = rx.addr();
    let first_id = Identity::generate().unwrap();
    let second_id = Identity::generate().unwrap();
    let mut first = connect(&first_id, addr, None).await.unwrap();
    let pending = tokio::spawn(async move { first.offer(&offer("a.txt", None, 1)).await });

    let ReceiverEvent::Offer(incoming) = timeout(WAIT, rx.events.recv()).await.unwrap().unwrap()
    else {
        panic!("expected an offer");
    };
    assert_eq!(incoming.sender.name, "Raw client");
    assert_eq!(incoming.total_size(), 1);

    let mut second = connect(&second_id, addr, None).await.unwrap();
    let result = second.offer(&offer("b.txt", None, 1)).await;
    assert!(matches!(result, Err(Error::Busy)), "{result:?}");

    incoming.decline();
    let result = pending.await.unwrap();
    assert!(matches!(result, Err(Error::Declined)), "{result:?}");
}

#[tokio::test]
async fn sender_leaving_withdraws_its_offer() {
    let mut rx = TestReceiver::start(None).await;
    let addr = rx.addr();
    let identity = Identity::generate().unwrap();
    let mut conn = connect(&identity, addr, None).await.unwrap();
    let pending = tokio::spawn(async move { conn.offer(&offer("a.txt", None, 1)).await });
    let Some(ReceiverEvent::Offer(_incoming)) = timeout(WAIT, rx.events.recv()).await.unwrap()
    else {
        panic!("expected an offer");
    };
    pending.abort(); // Drops the connection.

    let event = timeout(WAIT, rx.events.recv()).await.unwrap().unwrap();
    assert!(
        matches!(event, ReceiverEvent::Cancelled { by_peer: true, .. }),
        "{event:?}"
    );
    // The receiver is free again.
    let mut again = connect(&identity, addr, None).await.unwrap();
    let next = tokio::spawn(async move { again.offer(&offer("a.txt", None, 1)).await });
    let event = timeout(WAIT, rx.events.recv()).await.unwrap().unwrap();
    let ReceiverEvent::Offer(incoming) = event else {
        panic!("expected an offer, got {event:?}");
    };
    incoming.decline();
    assert!(matches!(next.await.unwrap(), Err(Error::Declined)));
}

#[tokio::test]
async fn sender_cancel_cleans_up_partial_files() {
    let src = tempfile::tempdir().unwrap();
    let big: PathBuf = src.path().join("big.bin");
    write(&big, &pattern(64 * 1024 * 1024, 3));
    let files = collect_files(std::slice::from_ref(&big)).unwrap();

    let mut rx = TestReceiver::start(None).await;
    let addr = rx.addr();
    let (identity, options) = sender();
    let cancel = CancellationToken::new();
    let (tx, mut send_events) = mpsc::unbounded_channel();
    let sending = tokio::spawn(send_files(
        identity,
        addr,
        None,
        files,
        options,
        tx,
        cancel.clone(),
    ));

    // Accept, wait for the first bytes to land, then cancel from the sender.
    let mut cancelled_by_peer = false;
    let result = timeout(WAIT, async {
        let mut cancelled = false;
        loop {
            tokio::select! {
                Some(event) = rx.events.recv() => match event {
                    ReceiverEvent::Offer(offer) => offer.accept(),
                    ReceiverEvent::Cancelled { by_peer, .. } => {
                        cancelled_by_peer = by_peer;
                        break;
                    }
                    _ => {}
                },
                Some(event) = send_events.recv(), if !cancelled => {
                    if matches!(event, SendEvent::Progress { .. }) {
                        cancel.cancel();
                        cancelled = true;
                    }
                }
            }
        }
        sending.await.unwrap()
    })
    .await
    .unwrap();
    assert!(matches!(result, Err(Error::Cancelled)), "{result:?}");
    assert!(cancelled_by_peer);

    // The partial file disappears once the upload handler notices.
    timeout(WAIT, async {
        while !tree(rx.dir.path()).is_empty() {
            tokio::time::sleep(Duration::from_millis(50)).await;
        }
    })
    .await
    .unwrap_or_else(|_| panic!("left behind: {:?}", tree(rx.dir.path())));
}

#[tokio::test]
async fn subnet_scan_finds_only_way2go_devices() {
    let rx = TestReceiver::start(None).await;
    let closed = std::net::TcpListener::bind("127.0.0.1:0")
        .unwrap()
        .local_addr()
        .unwrap();
    let identity = Identity::generate().unwrap();
    let hits = way2go_core::scan::scan(
        &identity,
        vec![closed, rx.addr()],
        Duration::from_secs(5),
        8,
    )
    .await;
    assert_eq!(hits.len(), 1);
    assert_eq!(hits[0].addr, rx.addr());
    assert_eq!(hits[0].fingerprint, rx.fingerprint);
    assert_eq!(hits[0].info.device.name, "Receiver PC");
}

#[tokio::test]
async fn pairing_link_pins_the_first_connection() {
    let rx = TestReceiver::start(None).await;
    let SocketAddr::V4(addr) = rx.addr() else {
        unreachable!()
    };
    let link = way2go_core::uri::PairingUri {
        addr,
        fingerprint: rx.fingerprint,
    }
    .to_string();
    let parsed: way2go_core::uri::PairingUri = link.parse().unwrap();
    let identity = Identity::generate().unwrap();
    let conn = connect(&identity, parsed.socket_addr(), Some(parsed.fingerprint))
        .await
        .unwrap();
    assert_eq!(conn.peer().peer_fingerprint, rx.fingerprint);
}

#[tokio::test]
async fn offer_too_big_for_the_disk_is_refused_before_asking() {
    let rx = TestReceiver::start(None).await;
    let identity = Identity::generate().unwrap();
    let mut conn = connect(&identity, rx.addr(), Some(rx.fingerprint))
        .await
        .unwrap();
    let result = conn.offer(&offer("huge.bin", None, u64::MAX / 2)).await;
    assert!(
        matches!(result, Err(Error::InsufficientStorage)),
        "{result:?}"
    );
    let mut events = rx.events;
    assert!(events.try_recv().is_err(), "the user was asked");
}

#[tokio::test]
async fn upload_larger_than_offered_is_refused() {
    let src = tempfile::tempdir().unwrap();
    write(&src.path().join("a.txt"), b"payload!");
    let rx = TestReceiver::start(None).await;
    let addr = rx.addr();
    let handle = rx.answer_offers(true, is_finished);
    let identity = Identity::generate().unwrap();
    let mut conn = connect(&identity, addr, None).await.unwrap();
    let accepted = conn.offer(&offer("a.txt", None, 7)).await.unwrap();
    let result = conn
        .upload(
            &accepted.session,
            "1",
            &accepted.tokens["1"],
            &src.path().join("a.txt"),
            8,
            Arc::new(|_| {}),
        )
        .await;
    assert!(
        matches!(&result, Err(Error::Protocol(m)) if m.contains("413")),
        "{result:?}"
    );
    let (rx, _) = timeout(WAIT, handle).await.unwrap().unwrap();
    assert_eq!(tree(rx.dir.path()), Vec::<String>::new());
}

#[tokio::test]
async fn missing_save_folder_is_recreated() {
    let src = tempfile::tempdir().unwrap();
    write(&src.path().join("a.txt"), b"data");
    let rx = TestReceiver::start(None).await;
    std::fs::remove_dir(rx.dir.path()).unwrap();
    let addr = rx.addr();
    let handle = rx.answer_offers(true, is_finished);
    let (identity, options) = sender();
    let files = collect_files(&[src.path().join("a.txt")]).unwrap();
    send(identity, addr, None, files, options).await.0.unwrap();
    let (rx, _) = timeout(WAIT, handle).await.unwrap().unwrap();
    assert_eq!(std::fs::read(rx.dir.path().join("a.txt")).unwrap(), b"data");
}

#[tokio::test]
async fn stale_partial_files_are_swept_on_start() {
    let dir = tempfile::tempdir().unwrap();
    let old = dir.path().join("Trip/old.mp4.way2go-part");
    let fresh = dir.path().join("fresh.bin.way2go-part");
    write(&old, b"left by a crash");
    write(&fresh, b"maybe still in use");
    write(&dir.path().join("keep.txt"), b"mine");
    std::fs::File::options()
        .write(true)
        .open(&old)
        .unwrap()
        .set_modified(std::time::SystemTime::now() - Duration::from_secs(2 * 3600))
        .unwrap();
    let rx = TestReceiver::start_in(dir, None).await;
    timeout(WAIT, async {
        while old.exists() {
            tokio::time::sleep(Duration::from_millis(20)).await;
        }
    })
    .await
    .expect("stale part was not removed");
    assert!(fresh.exists());
    assert_eq!(tree(rx.dir.path()), ["fresh.bin.way2go-part", "keep.txt"]);
}

/// Sends `Trip/a.txt` to a receiver whose save folder holds a link named `Trip` pointing
/// outside it, made by `plant`. Nothing may land outside.
async fn planted_link_is_not_followed(plant: fn(&Path, &Path)) {
    let src = tempfile::tempdir().unwrap();
    write(&src.path().join("Trip/a.txt"), b"data");
    let outside = tempfile::tempdir().unwrap();
    let rx = TestReceiver::start(None).await;
    plant(&rx.dir.path().join("Trip"), outside.path());
    let addr = rx.addr();
    let handle = rx.answer_offers(true, is_finished);
    let (identity, options) = sender();
    let files = collect_files(&[src.path().join("Trip")]).unwrap();
    let (result, _) = send(identity, addr, None, files, options).await;
    assert!(result.is_err(), "{result:?}");
    let (_rx, log) = timeout(WAIT, handle).await.unwrap().unwrap();
    assert!(log.iter().any(|l| l.starts_with("FileFailed")), "{log:#?}");
    assert_eq!(tree(outside.path()), Vec::<String>::new());
}

#[cfg(unix)]
#[tokio::test]
async fn planted_symlink_in_save_folder_is_not_followed() {
    planted_link_is_not_followed(|link, target| {
        std::os::unix::fs::symlink(target, link).unwrap();
    })
    .await;
}

#[cfg(windows)]
#[tokio::test]
async fn planted_junction_in_save_folder_is_not_followed() {
    planted_link_is_not_followed(|link, target| {
        // Junctions need no special rights, unlike symbolic links.
        let status = std::process::Command::new("cmd")
            .args(["/C", "mklink", "/J"])
            .arg(link)
            .arg(target)
            .stdout(std::process::Stdio::null())
            .status()
            .unwrap();
        assert!(status.success());
    })
    .await;
}
