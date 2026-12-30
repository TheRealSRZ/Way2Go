//! The receiver's defences against connections that hog it: per-address connection limits,
//! handshake and idle timeouts.

use std::net::{Ipv4Addr, SocketAddr};
use std::sync::Arc;
use std::time::Duration;

use tokio::io::AsyncReadExt;
use tokio::net::TcpStream;
use tokio::time::{Instant, timeout};
use way2go_core::transfer::{Connection, FileOffer, OfferRequest, connect};
use way2go_core::{DeviceInfo, DeviceType, Identity, Receiver, ReceiverConfig, ReceiverEvent};

struct Server {
    receiver: Receiver,
    dir: tempfile::TempDir,
}

async fn server(adjust: impl FnOnce(&mut ReceiverConfig)) -> Server {
    let dir = tempfile::tempdir().unwrap();
    let mut config = ReceiverConfig::new(
        DeviceInfo::new("Receiver PC", DeviceType::Desktop),
        dir.path(),
    );
    adjust(&mut config);
    let (receiver, _events) = Receiver::bind(
        Arc::new(Identity::generate().unwrap()),
        config,
        SocketAddr::from((Ipv4Addr::LOCALHOST, 0)),
    )
    .await
    .unwrap();
    Server { receiver, dir }
}

/// Connects and checks the connection works with one request.
async fn working(identity: &Identity, addr: SocketAddr) -> Option<Connection> {
    let mut conn = connect(identity, addr, None).await.ok()?;
    conn.info().await.ok()?;
    Some(conn)
}

/// Retries `working` for a few seconds, for slots the receiver frees once it notices a close.
async fn eventually_working(identity: &Identity, addr: SocketAddr) -> Connection {
    let deadline = Instant::now() + Duration::from_secs(10);
    loop {
        if let Some(conn) = working(identity, addr).await {
            return conn;
        }
        assert!(Instant::now() < deadline, "the slot was never freed");
        tokio::time::sleep(Duration::from_millis(100)).await;
    }
}

#[tokio::test]
async fn one_address_gets_a_bounded_number_of_connections() {
    let s = server(|_| {}).await;
    let addr = s.receiver.local_addr();
    let me = Identity::generate().unwrap();

    // A sender's worst case fits: 3 uploads, the offer or a cancel, 3 resumes whose old
    // connections are not yet noticed as dead, and a scan.
    assert_eq!(way2go_core::transfer::MAX_CONNECTIONS_PER_IP, 8);
    let mut open = Vec::new();
    for n in 0..8 {
        let conn = working(&me, addr)
            .await
            .unwrap_or_else(|| panic!("connection {n} was refused"));
        open.push(conn);
    }
    // One more from the same address is closed at once.
    assert!(
        working(&me, addr).await.is_none(),
        "a ninth connection got in"
    );

    // Closing one frees its slot.
    open.pop();
    open.push(eventually_working(&me, addr).await);
    assert_eq!(open.len(), 8);
}

#[tokio::test]
async fn silent_connections_are_closed_after_the_handshake_timeout() {
    let s = server(|c| {
        c.handshake_timeout = Duration::from_millis(300);
        c.max_connections_per_ip = 1;
    })
    .await;
    let addr = s.receiver.local_addr();
    let me = Identity::generate().unwrap();

    // Connects but never starts TLS, holding this address's only slot.
    let mut silent = TcpStream::connect(addr).await.unwrap();
    tokio::time::sleep(Duration::from_millis(50)).await;
    assert!(working(&me, addr).await.is_none(), "the slot was not taken");

    let started = Instant::now();
    let mut buf = [0u8; 16];
    let read = timeout(Duration::from_secs(5), silent.read(&mut buf))
        .await
        .expect("the receiver kept a silent connection open");
    assert!(matches!(read, Ok(0) | Err(_)), "{read:?}");
    assert!(started.elapsed() < Duration::from_secs(3));

    // And the slot is free again.
    eventually_working(&me, addr).await;
}

#[tokio::test]
async fn idle_kept_alive_connections_are_closed() {
    let s = server(|c| c.idle_timeout = Duration::from_millis(400)).await;
    let addr = s.receiver.local_addr();
    let me = Identity::generate().unwrap();

    let mut conn = working(&me, addr).await.unwrap();
    // Requests within the limit keep the connection.
    for _ in 0..3 {
        tokio::time::sleep(Duration::from_millis(100)).await;
        conn.info().await.unwrap();
    }
    // Going quiet for longer closes it.
    tokio::time::sleep(Duration::from_millis(1200)).await;
    assert!(conn.info().await.is_err(), "an idle connection stayed open");
}

fn one_file(size: u64) -> OfferRequest {
    OfferRequest {
        sender: DeviceInfo::new("Sender", DeviceType::Phone),
        files: vec![FileOffer {
            id: "1".into(),
            name: "a.bin".into(),
            size,
            mime: None,
            path: None,
            modified: None,
        }],
        text: None,
        pin: None,
        features: vec!["resume".into()],
    }
}

/// A receiver whose user accepts everything.
async fn accepting(adjust: impl FnOnce(&mut ReceiverConfig)) -> Server {
    let dir = tempfile::tempdir().unwrap();
    let mut config = ReceiverConfig::new(
        DeviceInfo::new("Receiver PC", DeviceType::Desktop),
        dir.path(),
    );
    adjust(&mut config);
    let (receiver, mut events) = Receiver::bind(
        Arc::new(Identity::generate().unwrap()),
        config,
        SocketAddr::from((Ipv4Addr::LOCALHOST, 0)),
    )
    .await
    .unwrap();
    tokio::spawn(async move {
        while let Some(event) = events.recv().await {
            if let ReceiverEvent::Offer(offer) = event {
                offer.accept();
            }
        }
    });
    Server { receiver, dir }
}

#[tokio::test]
async fn accepted_offers_do_not_lock_anyone_out() {
    let s = accepting(|_| {}).await;
    let me = Identity::generate().unwrap();
    let mut conn = connect(&me, s.receiver.local_addr(), None).await.unwrap();
    // More than the 20 unanswered questions a minute that lock everyone out.
    for n in 0..25 {
        let answer = conn.offer(&one_file(5)).await;
        let session = answer.unwrap_or_else(|e| panic!("offer {n}: {e}")).session;
        conn.cancel(&session).await.unwrap();
    }
}

/// A sender whose connection drops while a file with the wrong hash is being deleted must not leave
/// the receiver busy.
#[test]
fn a_drop_after_a_wrong_hash_frees_the_receiver() {
    // One thread for blocking work, so that the test can keep the disk busy.
    let runtime = tokio::runtime::Builder::new_multi_thread()
        .worker_threads(2)
        .max_blocking_threads(1)
        .enable_all()
        .build()
        .unwrap();
    runtime.block_on(async {
        let s = accepting(|_| {}).await;
        let source = s.dir.path().join("source");
        std::fs::write(&source, b"hello").unwrap();
        let addr = s.receiver.local_addr();
        let me = Identity::generate().unwrap();
        let mut conn = connect(&me, addr, None).await.unwrap();
        let answer = conn.offer(&one_file(5)).await.unwrap();
        let (session, token) = (answer.session, answer.tokens["1"].clone());
        conn.upload(&session, "1", &token, &source, 5, Arc::new(|_| {}))
            .await
            .unwrap();

        tokio::task::spawn_blocking(|| std::thread::sleep(Duration::from_millis(500)));
        let complete = conn.complete(&session, "1", [0; 32]);
        let _ = timeout(Duration::from_millis(200), complete).await;
        drop(conn);
        tokio::time::sleep(Duration::from_millis(600)).await;

        // The same device may start over, unless one of its files counts as busy.
        let mut again = connect(&me, addr, None).await.unwrap();
        again.offer(&one_file(5)).await.unwrap();
    });
}

#[tokio::test]
async fn internet_addresses_are_not_connected_to() {
    let me = Identity::generate().unwrap();
    let started = Instant::now();
    let answer = connect(&me, "203.0.113.9:52020".parse().unwrap(), None).await;
    assert!(answer.is_err());
    assert!(started.elapsed() < Duration::from_secs(2));
}
