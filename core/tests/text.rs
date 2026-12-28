//! Sending text instead of files: what the receiver refuses, who gets the text and when, and that
//! nothing is left behind afterwards.

use std::collections::HashSet;
use std::net::{Ipv4Addr, SocketAddr};
use std::sync::Arc;
use std::time::Duration;

use tokio::io::{AsyncRead, AsyncReadExt, AsyncWriteExt};
use tokio::net::{TcpListener, TcpStream};
use tokio::sync::mpsc::{self, UnboundedReceiver};
use tokio::task::JoinHandle;
use tokio::time::timeout;
use tokio_rustls::{TlsAcceptor, TlsConnector};
use tokio_util::sync::CancellationToken;
use way2go_core::tls::{self, SessionCertificate};
use way2go_core::transfer::{
    FileOffer, IncomingOffer, MAX_TEXT_BYTES, OfferRequest, OfferText, OutgoingFile, connect,
};
use way2go_core::{
    Authenticated, CodeConfirmation, DeviceInfo, DeviceType, Error, Fingerprint, Identity,
    Receiver, ReceiverConfig, ReceiverEvent, Recipient, Result, SendEvent, SendOptions,
    authenticate_client, authenticate_server, send_files, send_text,
};

const WAIT: Duration = Duration::from_secs(20);
const SECRET: &str = "hunter2 \u{5bc6}\u{7801}\r\nline two\t\u{202E}!";

struct TestReceiver {
    receiver: Receiver,
    events: UnboundedReceiver<ReceiverEvent>,
    fingerprint: Fingerprint,
    dir: tempfile::TempDir,
}

impl TestReceiver {
    async fn start(adjust: impl FnOnce(&mut ReceiverConfig)) -> Self {
        let dir = tempfile::tempdir().unwrap();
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

    async fn next(&mut self) -> ReceiverEvent {
        timeout(WAIT, self.events.recv()).await.unwrap().unwrap()
    }

    async fn next_offer(&mut self) -> IncomingOffer {
        match self.next().await {
            ReceiverEvent::Offer(offer) => offer,
            other => panic!("expected an offer, got {other:?}"),
        }
    }

    fn nothing_happened(&mut self) -> bool {
        self.events.try_recv().is_err()
    }

    /// Sends `text` as a device that has verified this one.
    fn send(&self, text: &str) -> Sending {
        Sending::start(
            self.addr(),
            Recipient::Verified(self.fingerprint),
            text,
            None,
        )
    }
}

struct Sending {
    events: UnboundedReceiver<SendEvent>,
    cancel: CancellationToken,
    task: JoinHandle<Result<Authenticated>>,
}

impl Sending {
    fn start(addr: SocketAddr, to: Recipient, text: &str, pin: Option<&str>) -> Self {
        Self::start_as(Arc::new(Identity::generate().unwrap()), addr, to, text, pin)
    }

    fn start_as(
        identity: Arc<Identity>,
        addr: SocketAddr,
        to: Recipient,
        text: &str,
        pin: Option<&str>,
    ) -> Self {
        let mut options = SendOptions::new(DeviceInfo::new("Sender", DeviceType::Phone));
        options.pin = pin.map(str::to_owned);
        let (tx, events) = mpsc::unbounded_channel();
        let cancel = CancellationToken::new();
        let text = OfferText::try_from(text.to_owned()).unwrap();
        let task = tokio::spawn(send_text(
            identity,
            addr,
            to,
            text,
            options,
            tx,
            cancel.clone(),
        ));
        Self {
            events,
            cancel,
            task,
        }
    }

    async fn result(self) -> Result<Authenticated> {
        timeout(WAIT, self.task).await.unwrap().unwrap()
    }
}

fn unverified() -> (Recipient, CodeConfirmation) {
    let confirmation = CodeConfirmation::new();
    let to = Recipient::Unverified {
        listed: None,
        confirmation: confirmation.clone(),
    };
    (to, confirmation)
}

#[tokio::test]
async fn accepted_text_arrives_once_and_unchanged() {
    let mut rx = TestReceiver::start(|_| {}).await;
    let mut sending = rx.send(SECRET);
    let offer = rx.next_offer().await;
    assert_eq!(offer.text_chars, Some(SECRET.chars().count()));
    assert_eq!(offer.files.len(), 0);
    assert_eq!(offer.total_size(), 0);
    assert!(offer.enough_space);
    // Whoever logs the offer does not log the text.
    assert!(!format!("{offer:?}").contains("hunter2"));
    let session = offer.session.clone();
    let code = offer.verification_code.clone();
    offer.accept();

    let event = rx.next().await;
    assert!(!format!("{event:?}").contains("hunter2"));
    let ReceiverEvent::TextReceived { session: of, text } = event else {
        panic!("expected the text, got {event:?}")
    };
    assert_eq!(of, session);
    assert_eq!(text.as_str(), SECRET);

    assert!(matches!(
        sending.events.recv().await,
        Some(SendEvent::Connected(peer)) if peer.verification_code == code
    ));
    assert!(matches!(
        sending.events.recv().await,
        Some(SendEvent::Accepted { session: of }) if of == session
    ));
    let peer = sending.result().await.unwrap();
    assert_eq!(peer.peer_fingerprint, rx.fingerprint);
    // Nothing follows, and nothing was written.
    assert!(rx.nothing_happened());
    assert_eq!(std::fs::read_dir(rx.dir.path()).unwrap().count(), 0);
    assert!(!rx.receiver.cancel(&session), "a session was left behind");
}

#[tokio::test]
async fn the_receiver_is_free_again_after_every_answer() {
    let mut rx = TestReceiver::start(|_| {}).await;
    // More often than prompts without an Accept are allowed.
    for i in 0..8 {
        let sending = rx.send(&format!("text {i}"));
        rx.next_offer().await.accept();
        sending.result().await.unwrap();
        assert!(matches!(
            rx.next().await,
            ReceiverEvent::TextReceived { text, .. } if text.as_str() == format!("text {i}")
        ));
    }
    let declined = rx.send("no");
    rx.next_offer().await.decline();
    assert!(matches!(declined.result().await, Err(Error::Declined)));
    // Dropping the question counts as declining.
    let dropped = rx.send("no");
    drop(rx.next_offer().await);
    assert!(matches!(dropped.result().await, Err(Error::Declined)));
    let sending = rx.send("yes");
    rx.next_offer().await.accept();
    sending.result().await.unwrap();
}

#[tokio::test]
async fn an_unanswered_question_goes_away() {
    let mut rx = TestReceiver::start(|c| c.decision_timeout = Duration::from_millis(400)).await;
    let sending = rx.send("hello");
    let offer = rx.next_offer().await;
    assert!(matches!(sending.result().await, Err(Error::Declined)));
    assert!(matches!(
        rx.next().await,
        ReceiverEvent::Cancelled { by_peer: false, .. }
    ));
    // Too late: the sender was told it did not work, so it must not arrive after all.
    offer.accept();
    let sending = rx.send("again");
    assert_eq!(rx.next_offer().await.text_chars, Some(5));
    assert!(matches!(sending.result().await, Err(Error::Declined)));
}

#[tokio::test]
async fn cancelling_withdraws_the_question() {
    let mut rx = TestReceiver::start(|_| {}).await;
    let sending = rx.send("hello");
    let offer = rx.next_offer().await;
    sending.cancel.cancel();
    assert!(matches!(sending.result().await, Err(Error::Cancelled)));
    assert!(matches!(
        rx.next().await,
        ReceiverEvent::Cancelled { by_peer: true, .. }
    ));
    offer.accept();
    let next = rx.send("next");
    rx.next_offer().await.accept();
    next.result().await.unwrap();
}

/// Reads what arrives until the other side hangs up.
async fn read_everything(mut from: impl AsyncRead + Unpin) -> Vec<u8> {
    let mut out = Vec::new();
    timeout(WAIT, from.read_to_end(&mut out))
        .await
        .unwrap()
        .ok();
    out
}

#[tokio::test]
async fn an_unverified_receiver_learns_nothing_before_the_code_is_confirmed() {
    let mut rx = TestReceiver::start(|c| c.pin = Some("4821".into())).await;
    let (to, confirmation) = unverified();
    let mut sending = Sending::start(rx.addr(), to, SECRET, Some("4821"));
    let ReceiverEvent::Verifying {
        session,
        verification_code,
        ..
    } = rx.next().await
    else {
        panic!("expected a code comparison")
    };
    assert!(matches!(
        sending.events.recv().await,
        Some(SendEvent::ConfirmCode(peer)) if peer.verification_code == verification_code
    ));
    // Longer than the sender's poll, so it has been back at least once.
    tokio::time::sleep(Duration::from_secs(3)).await;
    assert!(rx.nothing_happened());
    confirmation.confirm();
    let offer = rx.next_offer().await;
    assert_eq!(offer.session, session);
    offer.accept();
    sending.result().await.unwrap();

    // Declined there, or cancelled here, it never gets as far as an offer.
    let (to, confirmation) = unverified();
    let sending = Sending::start(rx.addr(), to, SECRET, Some("4821"));
    assert!(matches!(
        rx.next().await,
        ReceiverEvent::TextReceived { .. }
    ));
    let ReceiverEvent::Verifying { session, .. } = rx.next().await else {
        panic!("expected a code comparison")
    };
    assert!(rx.receiver.decline(&session));
    confirmation.confirm();
    assert!(matches!(sending.result().await, Err(Error::Declined)));
    assert!(rx.nothing_happened());
}

/// A receiver that answers `/info` like `features` says, and `204` to everything else. Returns all
/// it was told until the sender hung up.
async fn listening_device(features: &str) -> (SocketAddr, Fingerprint, JoinHandle<Vec<u8>>) {
    let identity = Identity::generate().unwrap();
    let fingerprint = identity.fingerprint();
    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    let acceptor =
        TlsAcceptor::from(tls::server_config(&SessionCertificate::generate().unwrap()).unwrap());
    let features = features.to_owned();
    let task = tokio::spawn(async move {
        let (tcp, _) = listener.accept().await.unwrap();
        let mut tls = acceptor.accept(tcp).await.unwrap();
        authenticate_server(&mut tls, &identity, None)
            .await
            .unwrap();
        let info = format!(
            r#"{{"v":1,"suite":"w2g-pq1","name":"PC","type":"desktop","fingerprint":"{}","version":"0.3.3"{features}}}"#,
            identity.fingerprint().to_hex()
        );
        let mut heard = Vec::new();
        let mut request = vec![0u8; 64 << 10];
        loop {
            let n = tls.read(&mut request).await.unwrap_or(0);
            if n == 0 {
                return heard;
            }
            heard.extend_from_slice(&request[..n]);
            let reply = if request[..n].starts_with(b"GET /api/v1/info ") {
                format!(
                    "HTTP/1.1 200 OK\r\ncontent-type: application/json\r\ncontent-length: {}\r\n\r\n{info}",
                    info.len()
                )
            } else {
                "HTTP/1.1 204 No Content\r\n\r\n".into()
            };
            tls.write_all(reply.as_bytes()).await.unwrap();
            tls.flush().await.unwrap();
        }
    });
    (addr, fingerprint, task)
}

#[tokio::test]
async fn an_older_receiver_never_gets_the_text() {
    for features in ["", r#","features":["resume","verify"]"#] {
        for known in [true, false] {
            let (addr, fingerprint, device) = listening_device(features).await;
            let to = if known {
                Recipient::Verified(fingerprint)
            } else {
                unverified().0
            };
            let sending = Sending::start(addr, to, SECRET, Some("4821"));
            let result = sending.result().await;
            assert!(matches!(result, Err(Error::TextNotSupported)), "{result:?}");
            let heard = String::from_utf8(device.await.unwrap()).unwrap();
            assert!(heard.starts_with("GET /api/v1/info "), "{heard}");
            assert_eq!(heard.matches("HTTP/1.1").count(), 1, "{heard}");
        }
    }
}

/// What a dishonest device in the middle hears while the user has not confirmed anything.
#[tokio::test]
async fn nothing_reaches_a_stranger_who_claims_every_feature() {
    let (addr, _, device) = listening_device(r#","features":["verify","text"]"#).await;
    let (to, _confirmation) = unverified();
    let mut sending = Sending::start(addr, to, SECRET, Some("4821"));
    assert!(matches!(
        timeout(WAIT, sending.events.recv()).await.unwrap(),
        Some(SendEvent::ConfirmCode(_))
    ));
    tokio::time::sleep(Duration::from_secs(3)).await;
    sending.cancel.cancel();
    assert!(matches!(sending.result().await, Err(Error::Cancelled)));
    let heard = String::from_utf8(device.await.unwrap()).unwrap();
    assert!(heard.contains("POST /api/v1/verify "), "{heard}");
    for private in ["hunter2", "4821", "/transfers", "text"] {
        assert!(!heard.contains(private), "it was told {private}: {heard}");
    }
}

#[tokio::test]
async fn text_needs_the_pin_and_a_place_on_the_list() {
    let mut rx = TestReceiver::start(|c| c.pin = Some("4821".into())).await;
    let to = || Recipient::Verified(rx.fingerprint);
    for pin in [None, Some("0000")] {
        let result = Sending::start(rx.addr(), to(), "hello", pin).result().await;
        assert!(matches!(result, Err(Error::PinRequired)), "{result:?}");
    }
    assert!(rx.events.try_recv().is_err(), "the user was asked");
    let sending = Sending::start(rx.addr(), to(), "hello", Some("4821"));
    rx.next_offer().await.accept();
    sending.result().await.unwrap();
    rx.next().await;

    let friend = Arc::new(Identity::generate().unwrap());
    rx.receiver
        .set_only_from(Some(HashSet::from([friend.fingerprint()])));
    let to = Recipient::Verified(rx.fingerprint);
    let result = Sending::start(rx.addr(), to.clone(), "hello", Some("4821"))
        .result()
        .await;
    assert!(matches!(result, Err(Error::Declined)), "{result:?}");
    assert!(rx.nothing_happened());
    let sending = Sending::start_as(friend, rx.addr(), to, "hello", Some("4821"));
    rx.next_offer().await.accept();
    sending.result().await.unwrap();
}

#[tokio::test]
async fn a_device_cannot_keep_asking_with_text() {
    let mut rx = TestReceiver::start(|_| {}).await;
    for _ in 0..5 {
        let sending = rx.send("buy now");
        rx.next_offer().await.decline();
        assert!(matches!(sending.result().await, Err(Error::Declined)));
    }
    let result = rx.send("buy now").result().await;
    assert!(matches!(result, Err(Error::RateLimited)), "{result:?}");
    assert!(rx.nothing_happened());
}

fn one_file() -> OfferRequest {
    OfferRequest {
        sender: DeviceInfo::new("Raw client", DeviceType::Phone),
        files: vec![FileOffer {
            id: "1".into(),
            name: "a.txt".into(),
            size: 1,
            mime: None,
            path: None,
            modified: None,
        }],
        text: None,
        pin: None,
        features: vec!["resume".into()],
    }
}

#[tokio::test]
async fn text_waits_its_turn_behind_a_transfer() {
    let mut rx = TestReceiver::start(|_| {}).await;
    let me = Identity::generate().unwrap();
    let mut conn = connect(&me, rx.addr(), None).await.unwrap();
    let request = one_file();
    let (accepted, ()) = tokio::join!(conn.offer(&request), async {
        rx.next_offer().await.accept();
    });
    let session = accepted.unwrap().session;
    // A transfer that is running keeps text out as it does files.
    let result = rx.send("hello").result().await;
    assert!(matches!(result, Err(Error::Busy)), "{result:?}");
    assert!(rx.nothing_happened());
    // And it is still there.
    assert!(rx.receiver.cancel(&session));
}

/// A file transfer waits for its sender to reconnect. The same device sends text meanwhile.
#[tokio::test]
async fn text_does_not_end_an_interrupted_transfer() {
    let mut rx = TestReceiver::start(|_| {}).await;
    let me = Arc::new(Identity::generate().unwrap());
    let mut conn = connect(&me, rx.addr(), None).await.unwrap();
    let mut request = one_file();
    request.files[0].size = 1000;
    let (accepted, ()) = tokio::join!(conn.offer(&request), async {
        rx.next_offer().await.accept();
    });
    let accepted = accepted.unwrap();
    let (session, token) = (accepted.session, accepted.tokens["1"].clone());

    let tcp = TcpStream::connect(rx.addr()).await.unwrap();
    let mut tls = TlsConnector::from(tls::client_config().unwrap())
        .connect(tls::server_name(), tcp)
        .await
        .unwrap();
    authenticate_client(&mut tls, &me, None).await.unwrap();
    let start = format!(
        "PUT /api/v1/transfers/{session}/files/1?token={token} HTTP/1.1\r\nhost: way2go\r\ncontent-length: 1000\r\n\r\nhello"
    );
    tls.write_all(start.as_bytes()).await.unwrap();
    tls.flush().await.unwrap();
    drop(tls);
    while !matches!(rx.next().await, ReceiverEvent::Interrupted { .. }) {}

    let to = Recipient::Verified(rx.fingerprint);
    let sending = Sending::start_as(me.clone(), rx.addr(), to, "one moment", None);
    rx.next_offer().await.accept();
    sending.result().await.unwrap();
    assert!(matches!(
        rx.next().await,
        ReceiverEvent::TextReceived { .. }
    ));
    assert!(rx.nothing_happened());
    let mut conn = connect(&me, rx.addr(), None).await.unwrap();
    let held = conn.upload_status(&session, "1", &token).await.unwrap();
    assert_eq!(held.bytes, 5);
}

/// Sends `body` as an offer, without the checks of the sending side. Returns the status line.
async fn raw_offer(rx: &TestReceiver, body: &[u8]) -> String {
    let me = Identity::generate().unwrap();
    let tcp = TcpStream::connect(rx.addr()).await.unwrap();
    let mut tls = TlsConnector::from(tls::client_config().unwrap())
        .connect(tls::server_name(), tcp)
        .await
        .unwrap();
    authenticate_client(&mut tls, &me, None).await.unwrap();
    let head = format!(
        "POST /api/v1/transfers HTTP/1.1\r\nhost: way2go\r\nconnection: close\r\ncontent-length: {}\r\n\r\n",
        body.len()
    );
    tls.write_all(head.as_bytes()).await.unwrap();
    // The receiver may answer before it has read everything.
    tls.write_all(body).await.ok();
    tls.flush().await.ok();
    String::from_utf8_lossy(&read_everything(tls).await).into_owned()
}

#[tokio::test]
async fn bad_text_is_refused_without_asking() {
    let mut rx = TestReceiver::start(|c| c.decision_timeout = Duration::from_millis(100)).await;
    let offer = |files: &str, text: &str| {
        format!(r#"{{"sender":{{"name":"x","type":"phone"}},"files":{files}{text}}}"#).into_bytes()
    };
    let text = |json: &str| offer("[]", &format!(r#","text":{json}"#));
    let file = r#"[{"id":"1","name":"a.txt","size":1}]"#;
    let mut broken_utf8 = text(r#""secret-x""#);
    let at = broken_utf8
        .windows(8)
        .position(|w| w == b"secret-x")
        .unwrap();
    broken_utf8[at] = 0xFF;
    for (what, body) in [
        ("neither files nor text", offer("[]", "")),
        ("no text after all", text("null")),
        ("both", offer(file, r#","text":"secret""#)),
        ("empty", text(r#""""#)),
        ("white space", text(r#"" \t\r\n\u3000""#)),
        ("only hidden characters", text(r#""\u200b\u2060""#)),
        ("NUL", text(r#""secret\u0000""#)),
        ("escape", text(r#""secret\u001b[2J""#)),
        ("C1 control", text(r#""secret\u009b""#)),
        ("half a surrogate pair", text(r#""secret\ud800""#)),
        ("invalid UTF-8", broken_utf8),
        ("a number", text("1")),
        ("a list", text(r#"["secret"]"#)),
        ("twice", text(r#""secret","text":"secret""#)),
        (
            "too long",
            text(&format!("\"{}\"", "s".repeat(MAX_TEXT_BYTES + 1))),
        ),
        (
            "too long in bytes",
            text(&format!(
                "\"{}\"",
                "\u{5b57}".repeat(MAX_TEXT_BYTES / 3 + 1)
            )),
        ),
    ] {
        let reply = raw_offer(&rx, &body).await;
        assert!(reply.starts_with("HTTP/1.1 400 "), "{what}: {reply}");
        assert!(!reply.contains("secret"), "{what} came back: {reply}");
    }
    assert!(rx.nothing_happened(), "the user was asked");

    // The longest text there may be gets through, also when JSON makes it longer.
    let longest = raw_offer(
        &rx,
        &text(&format!("\"{}\"", r"\u0022".repeat(MAX_TEXT_BYTES))),
    )
    .await;
    assert!(longest.starts_with("HTTP/1.1 403 "), "{longest}");
    assert_eq!(rx.next_offer().await.text_chars, Some(MAX_TEXT_BYTES));
}

#[test]
fn the_sender_checks_too() {
    for bad in [
        "",
        " \n",
        "a\0b",
        "\u{1b}[31m",
        &"x".repeat(MAX_TEXT_BYTES + 1),
    ] {
        assert!(matches!(
            OfferText::try_from(bad.to_owned()),
            Err(Error::InvalidText(_))
        ));
    }
}

/// What 0.3 sends and expects has not changed.
#[tokio::test]
async fn file_offers_look_as_they_did() {
    assert_eq!(
        serde_json::to_string(&one_file()).unwrap(),
        r#"{"sender":{"name":"Raw client","type":"phone"},"files":[{"id":"1","name":"a.txt","size":1}],"features":["resume"]}"#
    );
    let rx = TestReceiver::start(|_| {}).await;
    let me = Identity::generate().unwrap();
    let info = connect(&me, rx.addr(), None)
        .await
        .unwrap()
        .info()
        .await
        .unwrap();
    assert!(info.features.iter().any(|f| f == "text"));
}

/// While codes are compared, sending text looks the same as sending files: one question about the
/// device, then the comparison.
#[tokio::test]
async fn an_unverified_device_cannot_tell_text_from_files() {
    let features = r#","features":["verify","text"]"#;
    let mut heard = Vec::new();
    for text in [true, false] {
        let (addr, _, device) = listening_device(features).await;
        let to = unverified().0;
        let mut sending = if text {
            Sending::start(addr, to, SECRET, Some("4821"))
        } else {
            let source = std::env::current_exe().unwrap();
            let file = OutgoingFile {
                size: source.metadata().unwrap().len(),
                source,
                name: "secret.pdf".into(),
                folder: None,
                modified: None,
            };
            let mut options = SendOptions::new(DeviceInfo::new("Sender", DeviceType::Phone));
            options.pin = Some("4821".into());
            let (tx, events) = mpsc::unbounded_channel();
            let cancel = CancellationToken::new();
            let me = Arc::new(Identity::generate().unwrap());
            let task = tokio::spawn(send_files(
                me,
                addr,
                to,
                vec![file],
                options,
                tx,
                cancel.clone(),
            ));
            Sending {
                events,
                cancel,
                task,
            }
        };
        let event = timeout(WAIT, sending.events.recv()).await.unwrap();
        assert!(matches!(event, Some(SendEvent::ConfirmCode(_))));
        sending.cancel.cancel();
        assert!(matches!(sending.result().await, Err(Error::Cancelled)));
        heard.push(String::from_utf8(device.await.unwrap()).unwrap());
    }
    assert!(heard[0].starts_with("GET /api/v1/info "), "{}", heard[0]);
    assert_eq!(heard[0].matches("/api/v1/info ").count(), 1);
    assert_eq!(heard[0], heard[1]);
}
