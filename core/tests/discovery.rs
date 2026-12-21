//! Discovery between two instances on one machine, over 127.0.0.1.

use std::net::{Ipv4Addr, SocketAddr, UdpSocket};
use std::sync::Arc;
use std::time::Duration;

use tokio::sync::mpsc::UnboundedReceiver;
use tokio::time::timeout;
use way2go_core::discovery::{Hello, MULTICAST_GROUP};
use way2go_core::{
    DeviceInfo, DeviceType, Discovery, DiscoveryConfig, DiscoveryEvent, Fingerprint, Identity,
};

fn free_udp_port() -> u16 {
    UdpSocket::bind("127.0.0.1:0")
        .unwrap()
        .local_addr()
        .unwrap()
        .port()
}

fn start(
    name: &str,
    service_port: u16,
    config: DiscoveryConfig,
) -> (Discovery, UnboundedReceiver<DiscoveryEvent>, Fingerprint) {
    let id = Arc::new(Identity::generate().unwrap());
    let fp = id.fingerprint();
    let (discovery, events) = Discovery::start(
        &id,
        &DeviceInfo::new(name, DeviceType::Desktop),
        service_port,
        config,
    )
    .unwrap();
    (discovery, events, fp)
}

/// Waits for a `Found` event for `fp` and returns the peer's advertised address.
async fn wait_for(events: &mut UnboundedReceiver<DiscoveryEvent>, fp: Fingerprint) -> SocketAddr {
    timeout(Duration::from_secs(10), async {
        loop {
            if let Some(DiscoveryEvent::Found(peer)) = events.recv().await
                && peer.fingerprint == fp
            {
                return peer.addr;
            }
        }
    })
    .await
    .expect("peer was not discovered in time")
}

#[tokio::test]
async fn direct_probe_finds_a_device_and_gets_a_reply() {
    // No multicast at all: the typed-IP path.
    let config = |port| DiscoveryConfig {
        port,
        interfaces: Some(vec![]),
        ..DiscoveryConfig::default()
    };
    let (a, mut a_events, a_fp) = start("Alpha", 40001, config(0));
    let (b, mut b_events, b_fp) = start("Bravo", 40002, config(0));

    a.probe(SocketAddr::from((Ipv4Addr::LOCALHOST, b.local_port())));

    // B hears A's probe, and A hears B's reply.
    let a_addr = wait_for(&mut b_events, a_fp).await;
    let b_addr = wait_for(&mut a_events, b_fp).await;
    assert_eq!(a_addr, SocketAddr::from((Ipv4Addr::LOCALHOST, 40001)));
    assert_eq!(b_addr, SocketAddr::from((Ipv4Addr::LOCALHOST, 40002)));
    assert_eq!(a.peers().len(), 1);
    assert_eq!(b.peers()[0].name, "Alpha");
}

#[tokio::test]
async fn multicast_announcements_find_each_other() {
    // Both instances share one discovery port, as two apps on one PC would.
    let port = free_udp_port();
    let config = DiscoveryConfig {
        group: MULTICAST_GROUP,
        port,
        interfaces: Some(vec![Ipv4Addr::LOCALHOST]),
        announce_interval: Duration::from_millis(200),
        ..DiscoveryConfig::default()
    };
    let (_a, mut a_events, a_fp) = start("Alpha", 40011, config.clone());
    let (_b, mut b_events, b_fp) = start("Bravo", 40012, config);

    assert_eq!(wait_for(&mut b_events, a_fp).await.port(), 40011);
    assert_eq!(wait_for(&mut a_events, b_fp).await.port(), 40012);
}

#[tokio::test]
async fn silent_devices_are_reported_lost() {
    let config = |port| DiscoveryConfig {
        port,
        interfaces: Some(vec![]),
        peer_timeout: Duration::from_millis(300),
        ..DiscoveryConfig::default()
    };
    let (a, _a_events, a_fp) = start("Alpha", 40021, config(0));
    let (b, mut b_events, _) = start("Bravo", 40022, config(0));
    a.probe(SocketAddr::from((Ipv4Addr::LOCALHOST, b.local_port())));
    wait_for(&mut b_events, a_fp).await;
    drop(a);

    let lost = timeout(Duration::from_secs(5), async {
        loop {
            if let Some(DiscoveryEvent::Lost(fp)) = b_events.recv().await {
                return fp;
            }
        }
    })
    .await
    .unwrap();
    assert_eq!(lost, a_fp);
    assert_eq!(b.peers(), Vec::new());
}

#[tokio::test]
async fn looking_only_devices_get_answers_but_are_not_listed() {
    let config = |port| DiscoveryConfig {
        port,
        interfaces: Some(vec![]),
        ..DiscoveryConfig::default()
    };
    let (looker, mut looker_events, _) = start("Looker", 0, config(0));
    let (receiver, _receiver_events, receiver_fp) = start("Receiver", 40031, config(0));
    looker.probe(SocketAddr::from((
        Ipv4Addr::LOCALHOST,
        receiver.local_port(),
    )));
    wait_for(&mut looker_events, receiver_fp).await;
    assert_eq!(receiver.peers(), Vec::new());
}

#[tokio::test]
async fn renaming_reaches_peers() {
    let config = |port| DiscoveryConfig {
        port,
        interfaces: Some(vec![]),
        ..DiscoveryConfig::default()
    };
    let id = Arc::new(Identity::generate().unwrap());
    let a_fp = id.fingerprint();
    let (a, _a_events) = Discovery::start(
        &id,
        &DeviceInfo::new("Old name", DeviceType::Phone),
        40011,
        config(0),
    )
    .unwrap();
    let (b, mut b_events, _) = start("Bravo", 40012, config(0));
    let to_b = SocketAddr::from((Ipv4Addr::LOCALHOST, b.local_port()));

    a.probe(to_b);
    wait_for(&mut b_events, a_fp).await;
    assert_eq!(b.peers()[0].name, "Old name");

    a.set_device(&id, &DeviceInfo::new("New name", DeviceType::Phone))
        .unwrap();
    a.probe(to_b);
    let addr = wait_for(&mut b_events, a_fp).await;
    assert_eq!(addr, SocketAddr::from((Ipv4Addr::LOCALHOST, 40011)));
    assert_eq!(b.peers()[0].name, "New name");
}

#[tokio::test]
async fn interfaces_that_appear_later_are_joined_and_announced_on() {
    // Both start with no interfaces, as a phone before its hotspot is on. The announce
    // interval is long, so only the change itself can make them find each other quickly.
    let port = free_udp_port();
    let config = DiscoveryConfig {
        port,
        interfaces: Some(vec![]),
        announce_interval: Duration::from_secs(3600),
        ..DiscoveryConfig::default()
    };
    let (a, mut a_events, a_fp) = start("Alpha", 40041, config.clone());
    let (b, mut b_events, b_fp) = start("Bravo", 40042, config);

    b.set_interfaces(Some(vec![Ipv4Addr::LOCALHOST]));
    // Let B join before A announces, so A's first announcement is heard.
    tokio::time::sleep(Duration::from_millis(200)).await;
    a.set_interfaces(Some(vec![Ipv4Addr::LOCALHOST]));

    assert_eq!(wait_for(&mut b_events, a_fp).await.port(), 40041);
    // B answers A's announcement by unicast.
    assert_eq!(wait_for(&mut a_events, b_fp).await.port(), 40042);
}

/// A plain UDP socket standing in for another device (or an attacker) on loopback.
fn raw_socket() -> tokio::net::UdpSocket {
    let socket = UdpSocket::bind("127.0.0.1:0").unwrap();
    socket.set_nonblocking(true).unwrap();
    tokio::net::UdpSocket::from_std(socket).unwrap()
}

#[tokio::test]
async fn replayed_hellos_get_one_reply_not_a_storm() {
    let config = DiscoveryConfig {
        port: 0,
        interfaces: Some(vec![]),
        ..DiscoveryConfig::default()
    };
    let (target, _events, _) = start("Target", 40051, config);
    let to = SocketAddr::from((Ipv4Addr::LOCALHOST, target.local_port()));

    let other = Identity::generate().unwrap();
    let hello = Hello::new(
        &other,
        &DeviceInfo::new("Other", DeviceType::Phone),
        40052,
        true,
    )
    .encode(&other)
    .unwrap();
    let attacker = raw_socket();
    for _ in 0..50 {
        attacker.send_to(&hello, to).await.unwrap();
    }

    let mut replies = 0;
    let mut buf = [0u8; 2048];
    while let Ok(Ok(_)) = timeout(Duration::from_millis(600), attacker.recv_from(&mut buf)).await {
        replies += 1;
    }
    assert!(
        (1..=2).contains(&replies),
        "{replies} replies to 50 identical hellos"
    );
}

#[tokio::test]
async fn junk_and_oversized_datagrams_do_not_stop_discovery() {
    let config = |port| DiscoveryConfig {
        port,
        interfaces: Some(vec![]),
        ..DiscoveryConfig::default()
    };
    let (a, _a_events, a_fp) = start("Alpha", 40061, config(0));
    let (b, mut b_events, _) = start("Bravo", 40062, config(0));
    let to_b = SocketAddr::from((Ipv4Addr::LOCALHOST, b.local_port()));

    let junk = raw_socket();
    junk.send_to(&[b'{'; 4000], to_b).await.unwrap();
    junk.send_to(&[0xff; 1000], to_b).await.unwrap();
    junk.send_to(b"{\"v\":1,\"suite\":\"w2g-pq1\"}", to_b)
        .await
        .unwrap();

    a.probe(to_b);
    wait_for(&mut b_events, a_fp).await;
}

#[tokio::test]
async fn incompatible_devices_are_reported_once_not_per_packet() {
    let config = DiscoveryConfig {
        port: 0,
        interfaces: Some(vec![]),
        ..DiscoveryConfig::default()
    };
    let (target, mut events, _) = start("Target", 40071, config);
    let to = SocketAddr::from((Ipv4Addr::LOCALHOST, target.local_port()));

    let future = Identity::generate().unwrap();
    let mut hello = Hello::new(
        &future,
        &DeviceInfo::new("Future", DeviceType::Phone),
        1,
        true,
    );
    hello.v = 99;
    let bytes = hello.encode(&future).unwrap();
    let sender = raw_socket();
    for _ in 0..5 {
        sender.send_to(&bytes, to).await.unwrap();
    }

    let mut incompatible = 0;
    while let Ok(Some(event)) = timeout(Duration::from_millis(600), events.recv()).await {
        if let DiscoveryEvent::Incompatible { version, name, .. } = event {
            assert_eq!(version, 99);
            assert_eq!(name, "Future");
            incompatible += 1;
        }
    }
    assert_eq!(incompatible, 1);
}

/// A device whose transfer server proves its identity, and whose discovery can be pointed at an
/// observer.
struct RealDevice {
    _receiver: way2go_core::Receiver,
    discovery: Discovery,
    fingerprint: Fingerprint,
    port: u16,
    _dir: tempfile::TempDir,
}

async fn real_device() -> RealDevice {
    let id = Arc::new(Identity::generate().unwrap());
    let dir = tempfile::tempdir().unwrap();
    let device = DeviceInfo::new("Real", DeviceType::Desktop);
    let (receiver, _events) = way2go_core::Receiver::bind(
        id.clone(),
        way2go_core::ReceiverConfig::new(device.clone(), dir.path()),
        SocketAddr::from((Ipv4Addr::LOCALHOST, 0)),
    )
    .await
    .unwrap();
    let port = receiver.local_addr().port();
    let (discovery, _found) = Discovery::start(
        &id,
        &device,
        port,
        DiscoveryConfig {
            port: 0,
            interfaces: Some(vec![]),
            ..DiscoveryConfig::default()
        },
    )
    .unwrap();
    RealDevice {
        _receiver: receiver,
        discovery,
        fingerprint: id.fingerprint(),
        port,
        _dir: dir,
    }
}

/// A hello claiming `fingerprint`, validly signed by a key that is not that device's, and
/// pointing at `port`.
fn forged_hello(fingerprint: Fingerprint, port: u16) -> Vec<u8> {
    let forger = Identity::generate().unwrap();
    let mut hello = Hello::new(
        &forger,
        &DeviceInfo::new("Real", DeviceType::Desktop),
        port,
        false,
    );
    hello.fingerprint = fingerprint;
    let datagram = hello.encode(&forger).unwrap();
    // The signature is valid: it is only the fingerprint that is not the signer's.
    assert_eq!(Hello::decode(&datagram).unwrap().fingerprint, fingerprint);
    datagram
}

/// Waits until `fp` is listed at `port`.
async fn wait_listed_at(
    events: &mut UnboundedReceiver<DiscoveryEvent>,
    fp: Fingerprint,
    port: u16,
) {
    timeout(Duration::from_secs(15), async {
        loop {
            if let Some(DiscoveryEvent::Found(peer)) = events.recv().await
                && peer.fingerprint == fp
                && peer.addr.port() == port
            {
                return;
            }
        }
    })
    .await
    .unwrap_or_else(|_| panic!("{fp:?} was never listed at port {port}"));
}

fn observer() -> (Discovery, UnboundedReceiver<DiscoveryEvent>, UdpSocket) {
    let (o, events, _) = start(
        "Observer",
        0,
        DiscoveryConfig {
            port: 0,
            interfaces: Some(vec![]),
            ..DiscoveryConfig::default()
        },
    );
    let forger = UdpSocket::bind("127.0.0.1:0").unwrap();
    forger
        .connect(SocketAddr::from((Ipv4Addr::LOCALHOST, o.local_port())))
        .unwrap();
    (o, events, forger)
}

#[tokio::test]
async fn a_forger_announcing_first_cannot_hide_the_real_device() {
    let real = real_device().await;
    let (o, mut events, attacker) = observer();
    let forged = forged_hello(real.fingerprint, 9);

    attacker.send(&forged).unwrap();
    wait_listed_at(&mut events, real.fingerprint, 9).await;

    // The real device's hello conflicts; a secure check settles it in the real device's favour.
    real.discovery
        .probe(SocketAddr::from((Ipv4Addr::LOCALHOST, o.local_port())));
    wait_listed_at(&mut events, real.fingerprint, real.port).await;

    // From now on the forger's hellos are dropped without another check.
    for _ in 0..3 {
        attacker.send(&forged).unwrap();
        tokio::time::sleep(Duration::from_millis(100)).await;
    }
    let listed = o.peers();
    assert_eq!(listed.len(), 1);
    assert_eq!(listed[0].addr.port(), real.port);
}

#[tokio::test]
async fn a_forger_cannot_take_over_a_listed_device() {
    let real = real_device().await;
    let (o, mut events, attacker) = observer();
    real.discovery
        .probe(SocketAddr::from((Ipv4Addr::LOCALHOST, o.local_port())));
    wait_listed_at(&mut events, real.fingerprint, real.port).await;

    let forged = forged_hello(real.fingerprint, 9);
    for _ in 0..10 {
        attacker.send(&forged).unwrap();
        tokio::time::sleep(Duration::from_millis(100)).await;
    }
    let listed = o.peers();
    assert_eq!(listed.len(), 1);
    assert_eq!(listed[0].addr.port(), real.port);
    while let Ok(event) = events.try_recv() {
        assert!(
            !matches!(&event, DiscoveryEvent::Found(p) if p.addr.port() == 9),
            "the forger was listed: {event:?}"
        );
        assert!(!matches!(event, DiscoveryEvent::Lost(_)), "{event:?}");
    }
}
