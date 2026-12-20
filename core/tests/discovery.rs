//! Discovery between two instances on one machine, over 127.0.0.1.

use std::net::{Ipv4Addr, SocketAddr, UdpSocket};
use std::time::Duration;

use tokio::sync::mpsc::UnboundedReceiver;
use tokio::time::timeout;
use way2go_core::discovery::MULTICAST_GROUP;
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
    let id = Identity::generate().unwrap();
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
            if let Some(DiscoveryEvent::Found(peer)) = events.recv().await {
                if peer.fingerprint == fp {
                    return peer.addr;
                }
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
    let id = Identity::generate().unwrap();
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
