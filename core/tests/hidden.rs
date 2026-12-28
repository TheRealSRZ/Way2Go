//! Hidden mode, seen from outside: what other devices on the network can observe of a device that
//! does not want to be found, on real sockets on 127.0.0.1.

use std::collections::HashSet;
use std::net::{Ipv4Addr, SocketAddr, UdpSocket};
use std::pin::Pin;
use std::sync::Arc;
use std::task::{Context, Poll};
use std::time::{Duration, Instant};

use socket2::{Domain, Socket, Type};
use tokio::io::{AsyncRead, AsyncReadExt, AsyncWrite, AsyncWriteExt, ReadBuf};
use tokio::net::{TcpListener, TcpStream};
use tokio::sync::mpsc::{self, UnboundedReceiver};
use tokio::task::JoinHandle;
use tokio::time::{sleep, timeout};
use tokio_rustls::TlsConnector;
use tokio_util::sync::CancellationToken;
use way2go_core::discovery::{Hello, MULTICAST_GROUP};
use way2go_core::scan::scan;
use way2go_core::tls;
use way2go_core::transfer::{
    Connection, FileOffer, IncomingOffer, OfferRequest, OfferResponse, collect_files, connect,
};
use way2go_core::{
    Authenticated, CodeConfirmation, DeviceInfo, DeviceType, Discovery, DiscoveryConfig,
    DiscoveryEvent, Error, Fingerprint, Identity, Receiver, ReceiverConfig, ReceiverEvent,
    Recipient, SUITE, SendEvent, SendOptions, authenticate_client, send_files,
};

const WAIT: Duration = Duration::from_secs(20);
const NAME: &str = "Quiet Phone 7391";

fn device() -> DeviceInfo {
    DeviceInfo::new(NAME, DeviceType::Phone)
}

fn identity() -> Arc<Identity> {
    Arc::new(Identity::generate().unwrap())
}

fn local(port: u16) -> SocketAddr {
    SocketAddr::from((Ipv4Addr::LOCALHOST, port))
}

// ---- Discovery ----

/// A UDP socket on `port` that shares it with others, hears the multicast group on loopback and
/// sends to it.
fn lan_socket(port: u16) -> UdpSocket {
    let socket = Socket::new(Domain::IPV4, Type::DGRAM, None).unwrap();
    socket.set_reuse_address(true).unwrap();
    socket
        .bind(&SocketAddr::from((Ipv4Addr::UNSPECIFIED, port)).into())
        .unwrap();
    socket
        .join_multicast_v4(&MULTICAST_GROUP, &Ipv4Addr::LOCALHOST)
        .unwrap();
    socket.set_multicast_if_v4(&Ipv4Addr::LOCALHOST).unwrap();
    socket.set_nonblocking(true).unwrap();
    socket.into()
}

/// A network with one device on it that announces itself every 50 ms, if at all.
struct Lan {
    discovery: Discovery,
    events: UnboundedReceiver<DiscoveryEvent>,
    identity: Arc<Identity>,
    /// Hears everything sent to the group.
    ear: UdpSocket,
    /// Provokes the device, and hears everything the device sends straight to it.
    stranger: UdpSocket,
    group: SocketAddr,
}

impl Lan {
    fn new(hidden: bool) -> Self {
        let ear = lan_socket(0);
        let port = ear.local_addr().unwrap().port();
        let identity = identity();
        let (discovery, events) = Discovery::start(
            &identity,
            &device(),
            40100,
            DiscoveryConfig {
                port,
                interfaces: Some(vec![Ipv4Addr::LOCALHOST]),
                announce_interval: Duration::from_millis(50),
                hidden,
                ..DiscoveryConfig::default()
            },
        )
        .unwrap();
        Self {
            discovery,
            events,
            identity,
            ear,
            stranger: lan_socket(0),
            group: SocketAddr::from((MULTICAST_GROUP, port)),
        }
    }

    /// How many datagrams the device has sent, to anyone, since the last call.
    fn heard(&self) -> usize {
        let mut buf = [0u8; 2048];
        let mut count = 0;
        for socket in [&self.ear, &self.stranger] {
            while let Ok((_, from)) = socket.recv_from(&mut buf) {
                if from.port() == self.group.port() {
                    count += 1;
                }
            }
        }
        count
    }

    /// Everything that makes a device in view send something: hellos that want an answer, two
    /// devices with one fingerprint (their servers at `ports`), and every call of the app.
    fn provoke(&self, ports: [u16; 2]) {
        let victim = Identity::generate().unwrap().fingerprint();
        for port in ports {
            let signer = Identity::generate().unwrap();
            let mut hello = Hello::new(&signer, &device(), port, true);
            hello.fingerprint = victim;
            let hello = hello.encode(&signer).unwrap();
            self.stranger.send_to(&hello, self.group).unwrap();
        }
        self.discovery.announce_now();
        self.discovery.probe(self.stranger_addr());
        self.discovery
            .set_device(&self.identity, &DeviceInfo::new("New", DeviceType::Phone))
            .unwrap();
        self.discovery.set_interfaces(Some(vec![]));
        self.discovery
            .set_interfaces(Some(vec![Ipv4Addr::LOCALHOST]));
    }

    fn stranger_addr(&self) -> SocketAddr {
        local(self.stranger.local_addr().unwrap().port())
    }
}

/// Counts what connects to it, and never answers.
struct Trap {
    listener: TcpListener,
}

impl Trap {
    async fn new() -> Self {
        Self {
            listener: TcpListener::bind(local(0)).await.unwrap(),
        }
    }

    fn port(&self) -> u16 {
        self.listener.local_addr().unwrap().port()
    }

    async fn caught(&self, within: Duration) -> Option<TcpStream> {
        timeout(within, self.listener.accept())
            .await
            .ok()
            .map(|accepted| accepted.unwrap().0)
    }
}

const SHORT: Duration = Duration::from_millis(500);

#[tokio::test(flavor = "multi_thread")]
async fn the_provocations_do_work_on_a_device_in_view() {
    // Without this, the tests below could pass because they provoke nothing.
    let lan = Lan::new(false);
    let traps = [Trap::new().await, Trap::new().await];
    lan.provoke([traps[0].port(), traps[1].port()]);
    assert!(traps[0].caught(WAIT).await.is_some());
    assert!(traps[1].caught(WAIT).await.is_some());
    assert!(lan.heard() > 0);
}

#[tokio::test(flavor = "multi_thread")]
async fn a_hidden_device_sends_nothing_whatever_it_hears() {
    let mut lan = Lan::new(true);
    let traps = [Trap::new().await, Trap::new().await];
    for _ in 0..3 {
        lan.provoke([traps[0].port(), traps[1].port()]);
        sleep(Duration::from_millis(200)).await;
    }
    for trap in &traps {
        assert!(trap.caught(SHORT).await.is_none(), "it connected");
    }
    assert_eq!(lan.heard(), 0);

    // It did hear them: the first of each pair is listed.
    let Some(DiscoveryEvent::Found(peer)) = lan.events.recv().await else {
        panic!("nothing found");
    };
    assert_eq!(peer.addr.port(), traps[0].port());
    assert_eq!(lan.discovery.peers().len(), 3);
}

#[tokio::test(flavor = "multi_thread")]
async fn hiding_and_showing_take_effect_at_once() {
    let lan = Lan::new(false);
    for _ in 0..20 {
        timeout(WAIT, async {
            while lan.heard() == 0 {
                sleep(Duration::from_millis(5)).await;
            }
        })
        .await
        .expect("it does not announce itself");

        lan.discovery.announce_now();
        lan.discovery.set_hidden(true);
        // Loopback delivers while sending, so whatever was sent before is here by now.
        lan.heard();
        lan.discovery.announce_now();
        sleep(Duration::from_millis(120)).await;
        assert_eq!(lan.heard(), 0, "sent something after it was hidden");
        lan.discovery.set_hidden(false);
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn hiding_stops_secure_checks_under_way() {
    let lan = Lan::new(false);
    let traps = [Trap::new().await, Trap::new().await];
    lan.provoke([traps[0].port(), traps[1].port()]);
    // The check waits for this server's side of the handshake.
    let mut check = traps[0].caught(WAIT).await.expect("no check");
    lan.discovery.set_hidden(true);
    let mut sent = Vec::new();
    // Far sooner than the check's own limit of 5 seconds.
    timeout(Duration::from_secs(2), check.read_to_end(&mut sent))
        .await
        .expect("the check went on")
        .ok();
}

// ---- Connections ----

/// A connection that remembers every byte the server sent.
struct Tap {
    tcp: TcpStream,
    seen: Vec<u8>,
}

impl AsyncRead for Tap {
    fn poll_read(
        mut self: Pin<&mut Self>,
        cx: &mut Context<'_>,
        buf: &mut ReadBuf<'_>,
    ) -> Poll<std::io::Result<()>> {
        let before = buf.filled().len();
        let polled = Pin::new(&mut self.tcp).poll_read(cx, buf);
        self.seen.extend_from_slice(&buf.filled()[before..]);
        polled
    }
}

impl AsyncWrite for Tap {
    fn poll_write(
        mut self: Pin<&mut Self>,
        cx: &mut Context<'_>,
        buf: &[u8],
    ) -> Poll<std::io::Result<usize>> {
        Pin::new(&mut self.tcp).poll_write(cx, buf)
    }

    fn poll_flush(mut self: Pin<&mut Self>, cx: &mut Context<'_>) -> Poll<std::io::Result<()>> {
        Pin::new(&mut self.tcp).poll_flush(cx)
    }

    fn poll_shutdown(mut self: Pin<&mut Self>, cx: &mut Context<'_>) -> Poll<std::io::Result<()>> {
        Pin::new(&mut self.tcp).poll_shutdown(cx)
    }
}

/// What a client tells the server about itself.
enum Claim<'a> {
    /// The truth, proven.
    Own(&'a Identity),
    /// To be this device, whose public identity it knows, signed with keys of its own.
    Other(&'a Identity),
    /// Something that is not even a hello.
    Nonsense,
}

/// All a client gets to see of a server.
#[derive(Debug)]
struct Sight {
    /// The TLS certificate.
    certificate: Vec<u8>,
    /// Every byte the server sent, as on the wire.
    wire: Vec<u8>,
    /// How many of them came after the TLS handshake.
    after_handshake: usize,
    /// How the connection ended after that, if it did.
    end: Option<std::io::ErrorKind>,
}

async fn look(addr: SocketAddr, claim: Claim<'_>) -> Sight {
    let tap = Tap {
        tcp: TcpStream::connect(addr).await.unwrap(),
        seen: Vec::new(),
    };
    let mut stream = TlsConnector::from(tls::client_config().unwrap())
        .connect(tls::server_name(), tap)
        .await
        .unwrap();
    let certificate = stream.get_ref().1.peer_certificates().unwrap()[0].to_vec();
    let handshake = stream.get_ref().0.seen.len();
    let hello = match claim {
        Claim::Own(me) => {
            let _ = authenticate_client(&mut stream, me, None).await;
            None
        }
        Claim::Other(them) => {
            let forger = Identity::generate().unwrap();
            let hello = serde_json::json!({
                "suite": SUITE,
                "identity": them.public(),
                "commitment": "00".repeat(32),
                "signature": forger.sign("way2go/channel-binding/v2/client", &[0; 64]).unwrap(),
            });
            Some(hello.to_string().into_bytes())
        }
        Claim::Nonsense => Some(b"{}".to_vec()),
    };
    if let Some(hello) = hello {
        let len = u32::try_from(hello.len()).unwrap();
        stream.write_all(&len.to_be_bytes()).await.unwrap();
        stream.write_all(&hello).await.unwrap();
        stream.flush().await.unwrap();
    }
    // Below TLS, to see a plain close, an alert and a reset for what they are.
    let mut tap = stream.into_inner().0;
    let mut rest = Vec::new();
    let end = match timeout(SHORT, tap.read_to_end(&mut rest)).await {
        Ok(Ok(_)) => Some(std::io::ErrorKind::UnexpectedEof),
        Ok(Err(e)) => Some(e.kind()),
        Err(_) => None,
    };
    Sight {
        certificate,
        after_handshake: tap.seen.len() - handshake,
        wire: tap.seen,
        end,
    }
}

struct TestReceiver {
    receiver: Receiver,
    events: UnboundedReceiver<ReceiverEvent>,
    identity: Arc<Identity>,
    dir: tempfile::TempDir,
}

impl TestReceiver {
    async fn start(visible_to: Option<HashSet<Fingerprint>>) -> Self {
        let dir = tempfile::tempdir().unwrap();
        let identity = identity();
        let mut config = ReceiverConfig::new(device(), dir.path());
        config.visible_to = visible_to;
        let (receiver, events) = Receiver::bind(identity.clone(), config, local(0))
            .await
            .unwrap();
        Self {
            receiver,
            events,
            identity,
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
        loop {
            if let ReceiverEvent::Offer(offer) = self.next().await {
                return offer;
            }
        }
    }

    async fn finished(&mut self) {
        loop {
            match self.next().await {
                ReceiverEvent::Finished { .. } => return,
                ReceiverEvent::Cancelled { .. } | ReceiverEvent::FileFailed { .. } => {
                    panic!("the transfer broke")
                }
                _ => {}
            }
        }
    }
}

fn only(peer: &Identity) -> HashSet<Fingerprint> {
    HashSet::from([peer.fingerprint()])
}

#[tokio::test(flavor = "multi_thread")]
async fn a_stranger_gets_a_throwaway_handshake_and_not_one_byte_more() {
    let friend = identity();
    let stranger = identity();
    let rx = TestReceiver::start(Some(only(&friend))).await;

    for (what, claim) in [
        ("a proven stranger", Claim::Own(&stranger)),
        ("someone posing as the friend", Claim::Other(&friend)),
        ("someone posing as a stranger", Claim::Other(&stranger)),
        ("someone posing as this device", Claim::Other(&rx.identity)),
        ("nonsense", Claim::Nonsense),
    ] {
        let sight = look(rx.addr(), claim).await;
        assert_eq!(sight.after_handshake, 0, "{what} got an answer");
        // All end alike, so the end does not tell who is on the list either.
        assert_eq!(sight.end, Some(std::io::ErrorKind::UnexpectedEof), "{what}");
        let public = rx.identity.public();
        let fingerprint = rx.identity.fingerprint();
        for secret in [
            NAME.as_bytes(),
            fingerprint.to_hex().as_bytes(),
            &fingerprint.0,
            &public.ed25519,
            &public.ml_dsa_65[..32],
        ] {
            for haystack in [&sight.wire, &sight.certificate] {
                assert!(
                    !haystack.windows(secret.len()).any(|w| w == secret),
                    "{what} saw who this is"
                );
            }
        }
    }

    // The friend gets an answer, and the check above can tell.
    let sight = look(rx.addr(), Claim::Own(&friend)).await;
    assert!(sight.after_handshake > 4096);
}

/// What a Way2Go 0.1 device, which spoke another protocol, gets to read after its hello.
async fn answer_to_0_1(addr: SocketAddr) -> Vec<u8> {
    let mut config = (*tls::client_config().unwrap()).clone();
    config.alpn_protocols = vec![b"way2go/1".to_vec()];
    let mut stream = TlsConnector::from(Arc::new(config))
        .connect(tls::server_name(), TcpStream::connect(addr).await.unwrap())
        .await
        .unwrap();
    let me = Identity::generate().unwrap();
    let hello = serde_json::json!({
        "suite": "w2g-pq1",
        "identity": me.public(),
        "signature": me.sign("way2go/channel-binding/v1/client", &[0; 32]).unwrap(),
    });
    let hello = hello.to_string().into_bytes();
    let len = u32::try_from(hello.len()).unwrap();
    stream.write_all(&len.to_be_bytes()).await.unwrap();
    stream.write_all(&hello).await.unwrap();
    stream.flush().await.unwrap();
    // Below TLS, so that not even an alert goes unseen.
    let mut tcp = stream.into_inner().0;
    let mut answer = Vec::new();
    timeout(WAIT, tcp.read_to_end(&mut answer))
        .await
        .expect("the connection stayed open")
        .ok();
    answer
}

#[tokio::test(flavor = "multi_thread")]
async fn a_0_1_device_is_told_to_update_only_by_a_device_in_view() {
    let rx = TestReceiver::start(None).await;
    assert!(answer_to_0_1(rx.addr()).await.len() > 100);
    for visible_to in [HashSet::new(), only(&identity())] {
        rx.receiver.set_visible_to(Some(visible_to));
        assert_eq!(answer_to_0_1(rx.addr()).await, Vec::<u8>::new());
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn certificates_do_not_link_two_connections() {
    let stranger = identity();
    let rx = TestReceiver::start(None).await;
    let other = TestReceiver::start(None).await;
    // Seen once in view, then twice while hidden.
    let mut seen = vec![look(rx.addr(), Claim::Own(&stranger)).await.certificate];
    rx.receiver.set_visible_to(Some(only(&identity())));
    for _ in 0..8 {
        seen.push(look(rx.addr(), Claim::Own(&stranger)).await.certificate);
    }
    let mut others = Vec::new();
    for _ in 0..8 {
        others.push(look(other.addr(), Claim::Own(&stranger)).await.certificate);
    }
    // Certificates of one device have no more in common with each other than with another
    // device's. The length can differ by a byte or so, for leading zeros of the serial number.
    let common = |a: &[u8], b: &[u8]| a.iter().zip(b).filter(|(a, b)| a == b).count();
    let mut compared = 0;
    for a in &seen {
        for b in seen.iter().filter(|b| *b != a && b.len() == a.len()) {
            for c in others.iter().filter(|c| c.len() == a.len()) {
                compared += 1;
                assert!(
                    common(a, b) < common(a, c) + 16,
                    "one device's certificates share something"
                );
            }
        }
    }
    assert!(compared > 0);
    seen.sort();
    seen.dedup();
    assert_eq!(seen.len(), 9, "a certificate was used twice");
}

#[tokio::test(flavor = "multi_thread")]
async fn scans_and_requests_of_strangers_find_nothing() {
    let friend = identity();
    let stranger = identity();
    let rx = TestReceiver::start(Some(only(&friend))).await;
    assert!(connect(&stranger, rx.addr(), None).await.is_err());
    assert_eq!(scan(&stranger, vec![rx.addr()], WAIT, 1).await, []);
    let hits = scan(&friend, vec![rx.addr()], WAIT, 1).await;
    assert_eq!(hits.len(), 1);
    assert_eq!(hits[0].info.device.name, NAME);

    // Both ways while running, and for nobody at all.
    rx.receiver.set_visible_to(None);
    assert_eq!(scan(&stranger, vec![rx.addr()], WAIT, 1).await.len(), 1);
    rx.receiver.set_visible_to(Some(HashSet::new()));
    for who in [&friend, &stranger] {
        assert_eq!(scan(who, vec![rx.addr()], WAIT, 1).await, []);
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn hiding_cuts_off_strangers_already_connected() {
    let friend = identity();
    let stranger = identity();
    let rx = TestReceiver::start(None).await;
    let mut theirs = connect(&stranger, rx.addr(), None).await.unwrap();
    let mut ours = connect(&friend, rx.addr(), None).await.unwrap();
    theirs.info().await.unwrap();
    ours.info().await.unwrap();
    rx.receiver.set_visible_to(Some(only(&friend)));
    // Not even an error that would say the device is still here.
    let refused = theirs.info().await;
    assert!(
        matches!(refused, Err(Error::Http(_) | Error::Io(_))),
        "{refused:?}"
    );
    ours.info().await.unwrap();
}

type Sending = JoinHandle<way2go_core::Result<Authenticated>>;

/// Sends some files that take more than one connection.
fn send(
    from: &Arc<Identity>,
    to: SocketAddr,
    recipient: Recipient,
) -> (Sending, UnboundedReceiver<SendEvent>, tempfile::TempDir) {
    let src = tempfile::tempdir().unwrap();
    for n in 0..4 {
        std::fs::write(src.path().join(format!("{n}.bin")), vec![n; 3 << 20]).unwrap();
    }
    let paths: Vec<_> = (0..4)
        .map(|n| src.path().join(format!("{n}.bin")))
        .collect();
    let (tx, events) = mpsc::unbounded_channel();
    let task = tokio::spawn(send_files(
        from.clone(),
        to,
        recipient,
        collect_files(&paths).unwrap(),
        SendOptions::new(DeviceInfo::new("Sender", DeviceType::Desktop)),
        tx,
        CancellationToken::new(),
    ));
    (task, events, src)
}

#[tokio::test(flavor = "multi_thread")]
async fn a_trusted_device_can_send_to_a_hidden_one() {
    let friend = identity();
    let mut rx = TestReceiver::start(Some(only(&friend))).await;
    let to = Recipient::Verified(rx.identity.fingerprint());
    let (sending, _events, _src) = send(&friend, rx.addr(), to);
    rx.next_offer().await.accept();
    sending.await.unwrap().unwrap();
    rx.finished().await;
    assert_eq!(std::fs::read_dir(rx.dir.path()).unwrap().count(), 4);
}

#[tokio::test(flavor = "multi_thread")]
async fn a_stranger_cannot_send_to_a_hidden_device() {
    let mut rx = TestReceiver::start(Some(only(&identity()))).await;
    let to = Recipient::Verified(rx.identity.fingerprint());
    let started = Instant::now();
    let (sending, _events, _src) = send(&identity(), rx.addr(), to);
    let result = sending.await.unwrap();
    assert!(
        matches!(result, Err(Error::Io(_) | Error::Http(_))),
        "{result:?}"
    );
    assert!(started.elapsed() < WAIT);
    assert!(rx.events.try_recv().is_err(), "the user was asked");
}

#[tokio::test(flavor = "multi_thread")]
async fn an_offer_waiting_when_the_device_hides_still_works() {
    let stranger = identity();
    let mut rx = TestReceiver::start(None).await;
    let to = Recipient::Verified(rx.identity.fingerprint());
    let (sending, _events, _src) = send(&stranger, rx.addr(), to);
    let offer = rx.next_offer().await;
    rx.receiver.set_visible_to(Some(HashSet::new()));
    // Others are out already.
    assert_eq!(scan(&identity(), vec![rx.addr()], WAIT, 1).await, []);

    // The files come over further connections, all opened while this device is hidden.
    offer.accept();
    sending.await.unwrap().unwrap();
    rx.finished().await;
    assert_eq!(std::fs::read_dir(rx.dir.path()).unwrap().count(), 4);
    // Now this one is a stranger like any other.
    assert_eq!(scan(&stranger, vec![rx.addr()], WAIT, 1).await, []);
}

#[tokio::test(flavor = "multi_thread")]
async fn a_code_comparison_under_way_when_the_device_hides_still_works() {
    let stranger = identity();
    let mut rx = TestReceiver::start(None).await;
    let confirmation = CodeConfirmation::new();
    let to = Recipient::Unverified {
        listed: None,
        confirmation: confirmation.clone(),
    };
    let (sending, mut events, _src) = send(&stranger, rx.addr(), to);
    assert!(matches!(rx.next().await, ReceiverEvent::Verifying { .. }));
    assert!(matches!(
        timeout(WAIT, events.recv()).await.unwrap(),
        Some(SendEvent::ConfirmCode(_))
    ));
    rx.receiver.set_visible_to(Some(HashSet::new()));
    // Long enough for the sender to repeat its request.
    sleep(Duration::from_millis(2500)).await;
    confirmation.confirm();
    rx.next_offer().await.accept();
    sending.await.unwrap().unwrap();
    rx.finished().await;
}

#[tokio::test(flavor = "multi_thread")]
async fn declining_a_stranger_while_hidden_ends_it() {
    let stranger = identity();
    let mut rx = TestReceiver::start(None).await;
    let to = Recipient::Verified(rx.identity.fingerprint());
    let (sending, _events, _src) = send(&stranger, rx.addr(), to);
    let offer = rx.next_offer().await;
    rx.receiver.set_visible_to(Some(HashSet::new()));
    offer.decline();
    assert!(matches!(sending.await.unwrap(), Err(Error::Declined)));
    assert_eq!(scan(&stranger, vec![rx.addr()], WAIT, 1).await, []);
}

// ---- After the end ----

fn offer_of(files: &[&str]) -> OfferRequest {
    let files = files.iter().map(|id| FileOffer {
        id: (*id).to_owned(),
        name: format!("{id}.bin"),
        size: 5,
        mime: None,
        path: None,
        modified: None,
    });
    OfferRequest {
        sender: DeviceInfo::new("Raw", DeviceType::Desktop),
        files: files.collect(),
        text: None,
        pin: None,
        features: vec!["resume".into(), "batch".into()],
    }
}

/// A stranger whose offer of these files is accepted, and then the device hides.
async fn accepted(
    rx: &mut TestReceiver,
    stranger: &Identity,
    files: &[&str],
) -> (Connection, OfferResponse) {
    rx.receiver.set_visible_to(None);
    let mut conn = connect(stranger, rx.addr(), None).await.unwrap();
    let request = offer_of(files);
    let (offer, ()) = tokio::join!(conn.offer(&request), async {
        rx.next_offer().await.accept();
    });
    rx.receiver.set_visible_to(Some(HashSet::new()));
    (conn, offer.unwrap())
}

/// A stranger that is not cut off yet, but wants more than the end of what it had.
async fn finds_nobody(rx: &TestReceiver, stranger: &Identity) {
    let to = rx.addr();
    assert_eq!(scan(stranger, vec![to], WAIT, 1).await, []);
    let mut conn = connect(stranger, to, None).await.unwrap();
    let refused = conn.offer(&offer_of(&["again"])).await;
    let cut_off = matches!(refused, Err(Error::Http(_) | Error::Io(_)));
    assert!(cut_off, "{refused:?}");
    let mut conn = connect(stranger, to, None).await.unwrap();
    let refused = conn.verify(&device()).await;
    let cut_off = matches!(refused, Err(Error::Http(_) | Error::Io(_)));
    assert!(cut_off, "{refused:?}");
}

/// The answer to the last request was lost, so the sender asks again on a new connection.
#[tokio::test(flavor = "multi_thread")]
async fn a_stranger_still_learns_that_its_transfer_finished() {
    let stranger = identity();
    let mut rx = TestReceiver::start(None).await;
    let (mut conn, offer) = accepted(&mut rx, &stranger, &["a"]).await;
    let (session, token) = (&offer.session, &offer.tokens["a"]);
    let src = tempfile::NamedTempFile::new().unwrap();
    std::fs::write(src.path(), b"hello").unwrap();
    let sha256 = conn
        .upload(session, "a", token, src.path(), 5, Arc::new(|_| {}))
        .await
        .unwrap();
    conn.complete(session, "a", sha256).await.unwrap();
    rx.finished().await;
    drop(conn);

    let mut again = connect(&stranger, rx.addr(), None).await.unwrap();
    again.complete(session, "a", sha256).await.unwrap();
    let status = again.upload_status(session, "a", token).await.unwrap();
    assert!(status.complete);
    finds_nobody(&rx, &stranger).await;
    // Nobody else gets as much as a connection.
    assert!(connect(&identity(), rx.addr(), None).await.is_err());
    while let Ok(event) = rx.events.try_recv() {
        assert!(!matches!(event, ReceiverEvent::Offer(_)), "{event:?}");
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn a_stranger_still_learns_that_its_transfer_was_cancelled() {
    let stranger = identity();
    let mut rx = TestReceiver::start(None).await;
    let (mut conn, offer) = accepted(&mut rx, &stranger, &["a"]).await;
    let (session, token) = (&offer.session, &offer.tokens["a"]);
    assert!(rx.receiver.cancel(session));
    // On the connection it had, and on a new one.
    let mut again = connect(&stranger, rx.addr(), None).await.unwrap();
    for conn in [&mut conn, &mut again] {
        let result = conn.upload_status(session, "a", token).await;
        assert!(matches!(result, Err(Error::Cancelled)), "{result:?}");
    }
    finds_nobody(&rx, &stranger).await;
}

#[tokio::test(flavor = "multi_thread")]
async fn only_a_few_strangers_are_remembered() {
    let mut rx = TestReceiver::start(None).await;
    let strangers: Vec<_> = (0..9).map(|_| identity()).collect();
    for stranger in &strangers {
        let (_conn, offer) = accepted(&mut rx, stranger, &["a"]).await;
        assert!(rx.receiver.cancel(&offer.session));
    }
    assert!(connect(&strangers[0], rx.addr(), None).await.is_err());
    for stranger in &strangers[1..] {
        connect(stranger, rx.addr(), None).await.unwrap();
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn declining_during_a_code_comparison_while_hidden_says_so() {
    let stranger = identity();
    let mut rx = TestReceiver::start(None).await;
    let confirmation = CodeConfirmation::new();
    let to = Recipient::Unverified {
        listed: None,
        confirmation: confirmation.clone(),
    };
    let (sending, _events, _src) = send(&stranger, rx.addr(), to);
    let ReceiverEvent::Verifying { session, .. } = rx.next().await else {
        panic!("no code comparison");
    };
    rx.receiver.set_visible_to(Some(HashSet::new()));
    assert!(rx.receiver.decline(&session));
    // Whether its user confirms or not.
    confirmation.confirm();
    let result = timeout(WAIT, sending).await.unwrap().unwrap();
    assert!(matches!(result, Err(Error::Declined)), "{result:?}");
    finds_nobody(&rx, &stranger).await;
}
