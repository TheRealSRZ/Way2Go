//! Full encrypted transfers between two instances on 127.0.0.1, as Phase 1 requires.

use std::net::{Ipv4Addr, SocketAddr};
use std::path::{Path, PathBuf};
use std::sync::Arc;
use std::time::Duration;

use tokio::sync::mpsc::{self, UnboundedReceiver};
use tokio::time::timeout;
use tokio_util::sync::CancellationToken;
use way2go_core::transfer::{
    FileOffer, IncomingOffer, OfferRequest, OutgoingFile, collect_files, connect,
};
use way2go_core::{
    DeviceInfo, DeviceType, Error, Fingerprint, Identity, Receiver, ReceiverConfig, ReceiverEvent,
    Recipient, SendEvent, SendOptions, send_files,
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
        Self::start_with(dir, |config| config.pin = pin.map(str::to_owned)).await
    }

    /// Starts a receiver with adjusted settings.
    async fn start_with(dir: tempfile::TempDir, adjust: impl FnOnce(&mut ReceiverConfig)) -> Self {
        let identity = Arc::new(Identity::generate().unwrap());
        let fingerprint = identity.fingerprint();
        let mut config = ReceiverConfig::new(
            DeviceInfo::new("Receiver PC", DeviceType::Desktop),
            dir.path(),
        );
        adjust(&mut config);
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

/// The next event, which must be an offer.
async fn next_offer(rx: &mut TestReceiver) -> IncomingOffer {
    let event = timeout(WAIT, rx.events.recv()).await.unwrap().unwrap();
    let ReceiverEvent::Offer(offer) = event else {
        panic!("expected an offer, got {event:?}");
    };
    offer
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
    receiver: Fingerprint,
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
            Recipient::Verified(receiver),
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
    let (result, events) = send(identity, addr, receiver_fp, files, options).await;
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
    let (addr, receiver) = (rx.addr(), rx.fingerprint);
    let handle = rx.answer_offers(true, is_finished);
    let (identity, options) = sender();
    let files = collect_files(&[src.path().join("a.txt")]).unwrap();
    send(identity, addr, receiver, files, options)
        .await
        .0
        .unwrap();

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
    let (addr, receiver) = (rx.addr(), rx.fingerprint);
    let handle = rx.answer_offers(false, |e| matches!(e, ReceiverEvent::Offer(_)));
    let (identity, options) = sender();
    let files = collect_files(&[src.path().join("a.txt")]).unwrap();
    let (result, _) = send(identity, addr, receiver, files, options).await;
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
    let (addr, receiver) = (rx.addr(), rx.fingerprint);
    let handle = rx.answer_offers(true, is_finished);
    let (identity, mut options) = sender();

    let (result, _) = send(
        identity.clone(),
        addr,
        receiver,
        files.clone(),
        options.clone(),
    )
    .await;
    assert!(matches!(result, Err(Error::PinRequired)), "{result:?}");

    options.pin = Some("4821".into());
    send(
        identity.clone(),
        addr,
        receiver,
        files.clone(),
        options.clone(),
    )
    .await
    .0
    .unwrap();
    // Keep the receiver running for the next offers.
    let (_rx, _) = timeout(WAIT, handle).await.unwrap().unwrap();

    options.pin = Some("0000".into());
    for _ in 0..5 {
        let (result, _) = send(
            identity.clone(),
            addr,
            receiver,
            files.clone(),
            options.clone(),
        )
        .await;
        assert!(matches!(result, Err(Error::PinRequired)), "{result:?}");
    }
    options.pin = Some("4821".into());
    let (result, _) = send(identity, addr, receiver, files, options).await;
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
    let (result, _) = send(identity, rx.addr(), someone_else, files, options).await;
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
                modified: None,
            })
            .collect(),
        text: None,
        pin: None,
        features: Vec::new(),
    }
}

/// An offer from a sender that can resume.
fn resumable_offer(name: &str, size: u64) -> OfferRequest {
    OfferRequest {
        features: vec!["resume".into()],
        ..offer(name, None, size)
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

    let (addr, receiver) = (rx.addr(), rx.fingerprint);
    let handle = rx.answer_offers(true, is_finished);
    let (identity, mut options) = sender();
    let files = collect_files(&[src.path().join("a.txt")]).unwrap();
    let (result, _) = send(
        identity.clone(),
        addr,
        receiver,
        files.clone(),
        options.clone(),
    )
    .await;
    assert!(matches!(result, Err(Error::PinRequired)), "{result:?}");
    options.pin = Some("2468".into());
    send(identity, addr, receiver, files, options)
        .await
        .0
        .unwrap();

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
    let (addr, receiver) = (rx.addr(), rx.fingerprint);
    let (identity, options) = sender();
    let cancel = CancellationToken::new();
    let (tx, mut send_events) = mpsc::unbounded_channel();
    let sending = tokio::spawn(send_files(
        identity,
        addr,
        Recipient::Verified(receiver),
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
async fn sender_learns_about_missing_space_only_from_the_users_answer() {
    let mut rx = TestReceiver::start(None).await;
    let identity = Identity::generate().unwrap();
    for accept in [true, false] {
        let mut conn = connect(&identity, rx.addr(), Some(rx.fingerprint))
            .await
            .unwrap();
        let pending =
            tokio::spawn(async move { conn.offer(&offer("huge.bin", None, u64::MAX / 2)).await });
        let incoming = next_offer(&mut rx).await;
        assert!(!incoming.enough_space);
        assert!(!pending.is_finished(), "answered without the user");
        if accept {
            incoming.accept();
        } else {
            incoming.decline();
        }
        let result = pending.await.unwrap();
        assert!(
            matches!(result, Err(Error::InsufficientStorage)),
            "{result:?}"
        );
    }
    assert_eq!(tree(rx.dir.path()), Vec::<String>::new());
}

#[tokio::test]
async fn upload_larger_than_offered_is_refused() {
    let src = tempfile::tempdir().unwrap();
    write(&src.path().join("a.txt"), b"payload!");
    let rx = TestReceiver::start(None).await;
    let dir = rx.dir.path().to_path_buf();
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
    // HTTP/1.1 bodies end at `Content-Length`, so the receiver refuses the request up front;
    // it also stops writing at the offered size for bodies without one.
    assert!(
        matches!(&result, Err(Error::Protocol(m)) if m.contains("400")),
        "{result:?}"
    );
    assert_eq!(tree(&dir), Vec::<String>::new());
    // The refusal wrote nothing and the file can still be sent properly.
    write(&src.path().join("b.txt"), b"payload");
    let mut conn = connect(&identity, addr, None).await.unwrap();
    let sha = conn
        .upload(
            &accepted.session,
            "1",
            &accepted.tokens["1"],
            &src.path().join("b.txt"),
            7,
            Arc::new(|_| {}),
        )
        .await
        .unwrap();
    conn.complete(&accepted.session, "1", sha).await.unwrap();
    let (rx, _) = timeout(WAIT, handle).await.unwrap().unwrap();
    assert_eq!(tree(rx.dir.path()), ["a.txt"]);
}

#[tokio::test]
async fn missing_save_folder_is_recreated() {
    let src = tempfile::tempdir().unwrap();
    write(&src.path().join("a.txt"), b"data");
    let rx = TestReceiver::start(None).await;
    std::fs::remove_dir(rx.dir.path()).unwrap();
    let (addr, receiver) = (rx.addr(), rx.fingerprint);
    let handle = rx.answer_offers(true, is_finished);
    let (identity, options) = sender();
    let files = collect_files(&[src.path().join("a.txt")]).unwrap();
    send(identity, addr, receiver, files, options)
        .await
        .0
        .unwrap();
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
/// Downloads is the save folder and holds the unzipped app. A sender names its folder like the
/// app's, to get a library next to the program, where Windows would load it.
#[tokio::test]
async fn received_folders_never_merge_into_the_programs_own() {
    let downloads = tempfile::tempdir().unwrap();
    let app = downloads.path().join("Way2Go-windows-x64-portable");
    write(&app.join("way2go.exe"), b"program");

    let src = tempfile::tempdir().unwrap();
    let folder = src.path().join("Way2Go-windows-x64-portable");
    write(&folder.join("dwmapi.dll"), b"library");
    write(&folder.join("data/x.dll"), b"library");
    write(&src.path().join("photo.jpg"), b"photo");
    let files = collect_files(&[folder, src.path().join("photo.jpg")]).unwrap();

    let protected = app.clone();
    let rx = TestReceiver::start_with(downloads, |c| c.protected_dirs = vec![protected]).await;
    let (addr, receiver_fp) = (rx.addr(), rx.fingerprint);
    // All three files travel in one batch, so each gets its own outcome and the session finishes.
    let handle = rx.answer_offers(true, is_ending);
    let (identity, options) = sender();
    let (result, _) = send(identity, addr, receiver_fp, files, options).await;
    assert!(result.is_err());

    let (rx, log) = timeout(WAIT, handle).await.unwrap().unwrap();
    assert!(log.iter().any(|e| e.contains("runs from")), "{log:?}");
    assert_eq!(tree(&app), ["way2go.exe"]);
    assert!(rx.dir.path().join("photo.jpg").exists());
    drop(rx);
}

async fn planted_link_is_not_followed(plant: fn(&Path, &Path)) {
    let src = tempfile::tempdir().unwrap();
    write(&src.path().join("Trip/a.txt"), b"data");
    let outside = tempfile::tempdir().unwrap();
    let rx = TestReceiver::start(None).await;
    plant(&rx.dir.path().join("Trip"), outside.path());
    let (addr, receiver) = (rx.addr(), rx.fingerprint);
    let handle = rx.answer_offers(true, is_finished);
    let (identity, options) = sender();
    let files = collect_files(&[src.path().join("Trip")]).unwrap();
    let (result, _) = send(identity, addr, receiver, files, options).await;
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

// ---------------------------------------------------------------------------------------------
// Resume
// ---------------------------------------------------------------------------------------------

/// What the test relay does to the first connection that carries more than its threshold.
#[derive(Clone, Copy, PartialEq, Eq)]
enum Fault {
    /// Close it, then relay later connections normally.
    Cut,
    /// Close it and stop accepting: the receiver is gone.
    CutAndVanish,
    /// Stop forwarding but keep it open, as when Wi-Fi drops without a reset.
    Freeze,
}

/// A TCP relay to `target` that breaks the connection on which the client's bytes, counted over
/// all connections, exceed `budget` (once). TLS runs end to end through it, so it can only
/// disturb, never read. Returns its address and the budget, which a test may reset.
async fn relay(
    target: SocketAddr,
    budget: u64,
    fault: Fault,
) -> (SocketAddr, Arc<std::sync::atomic::AtomicU64>) {
    use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
    use tokio::io::{AsyncReadExt, AsyncWriteExt};

    let listener = tokio::net::TcpListener::bind((Ipv4Addr::LOCALHOST, 0))
        .await
        .unwrap();
    let addr = listener.local_addr().unwrap();
    let armed = Arc::new(AtomicBool::new(true));
    let budget = Arc::new(AtomicU64::new(budget));
    let left = budget.clone();
    let gone = Arc::new(tokio::sync::Notify::new());
    tokio::spawn(async move {
        loop {
            let (client, _) = tokio::select! {
                () = gone.notified() => return,
                accepted = listener.accept() => accepted.unwrap(),
            };
            let server = tokio::net::TcpStream::connect(target).await.unwrap();
            let (armed, gone, left) = (armed.clone(), gone.clone(), left.clone());
            tokio::spawn(async move {
                let (mut client_rx, mut client_tx) = client.into_split();
                let (mut server_rx, mut server_tx) = server.into_split();
                let back = tokio::spawn(async move {
                    let _ = tokio::io::copy(&mut server_rx, &mut client_tx).await;
                    client_tx
                });
                let mut buf = vec![0u8; 4 * 1024];
                while let Ok(n) = client_rx.read(&mut buf).await {
                    if n == 0 {
                        break;
                    }
                    // `try_update` replaces this from Rust 1.100, but the MSRV is 1.88.
                    #[allow(deprecated)]
                    let before = left
                        .fetch_update(Ordering::SeqCst, Ordering::SeqCst, |b| {
                            Some(b.saturating_sub(n as u64))
                        })
                        .unwrap();
                    if before <= n as u64 && armed.swap(false, Ordering::SeqCst) {
                        match fault {
                            Fault::Freeze => {
                                // Hold both sockets open without forwarding anything.
                                tokio::time::sleep(Duration::from_secs(120)).await;
                            }
                            Fault::Cut => {}
                            Fault::CutAndVanish => gone.notify_one(),
                        }
                        back.abort();
                        return;
                    }
                    if server_tx.write_all(&buf[..n]).await.is_err() {
                        break;
                    }
                }
                let _ = server_tx.shutdown().await;
                let _ = back.await;
            });
        }
    });
    (addr, budget)
}

fn is_ending(e: &ReceiverEvent) -> bool {
    matches!(
        e,
        ReceiverEvent::Finished { .. } | ReceiverEvent::Cancelled { .. }
    )
}

/// Sends one file of `len` bytes through a relay that breaks the upload with `fault`.
async fn send_through_fault(
    len: usize,
    fault: Fault,
    adjust: impl FnOnce(&mut ReceiverConfig),
    options: impl FnOnce(&mut SendOptions),
) -> (
    way2go_core::Result<way2go_core::Authenticated>,
    Vec<SendEvent>,
    Vec<String>,
    TestReceiver,
    Vec<u8>,
) {
    let src = tempfile::tempdir().unwrap();
    let data = pattern(len, 9);
    write(&src.path().join("movie.bin"), &data);
    let rx = TestReceiver::start_with(tempfile::tempdir().unwrap(), adjust).await;
    let fingerprint = rx.fingerprint;
    let (through, _) = relay(rx.addr(), 3 << 20, fault).await;
    let handle = rx.answer_offers(true, is_ending);
    let (identity, mut opts) = sender();
    options(&mut opts);
    let files = collect_files(&[src.path().join("movie.bin")]).unwrap();
    let (result, events) = send(identity, through, fingerprint, files, opts).await;
    let (rx, log) = timeout(WAIT, handle).await.unwrap().unwrap();
    (result, events, log, rx, data)
}

fn reconnects(events: &[SendEvent]) -> usize {
    events
        .iter()
        .filter(|e| matches!(e, SendEvent::Reconnecting { .. }))
        .count()
}

#[tokio::test]
async fn dropped_upload_resumes_and_verifies() {
    let (result, events, log, rx, data) =
        send_through_fault(8 << 20, Fault::Cut, |_| {}, |_| {}).await;
    result.unwrap();
    assert!(reconnects(&events) >= 1, "{events:?}");
    let interrupted = log.iter().position(|l| l.starts_with("Interrupted"));
    let resumed = log.iter().position(|l| l.starts_with("Resumed"));
    assert!(interrupted.is_some(), "{log:#?}");
    // The receiving app learns that the sender came back, before the file is saved.
    assert!(resumed > interrupted, "{log:#?}");
    assert!(
        resumed < log.iter().position(|l| l.starts_with("FileReceived")),
        "{log:#?}"
    );
    assert!(!log.iter().any(|l| l.starts_with("FileFailed")), "{log:#?}");
    assert_eq!(tree(rx.dir.path()), ["movie.bin"]);
    assert_eq!(
        std::fs::read(rx.dir.path().join("movie.bin")).unwrap(),
        data
    );
}

#[tokio::test]
async fn silently_dead_connection_is_replaced_by_the_resume() {
    // The receiver would wait 30 seconds before noticing; the sender's resume check stops the
    // stale upload at once.
    let (result, events, log, rx, data) = send_through_fault(
        8 << 20,
        Fault::Freeze,
        |_| {},
        |o| o.stall_timeout = Duration::from_secs(2),
    )
    .await;
    result.unwrap();
    assert!(reconnects(&events) >= 1, "{events:?}");
    assert!(log.iter().any(|l| l.starts_with("Interrupted")), "{log:#?}");
    assert_eq!(
        std::fs::read(rx.dir.path().join("movie.bin")).unwrap(),
        data
    );
}

#[tokio::test]
async fn receiver_without_resume_fails_like_v0_1() {
    let (result, events, log, rx, _) =
        send_through_fault(8 << 20, Fault::Cut, |c| c.resume = false, |_| {}).await;
    assert!(result.is_err(), "{result:?}");
    assert_eq!(reconnects(&events), 0, "{events:?}");
    assert!(log.iter().any(|l| l.starts_with("FileFailed")), "{log:#?}");
    assert_eq!(tree(rx.dir.path()), Vec::<String>::new());
}

#[tokio::test]
async fn retries_are_bounded_and_end_cleanly() {
    let started = std::time::Instant::now();
    let (result, events, _, _, _) = send_through_fault(
        8 << 20,
        Fault::CutAndVanish,
        // Ends the abandoned session soon, so the test sees the receiver settle.
        |c| c.resume_window = Duration::from_secs(1),
        |o| o.retries = 2,
    )
    .await;
    assert!(result.is_err(), "{result:?}");
    assert_eq!(reconnects(&events), 2, "{events:?}");
    assert!(started.elapsed() < WAIT);
}

#[tokio::test]
async fn cancel_works_while_retrying() {
    let src = tempfile::tempdir().unwrap();
    write(&src.path().join("movie.bin"), &pattern(8 << 20, 2));
    let rx = TestReceiver::start(None).await;
    let receiver = rx.fingerprint;
    let (through, _) = relay(rx.addr(), 3 << 20, Fault::CutAndVanish).await;
    let _handle = rx.answer_offers(true, is_ending);
    let (identity, options) = sender();
    let files = collect_files(&[src.path().join("movie.bin")]).unwrap();
    let cancel = CancellationToken::new();
    let (tx, mut events) = mpsc::unbounded_channel();
    let sending = tokio::spawn(send_files(
        identity,
        through,
        Recipient::Verified(receiver),
        files,
        options,
        tx,
        cancel.clone(),
    ));
    timeout(WAIT, async {
        while let Some(event) = events.recv().await {
            if matches!(event, SendEvent::Reconnecting { .. }) {
                break;
            }
        }
    })
    .await
    .expect("no retry");
    cancel.cancel();
    let result = timeout(Duration::from_secs(10), sending)
        .await
        .expect("cancel did not stop the retries")
        .unwrap();
    assert!(matches!(result, Err(Error::Cancelled)), "{result:?}");
}

/// A receiver that accepted a resumable offer of `len` bytes whose upload was cut off after
/// about `cut` bytes.
struct Interrupted {
    rx: TestReceiver,
    sender: Identity,
    session: String,
    token: String,
    full: PathBuf,
    data: Vec<u8>,
    _src: tempfile::TempDir,
}

impl Interrupted {
    async fn new(len: usize, cut: u64, adjust: impl FnOnce(&mut ReceiverConfig)) -> Self {
        let src = tempfile::tempdir().unwrap();
        let data = pattern(len, 5);
        let full = src.path().join("full.bin");
        write(&full, &data);
        let mut rx = TestReceiver::start_with(tempfile::tempdir().unwrap(), adjust).await;
        let (through, budget) = relay(rx.addr(), u64::MAX, Fault::Cut).await;
        let sender = Identity::generate().unwrap();
        let mut conn = connect(&sender, through, Some(rx.fingerprint))
            .await
            .unwrap();
        let pending = tokio::spawn(async move {
            let accepted = conn.offer(&resumable_offer("a.bin", len as u64)).await;
            (conn, accepted)
        });
        let Some(ReceiverEvent::Offer(incoming)) = timeout(WAIT, rx.events.recv()).await.unwrap()
        else {
            panic!("expected an offer");
        };
        incoming.accept();
        let (mut conn, accepted) = pending.await.unwrap();
        let accepted = accepted.unwrap();
        assert_eq!(accepted.features, ["resume"]);
        let session = accepted.session.clone();
        let token = accepted.tokens["1"].clone();
        budget.store(cut, std::sync::atomic::Ordering::SeqCst);
        let result = conn
            .upload(&session, "1", &token, &full, len as u64, Arc::new(|_| {}))
            .await;
        assert!(result.is_err(), "{result:?}");
        Self {
            rx,
            sender,
            session,
            token,
            full,
            data,
            _src: src,
        }
    }

    async fn conn(&self) -> way2go_core::transfer::Connection {
        connect(&self.sender, self.rx.addr(), Some(self.rx.fingerprint))
            .await
            .unwrap()
    }

    /// Gives the receiver a moment to notice the cut. If it dropped the request before reading
    /// any of it, the file is simply still pending, which a resume handles the same way.
    async fn settle(&mut self) {
        let _ = timeout(Duration::from_secs(2), self.wait_interrupted()).await;
    }

    /// Waits for the receiver to report the interruption.
    async fn wait_interrupted(&mut self) {
        timeout(WAIT, async {
            loop {
                match self.rx.events.recv().await.unwrap() {
                    ReceiverEvent::Interrupted { .. } => return,
                    ReceiverEvent::FileFailed { error, .. } => panic!("file failed: {error}"),
                    _ => {}
                }
            }
        })
        .await
        .expect("no interruption");
    }

    fn part(&self) -> PathBuf {
        self.rx.dir.path().join("a.bin.way2go-part")
    }
}

#[tokio::test]
async fn resume_checks_offset_token_and_device() {
    let mut t = Interrupted::new(60_000, 20_000, |_| {}).await;
    t.settle().await;
    let mut conn = t.conn().await;
    let status = conn.upload_status(&t.session, "1", &t.token).await.unwrap();
    assert!(status.bytes <= 20_000 && !status.complete, "{status:?}");

    // Wrong token, for the check and for the upload.
    let wrong = "00000000000000000000000000000000";
    let result = t.conn().await.upload_status(&t.session, "1", wrong).await;
    assert!(matches!(result, Err(Error::Declined)), "{result:?}");
    let result = t
        .conn()
        .await
        .upload_from(
            &t.session,
            "1",
            wrong,
            &t.full,
            60_000,
            status.bytes,
            Arc::new(|_| {}),
        )
        .await;
    assert!(matches!(result, Err(Error::Declined)), "{result:?}");

    // Another device, even with the right token.
    let mallory = Identity::generate().unwrap();
    let mut stolen = connect(&mallory, t.rx.addr(), Some(t.rx.fingerprint))
        .await
        .unwrap();
    let result = stolen.upload_status(&t.session, "1", &t.token).await;
    assert!(matches!(result, Err(Error::Declined)), "{result:?}");
    let result = stolen
        .upload_from(
            &t.session,
            "1",
            &t.token,
            &t.full,
            60_000,
            status.bytes,
            Arc::new(|_| {}),
        )
        .await;
    assert!(matches!(result, Err(Error::Declined)), "{result:?}");

    // Wrong offsets, behind and ahead of what the receiver holds.
    for offset in [status.bytes + 1, status.bytes.saturating_sub(1)] {
        if offset == status.bytes {
            continue;
        }
        let result = t
            .conn()
            .await
            .upload_from(
                &t.session,
                "1",
                &t.token,
                &t.full,
                60_000,
                offset,
                Arc::new(|_| {}),
            )
            .await;
        assert!(
            matches!(&result, Err(Error::Protocol(m)) if m.contains("416")),
            "{offset}: {result:?}"
        );
    }

    // The data survived the refusals; the right resume completes the file.
    let sha = conn
        .upload_from(
            &t.session,
            "1",
            &t.token,
            &t.full,
            60_000,
            status.bytes,
            Arc::new(|_| {}),
        )
        .await
        .unwrap();
    conn.complete(&t.session, "1", sha).await.unwrap();
    assert_eq!(
        std::fs::read(t.rx.dir.path().join("a.bin")).unwrap(),
        t.data
    );
    assert!(!t.part().exists());

    // A repeated `complete` whose answer was lost succeeds, and a resume check reports the file
    // as complete, even though the session has ended.
    let mut again = t.conn().await;
    again.complete(&t.session, "1", sha).await.unwrap();
    let status = again
        .upload_status(&t.session, "1", &t.token)
        .await
        .unwrap();
    assert_eq!((status.bytes, status.complete), (60_000, true));
    let mut wrong_sha = sha;
    wrong_sha[0] ^= 1;
    assert!(again.complete(&t.session, "1", wrong_sha).await.is_err());
}

#[tokio::test]
async fn corrupted_part_is_caught_by_the_hash_check() {
    let mut t = Interrupted::new(2 << 20, 1 << 20, |_| {}).await;
    t.wait_interrupted().await;
    let mut conn = t.conn().await;
    let status = conn.upload_status(&t.session, "1", &t.token).await.unwrap();
    assert!(status.bytes > 0, "nothing arrived before the interruption");
    // Something changes the kept bytes on disk before the sender resumes.
    let mut kept = std::fs::read(t.part()).unwrap();
    kept[0] ^= 0xFF;
    std::fs::write(t.part(), &kept).unwrap();

    let sha = conn
        .upload_from(
            &t.session,
            "1",
            &t.token,
            &t.full,
            2 << 20,
            status.bytes,
            Arc::new(|_| {}),
        )
        .await
        .unwrap();
    let result = conn.complete(&t.session, "1", sha).await;
    assert!(matches!(result, Err(Error::HashMismatch)), "{result:?}");
    assert_eq!(tree(t.rx.dir.path()), Vec::<String>::new());
}

#[tokio::test]
async fn resume_after_the_window_is_refused() {
    let mut t = Interrupted::new(60_000, 20_000, |c| {
        c.resume_window = Duration::from_millis(500);
    })
    .await;
    t.settle().await;
    tokio::time::sleep(Duration::from_millis(800)).await;
    let result = t
        .conn()
        .await
        .upload_status(&t.session, "1", &t.token)
        .await;
    assert!(matches!(result, Err(Error::Cancelled)), "{result:?}");
    let event = timeout(WAIT, t.rx.events.recv()).await.unwrap().unwrap();
    assert!(
        matches!(event, ReceiverEvent::Cancelled { by_peer: true, .. }),
        "{event:?}"
    );
    assert_eq!(tree(t.rx.dir.path()), Vec::<String>::new());
}

#[tokio::test]
async fn same_sender_may_start_over_after_an_interruption() {
    let mut t = Interrupted::new(2 << 20, 1 << 20, |_| {}).await;
    t.wait_interrupted().await;

    // Declining the new offer leaves the interrupted transfer as it was.
    let mut conn = t.conn().await;
    let pending = tokio::spawn(async move { conn.offer(&resumable_offer("b.bin", 1)).await });
    next_offer(&mut t.rx).await.decline();
    assert!(matches!(pending.await.unwrap(), Err(Error::Declined)));
    assert!(t.part().exists(), "the kept data was thrown away");

    // Accepting it gives the old transfer up.
    let mut conn = t.conn().await;
    let pending = tokio::spawn(async move { conn.offer(&resumable_offer("b.bin", 1)).await });
    next_offer(&mut t.rx).await.accept();
    pending.await.unwrap().unwrap();
    let event = timeout(WAIT, t.rx.events.recv()).await.unwrap().unwrap();
    assert!(
        matches!(event, ReceiverEvent::Cancelled { by_peer: true, .. }),
        "{event:?}"
    );
    assert!(!t.part().exists());

    // Another device still gets "busy" while a session waits for its sender.
    let mut t = Interrupted::new(2 << 20, 1 << 20, |_| {}).await;
    t.wait_interrupted().await;
    let other = Identity::generate().unwrap();
    let mut conn = connect(&other, t.rx.addr(), None).await.unwrap();
    let result = conn.offer(&resumable_offer("c.bin", 1)).await;
    assert!(matches!(result, Err(Error::Busy)), "{result:?}");
}

#[tokio::test]
async fn sender_without_resume_gets_v0_1_behaviour() {
    let src = tempfile::tempdir().unwrap();
    let data = pattern(60_000, 4);
    write(&src.path().join("full.bin"), &data);
    let rx = TestReceiver::start(None).await;
    let addr = rx.addr();
    let handle = rx.answer_offers(true, is_finished);
    let identity = Identity::generate().unwrap();
    let mut conn = connect(&identity, addr, None).await.unwrap();

    // No `features` in the offer, so none in the answer.
    let accepted = conn
        .offer(&offer_many(&[
            ("a.bin", None, 60_000),
            ("b.bin", None, 60_000),
        ]))
        .await
        .unwrap();
    assert_eq!(accepted.features, [] as [std::string::String; 0]);
    let sha = conn
        .upload(
            &accepted.session,
            "1",
            &accepted.tokens["1"],
            &src.path().join("full.bin"),
            60_000,
            Arc::new(|_| {}),
        )
        .await
        .unwrap();
    conn.complete(&accepted.session, "1", sha).await.unwrap();

    // An interrupted upload fails the file at once and deletes its data, as in v0.1.
    let (through, budget) = relay(addr, u64::MAX, Fault::Cut).await;
    let mut cut = connect(&identity, through, None).await.unwrap();
    // Cut well past the first TLS record (up to about 16 KiB): if the cut came inside the record
    // that carries the request head, the receiver could not decrypt it and would never learn
    // that an upload had started at all.
    budget.store(40_000, std::sync::atomic::Ordering::SeqCst);
    let result = cut
        .upload(
            &accepted.session,
            "2",
            &accepted.tokens["2"],
            &src.path().join("full.bin"),
            60_000,
            Arc::new(|_| {}),
        )
        .await;
    assert!(result.is_err());
    let (rx, log) = timeout(WAIT, handle).await.unwrap().unwrap();
    assert!(log.iter().any(|l| l.starts_with("FileFailed")), "{log:#?}");
    assert!(
        !log.iter().any(|l| l.starts_with("Interrupted")),
        "{log:#?}"
    );
    assert_eq!(tree(rx.dir.path()), ["a.bin"]);
    assert_eq!(std::fs::read(rx.dir.path().join("a.bin")).unwrap(), data);
}

#[tokio::test]
async fn info_advertises_features() {
    let rx = TestReceiver::start(None).await;
    let identity = Identity::generate().unwrap();
    let info = connect(&identity, rx.addr(), None)
        .await
        .unwrap()
        .info()
        .await
        .unwrap();
    assert_eq!(info.features, ["verify", "text", "resume", "batch", "skip"]);
}

/// Waits until nothing is left in `dir`: partial files are deleted by the upload handler once it
/// notices the cancel.
async fn wait_empty(dir: &Path) {
    timeout(WAIT, async {
        while !tree(dir).is_empty() {
            tokio::time::sleep(Duration::from_millis(50)).await;
        }
    })
    .await
    .unwrap_or_else(|_| panic!("left behind: {:?}", tree(dir)));
}

/// Starts a large upload, accepts it and returns once bytes have landed on disk.
async fn upload_under_way(
    rx: &mut TestReceiver,
) -> (
    String,
    tokio::task::JoinHandle<way2go_core::Result<way2go_core::Authenticated>>,
    tempfile::TempDir,
) {
    let src = tempfile::tempdir().unwrap();
    let big = src.path().join("big.bin");
    write(&big, &pattern(64 * 1024 * 1024, 3));
    let files = collect_files(std::slice::from_ref(&big)).unwrap();
    let (identity, options) = sender();
    let (tx, _send_events) = mpsc::unbounded_channel();
    let sending = tokio::spawn(send_files(
        identity,
        rx.addr(),
        Recipient::Verified(rx.fingerprint),
        files,
        options,
        tx,
        CancellationToken::new(),
    ));
    let session = timeout(WAIT, async {
        loop {
            match rx.events.recv().await.unwrap() {
                ReceiverEvent::Offer(offer) => offer.accept(),
                ReceiverEvent::Progress { session, .. } => return session,
                _ => {}
            }
        }
    })
    .await
    .expect("no bytes arrived");
    assert!(!tree(rx.dir.path()).is_empty(), "no partial file");
    (session, sending, src)
}

#[tokio::test]
async fn receiver_cancel_deletes_partial_files() {
    let mut rx = TestReceiver::start(None).await;
    let (session, sending, _src) = upload_under_way(&mut rx).await;
    assert!(rx.receiver.cancel(&session));
    let result = timeout(WAIT, sending).await.unwrap().unwrap();
    assert!(result.is_err(), "{result:?}");
    wait_empty(rx.dir.path()).await;
}

#[tokio::test]
async fn stopping_the_receiver_deletes_partial_files_and_says_so() {
    let mut rx = TestReceiver::start(None).await;
    let (session, sending, _src) = upload_under_way(&mut rx).await;
    let TestReceiver {
        receiver,
        mut events,
        dir,
        ..
    } = rx;
    drop(receiver);
    // The app hears that the transfer ended, so it does not show it as running forever.
    timeout(WAIT, async {
        loop {
            match events.recv().await {
                Some(ReceiverEvent::Cancelled {
                    session: s,
                    by_peer: false,
                }) if s == session => return,
                Some(_) => {}
                None => panic!("no cancel event"),
            }
        }
    })
    .await
    .unwrap();
    wait_empty(dir.path()).await;
    // The sender keeps trying to resume for a while; that is its business.
    sending.abort();
}

#[tokio::test]
async fn cancelling_an_interrupted_session_deletes_what_resume_kept() {
    // By the sender, which tells the receiver while it waits to resume...
    let mut t = Interrupted::new(2 << 20, 1 << 20, |_| {}).await;
    t.wait_interrupted().await;
    assert!(t.part().exists(), "resume should keep the partial file");
    t.conn().await.cancel(&t.session).await.unwrap();
    assert!(!t.part().exists());
    assert!(matches!(
        timeout(WAIT, t.rx.events.recv()).await.unwrap(),
        Some(ReceiverEvent::Cancelled { by_peer: true, .. })
    ));

    // ...by the receiver...
    let mut t = Interrupted::new(2 << 20, 1 << 20, |_| {}).await;
    t.wait_interrupted().await;
    assert!(t.rx.receiver.cancel(&t.session));
    assert!(!t.part().exists());

    // ...or by stopping the receiver.
    let mut t = Interrupted::new(2 << 20, 1 << 20, |_| {}).await;
    t.wait_interrupted().await;
    let part = t.part();
    let Interrupted { rx, .. } = t;
    let TestReceiver { receiver, dir, .. } = rx;
    drop(receiver);
    assert!(!part.exists());
    assert_eq!(tree(dir.path()), Vec::<String>::new());
}
