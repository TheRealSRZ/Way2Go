//! Who may ask this device to take files, and what a sender gives away before its user has
//! confirmed who the receiver is.

use std::collections::HashSet;
use std::net::{Ipv4Addr, SocketAddr};
use std::path::PathBuf;
use std::sync::Arc;
use std::time::Duration;

use tokio::io::{AsyncReadExt, AsyncWriteExt};
use tokio::net::{TcpListener, TcpStream};
use tokio::sync::mpsc::{self, UnboundedReceiver};
use tokio::task::JoinHandle;
use tokio::time::timeout;
use tokio_rustls::{TlsAcceptor, TlsConnector};
use tokio_util::sync::CancellationToken;
use way2go_core::tls::{self, SessionCertificate};
use way2go_core::transfer::{
    FileOffer, IncomingOffer, OfferRequest, OfferResponse, OutgoingFile, collect_files, connect,
};
use way2go_core::{
    Authenticated, CodeConfirmation, DeviceInfo, DeviceType, Error, Identity, Receiver,
    ReceiverConfig, ReceiverEvent, Recipient, Result, SendEvent, SendOptions, authenticate_client,
    authenticate_server, send_files,
};

const WAIT: Duration = Duration::from_secs(20);

struct TestReceiver {
    receiver: Receiver,
    events: UnboundedReceiver<ReceiverEvent>,
    dir: tempfile::TempDir,
}

impl TestReceiver {
    async fn start(adjust: impl FnOnce(&mut ReceiverConfig)) -> Self {
        let dir = tempfile::tempdir().unwrap();
        let identity = Arc::new(Identity::generate().unwrap());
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
            dir,
        }
    }

    fn addr(&self) -> SocketAddr {
        self.receiver.local_addr()
    }

    async fn next(&mut self) -> ReceiverEvent {
        timeout(WAIT, self.events.recv()).await.unwrap().unwrap()
    }

    /// The next event, which must be a code comparison. Returns its session id and code.
    async fn next_code(&mut self) -> (String, String) {
        match self.next().await {
            ReceiverEvent::Verifying {
                session,
                verification_code,
                ..
            } => (session, verification_code),
            other => panic!("expected a code comparison, got {other:?}"),
        }
    }

    async fn next_offer(&mut self) -> IncomingOffer {
        match self.next().await {
            ReceiverEvent::Offer(offer) => offer,
            other => panic!("expected an offer, got {other:?}"),
        }
    }
}

/// A running send of one small file to a device nobody has verified yet.
struct Sending {
    confirmation: CodeConfirmation,
    cancel: CancellationToken,
    events: UnboundedReceiver<SendEvent>,
    task: JoinHandle<Result<Authenticated>>,
    _src: tempfile::TempDir,
}

fn one_file() -> (tempfile::TempDir, Vec<OutgoingFile>) {
    let src = tempfile::tempdir().unwrap();
    let path: PathBuf = src.path().join("payslip.pdf");
    std::fs::write(&path, b"private").unwrap();
    let files = collect_files(&[path]).unwrap();
    (src, files)
}

impl Sending {
    fn start(addr: SocketAddr, pin: Option<&str>) -> Self {
        let (src, files) = one_file();
        let mut options = SendOptions::new(DeviceInfo::new("Sender PC", DeviceType::Desktop));
        options.pin = pin.map(str::to_owned);
        let confirmation = CodeConfirmation::new();
        let cancel = CancellationToken::new();
        let (tx, events) = mpsc::unbounded_channel();
        let task = tokio::spawn(send_files(
            Arc::new(Identity::generate().unwrap()),
            addr,
            Recipient::Unverified {
                listed: None,
                confirmation: confirmation.clone(),
            },
            files,
            options,
            tx,
            cancel.clone(),
        ));
        Self {
            confirmation,
            cancel,
            events,
            task,
            _src: src,
        }
    }

    /// Waits until this side shows its code.
    async fn code(&mut self) -> String {
        match timeout(WAIT, self.events.recv()).await.unwrap() {
            Some(SendEvent::ConfirmCode(peer)) => peer.verification_code,
            other => panic!("expected a code to confirm, got {other:?}"),
        }
    }

    async fn result(self) -> Result<Authenticated> {
        timeout(WAIT, self.task).await.unwrap().unwrap()
    }
}

fn offer(name: &str) -> OfferRequest {
    OfferRequest {
        sender: DeviceInfo::new("Raw client", DeviceType::Phone),
        files: vec![FileOffer {
            id: "1".into(),
            name: name.into(),
            size: 1,
            mime: None,
            path: None,
            modified: None,
        }],
        text: None,
        pin: None,
        features: Vec::new(),
    }
}

/// Offers one file on a connection of its own.
fn offering(
    identity: &Arc<Identity>,
    rx: &TestReceiver,
    name: &'static str,
) -> JoinHandle<Result<OfferResponse>> {
    let (identity, addr) = (identity.clone(), rx.addr());
    tokio::spawn(async move {
        let mut conn = connect(&identity, addr, None).await?;
        conn.offer(&offer(name)).await
    })
}

#[tokio::test]
async fn nothing_about_the_files_is_sent_before_the_codes_are_confirmed() {
    let mut rx = TestReceiver::start(|c| c.pin = Some("4821".into())).await;
    let mut sending = Sending::start(rx.addr(), Some("4821"));

    // Both screens show the same code, and that is all the receiver hears.
    let (session, shown) = rx.next_code().await;
    assert_eq!(sending.code().await, shown);
    // Longer than the sender's poll, so it has been back at least once.
    tokio::time::sleep(Duration::from_secs(3)).await;
    assert!(rx.events.try_recv().is_err(), "more than the code arrived");
    assert!(sending.events.try_recv().is_err());

    // After that the offer follows on the same connection: same session, same code.
    sending.confirmation.confirm();
    let incoming = rx.next_offer().await;
    assert_eq!(incoming.session, session);
    assert_eq!(incoming.verification_code, shown);
    assert_eq!(incoming.files[0].name, "payslip.pdf");
    incoming.accept();
    sending.result().await.unwrap();
    let saved = std::fs::read(rx.dir.path().join("payslip.pdf")).unwrap();
    assert_eq!(saved, b"private");
}

#[tokio::test]
async fn cancelling_instead_of_confirming_tells_the_receiver_nothing() {
    let mut rx = TestReceiver::start(|_| {}).await;
    let mut sending = Sending::start(rx.addr(), None);
    let (session, _) = rx.next_code().await;
    sending.code().await;
    sending.cancel.cancel();
    assert!(matches!(sending.result().await, Err(Error::Cancelled)));
    match rx.next().await {
        ReceiverEvent::Cancelled {
            session: ended,
            by_peer: true,
        } => assert_eq!(ended, session),
        other => panic!("expected the prompt to be taken down, got {other:?}"),
    }
    // And it is free for the next sender.
    let next = Sending::start(rx.addr(), None);
    rx.next_code().await;
    drop(next);
}

#[tokio::test]
async fn receiver_can_decline_while_codes_are_compared() {
    let mut rx = TestReceiver::start(|_| {}).await;
    let mut sending = Sending::start(rx.addr(), None);
    let (session, _) = rx.next_code().await;
    sending.code().await;
    assert!(rx.receiver.decline(&session));
    assert!(!rx.receiver.decline(&session), "declined twice");
    // Confirming after that does not get the offer through.
    sending.confirmation.confirm();
    let result = sending.result().await;
    assert!(matches!(result, Err(Error::Declined)), "{result:?}");
    assert!(rx.events.try_recv().is_err(), "an offer arrived anyway");
}

#[tokio::test]
async fn comparing_codes_does_not_hold_the_receiver_forever() {
    let mut rx = TestReceiver::start(|c| c.decision_timeout = Duration::from_millis(500)).await;
    let mut sending = Sending::start(rx.addr(), None);
    let (session, _) = rx.next_code().await;
    sending.code().await;
    match rx.next().await {
        ReceiverEvent::Cancelled {
            session: ended,
            by_peer: false,
        } => assert_eq!(ended, session),
        other => panic!("expected the prompt to time out, got {other:?}"),
    }
    let result = sending.result().await;
    assert!(matches!(result, Err(Error::Declined)), "{result:?}");
}

#[tokio::test]
async fn one_prompt_at_a_time() {
    let mut rx = TestReceiver::start(|_| {}).await;
    let mut first = Sending::start(rx.addr(), None);
    rx.next_code().await;
    first.code().await;
    // Neither a second comparison nor an offer gets in next to it.
    let second = Sending::start(rx.addr(), None).result().await;
    assert!(matches!(second, Err(Error::Busy)), "{second:?}");
    let other = Arc::new(Identity::generate().unwrap());
    let result = offering(&other, &rx, "b.txt").await.unwrap();
    assert!(matches!(result, Err(Error::Busy)), "{result:?}");
    assert!(rx.events.try_recv().is_err());
}

/// A receiver that cannot show the code before an offer (Way2Go 0.2.0) gets no offer at all from
/// a sender that has no other proof of who it is.
#[tokio::test]
async fn receiver_without_code_comparison_gets_no_offer() {
    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    let acceptor =
        TlsAcceptor::from(tls::server_config(&SessionCertificate::generate().unwrap()).unwrap());
    let server = tokio::spawn(async move {
        let identity = Identity::generate().unwrap();
        let (tcp, _) = listener.accept().await.unwrap();
        let mut tls = acceptor.accept(tcp).await.unwrap();
        authenticate_server(&mut tls, &identity, None)
            .await
            .unwrap();
        let body = format!(
            r#"{{"v":2,"suite":"w2g-pq1","name":"Old PC","type":"desktop","fingerprint":"{}","version":"0.2.0","features":["resume"]}}"#,
            identity.fingerprint().to_hex()
        );
        let mut request = vec![0u8; 4096];
        let n = tls.read(&mut request).await.unwrap();
        assert!(request[..n].starts_with(b"GET /api/v1/info "));
        let reply = format!(
            "HTTP/1.1 200 OK\r\ncontent-type: application/json\r\ncontent-length: {}\r\n\r\n{body}",
            body.len()
        );
        tls.write_all(reply.as_bytes()).await.unwrap();
        tls.flush().await.unwrap();
        // Whatever else the sender says before it hangs up.
        let mut rest = Vec::new();
        tls.read_to_end(&mut rest).await.ok();
        rest.len()
    });
    let result = Sending::start(addr, Some("4821")).result().await;
    assert!(matches!(result, Err(Error::CannotVerify)), "{result:?}");
    assert_eq!(server.await.unwrap(), 0, "the sender said more");
}

#[tokio::test]
async fn only_listed_devices_may_ask() {
    let friend = Arc::new(Identity::generate().unwrap());
    let stranger = Arc::new(Identity::generate().unwrap());
    let only = HashSet::from([friend.fingerprint()]);
    let mut rx = TestReceiver::start(|c| {
        c.only_from = Some(only);
        c.pin = Some("4821".into());
    })
    .await;

    // Refused the same way whatever the offer, the PIN or the free space.
    let mut conn = connect(&stranger, rx.addr(), None).await.unwrap();
    let mut huge = offer("a.txt");
    huge.files[0].size = u64::MAX / 2;
    for request in [offer("a.txt"), offer("../a.txt"), huge] {
        let result = conn.offer(&request).await;
        assert!(matches!(result, Err(Error::Declined)), "{result:?}");
    }
    let result = conn.verify(&offer("a.txt").sender).await;
    assert!(matches!(result, Err(Error::Declined)), "{result:?}");
    assert!(rx.events.try_recv().is_err(), "the user was asked");

    // A listed device gets as far as the PIN check, and the list can change while running.
    let result = offering(&friend, &rx, "a.txt").await.unwrap();
    assert!(matches!(result, Err(Error::PinRequired)), "{result:?}");
    rx.receiver.set_only_from(None);
    conn.verify(&offer("a.txt").sender).await.unwrap();
    rx.next_code().await;
}

#[tokio::test]
async fn a_device_cannot_keep_asking() {
    let mut rx = TestReceiver::start(|_| {}).await;
    let sender = Arc::new(Identity::generate().unwrap());

    // An accepted offer starts the count again.
    let pending = offering(&sender, &rx, "a.txt");
    rx.next_offer().await.decline();
    assert!(matches!(pending.await.unwrap(), Err(Error::Declined)));
    let pending = offering(&sender, &rx, "a.txt");
    let incoming = rx.next_offer().await;
    let session = incoming.session.clone();
    incoming.accept();
    pending.await.unwrap().unwrap();
    assert!(rx.receiver.cancel(&session));
    assert!(matches!(rx.next().await, ReceiverEvent::Cancelled { .. }));

    for _ in 0..5 {
        let pending = offering(&sender, &rx, "a.txt");
        rx.next_offer().await.decline();
        assert!(matches!(pending.await.unwrap(), Err(Error::Declined)));
    }
    let result = offering(&sender, &rx, "a.txt").await.unwrap();
    assert!(matches!(result, Err(Error::RateLimited)), "{result:?}");
    // A new identity at the same address does not help, and neither does comparing codes first.
    let result = Sending::start(rx.addr(), None).result().await;
    assert!(matches!(result, Err(Error::RateLimited)), "{result:?}");
    assert!(rx.events.try_recv().is_err(), "the user was asked again");
}

#[tokio::test]
async fn a_request_body_has_to_arrive_in_time() {
    let rx = TestReceiver::start(|c| c.body_timeout = Duration::from_millis(400)).await;
    let me = Identity::generate().unwrap();
    let tcp = TcpStream::connect(rx.addr()).await.unwrap();
    let mut tls = TlsConnector::from(tls::client_config().unwrap())
        .connect(tls::server_name(), tcp)
        .await
        .unwrap();
    authenticate_client(&mut tls, &me, None).await.unwrap();
    // Announces a body and sends only its first byte.
    tls.write_all(
        b"POST /api/v1/transfers HTTP/1.1\r\nhost: way2go\r\ncontent-length: 100\r\n\r\n{",
    )
    .await
    .unwrap();
    tls.flush().await.unwrap();
    let mut reply = Vec::new();
    timeout(Duration::from_secs(5), tls.read_to_end(&mut reply))
        .await
        .expect("the receiver kept waiting for the body")
        .ok();
    assert!(
        reply.starts_with(b"HTTP/1.1 408 "),
        "{}",
        String::from_utf8_lossy(&reply)
    );
}
