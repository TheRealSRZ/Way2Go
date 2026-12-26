//! Measures how fast folders arrive, at several round-trip times. Not run by default:
//!
//! ```text
//! cargo test --release -p way2go_core --test speed -- --ignored --nocapture
//! ```
//!
//! Both ends run on this machine, joined by a relay that holds every byte back for half the round
//! trip. It writes about 10 GB below the temporary folder (`TMPDIR`), at most 2 GB at a time.

use std::net::{Ipv4Addr, SocketAddr};
use std::path::Path;
use std::sync::Arc;
use std::time::{Duration, Instant};

use tokio::io::{AsyncReadExt, AsyncWriteExt};
use tokio::net::{TcpListener, TcpStream};
use tokio::sync::mpsc;
use tokio_util::sync::CancellationToken;
use way2go_core::transfer::collect_files;
use way2go_core::{
    DeviceInfo, DeviceType, Identity, Receiver, ReceiverConfig, ReceiverEvent, Recipient,
    SendOptions, send_files,
};

/// Copies one direction of a connection, `delay` late.
async fn copy_late(
    mut from: impl AsyncReadExt + Unpin,
    mut to: impl AsyncWriteExt + Unpin + Send + 'static,
    delay: Duration,
) {
    // Bounded, but far more than what is under way at any speed measured here.
    let (tx, mut rx) = mpsc::channel::<(Instant, Vec<u8>)>(1024);
    let writer = tokio::spawn(async move {
        while let Some((due, data)) = rx.recv().await {
            tokio::time::sleep_until(due.into()).await;
            if to.write_all(&data).await.is_err() {
                return;
            }
        }
        let _ = to.shutdown().await;
    });
    let mut buf = vec![0u8; 64 << 10];
    while let Ok(n @ 1..) = from.read(&mut buf).await {
        let due = Instant::now() + delay;
        if tx.send((due, buf[..n].to_vec())).await.is_err() {
            break;
        }
    }
    drop(tx);
    let _ = writer.await;
}

/// A relay to `target` with a round trip of `rtt` on top of the machine's own.
async fn slow_link(target: SocketAddr, rtt: Duration) -> SocketAddr {
    let listener = TcpListener::bind((Ipv4Addr::LOCALHOST, 0)).await.unwrap();
    let addr = listener.local_addr().unwrap();
    tokio::spawn(async move {
        while let Ok((client, _)) = listener.accept().await {
            let server = TcpStream::connect(target).await.unwrap();
            client.set_nodelay(true).unwrap();
            server.set_nodelay(true).unwrap();
            let (client_rx, client_tx) = client.into_split();
            let (server_rx, server_tx) = server.into_split();
            tokio::spawn(copy_late(client_rx, server_tx, rtt / 2));
            tokio::spawn(copy_late(server_rx, client_tx, rtt / 2));
        }
    });
    addr
}

/// Sends `folder` and returns how long it took, from connecting to the last confirmation.
async fn measure(folder: &Path, rtt: Duration) -> Duration {
    let files = collect_files(&[folder.to_path_buf()]).unwrap();
    let count = files.len();
    let dir = tempfile::tempdir().unwrap();
    let identity = Arc::new(Identity::generate().unwrap());
    let recipient = Recipient::Verified(identity.fingerprint());
    let (receiver, mut events) = Receiver::bind(
        identity,
        ReceiverConfig::new(DeviceInfo::new("PC", DeviceType::Desktop), dir.path()),
        SocketAddr::from((Ipv4Addr::LOCALHOST, 0)),
    )
    .await
    .unwrap();
    let addr = if rtt.is_zero() {
        receiver.local_addr()
    } else {
        slow_link(receiver.local_addr(), rtt).await
    };
    let counting = tokio::spawn(async move {
        let mut saved = 0;
        while let Some(event) = events.recv().await {
            match event {
                ReceiverEvent::Offer(offer) => offer.accept(),
                ReceiverEvent::FileReceived { .. } => saved += 1,
                ReceiverEvent::Finished { .. } => break,
                _ => {}
            }
        }
        saved
    });
    let (tx, _events) = mpsc::unbounded_channel();
    let started = Instant::now();
    send_files(
        Arc::new(Identity::generate().unwrap()),
        addr,
        recipient,
        files,
        SendOptions::new(DeviceInfo::new("Phone", DeviceType::Phone)),
        tx,
        CancellationToken::new(),
    )
    .await
    .unwrap();
    let took = started.elapsed();
    assert_eq!(counting.await.unwrap(), count);
    took
}

/// Writes files of these sizes, 100 to a subfolder.
fn fill(folder: &Path, sizes: impl IntoIterator<Item = usize>) {
    for (i, size) in sizes.into_iter().enumerate() {
        let dir = folder.join(format!("{:03}", i / 100));
        std::fs::create_dir_all(&dir).unwrap();
        let data: Vec<u8> = (0..size).map(|n| (n * 31 + i).to_le_bytes()[0]).collect();
        std::fs::write(dir.join(format!("{i}.bin")), data).unwrap();
    }
}

#[tokio::test(flavor = "multi_thread")]
#[ignore = "a benchmark that writes gigabytes; run it by hand in a release build"]
async fn measure_folders() {
    let wanted = std::env::var("SPEED_CASE").unwrap_or_default();
    let mixed = (0..600).map(|i| match i % 60 {
        0 => 30 << 20,
        n if n % 6 == 0 => 3 << 20,
        n => 1000 + n * 5000,
    });
    let cases: [(&str, Vec<usize>); 4] = [
        ("1,000 x 20 KB", vec![20_000; 1000]),
        ("10,000 x 2 KB", vec![2_000; 10_000]),
        ("600 mixed, 1 KB to 30 MB", mixed.collect()),
        ("1 x 1 GiB", vec![1 << 30]),
    ];
    for (name, sizes) in cases {
        if !name.contains(&wanted) {
            continue;
        }
        let src = tempfile::tempdir().unwrap();
        fill(&src.path().join("Folder"), sizes);
        for rtt in [0, 10] {
            let mut best = Duration::MAX;
            for _ in 0..3 {
                let took = measure(&src.path().join("Folder"), Duration::from_millis(rtt)).await;
                best = best.min(took);
            }
            println!("{name:<26} {rtt:>3} ms round trip: {best:.2?}");
        }
    }
}
