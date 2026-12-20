//! Subnet scan: the fallback when a network drops multicast hellos.
//!
//! Each candidate address gets a full secure connection (post-quantum TLS and channel binding)
//! followed by `GET /api/v1/info`, so every device found has already proven its identity.

use std::net::SocketAddr;
use std::time::Duration;

use futures_util::StreamExt;

use crate::identity::{Fingerprint, Identity};
use crate::transfer::{InfoResponse, connect};

/// A device that answered the scan.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ScanHit {
    /// Where it answered.
    pub addr: SocketAddr,
    /// The fingerprint it proved over the secure channel.
    pub fingerprint: Fingerprint,
    /// What it says about itself.
    pub info: InfoResponse,
}

/// Probes every address in `targets` at once (up to `concurrency` in flight) and returns the
/// Way2Go devices that answered within `per_host` each.
pub async fn scan(
    identity: &Identity,
    targets: Vec<SocketAddr>,
    per_host: Duration,
    concurrency: usize,
) -> Vec<ScanHit> {
    let mut hits: Vec<ScanHit> = futures_util::stream::iter(targets)
        .map(|addr| async move {
            let probe = async {
                let mut conn = connect(identity, addr, None).await?;
                let info = conn.info().await?;
                let fingerprint = conn.peer().peer_fingerprint;
                if info.fingerprint != fingerprint {
                    return Err(crate::Error::FingerprintMismatch);
                }
                Ok::<_, crate::Error>(ScanHit {
                    addr,
                    fingerprint,
                    info,
                })
            };
            tokio::time::timeout(per_host, probe).await.ok()?.ok()
        })
        .buffer_unordered(concurrency.max(1))
        .filter_map(|hit| async move { hit })
        .collect()
        .await;
    hits.sort_by_key(|h| h.addr);
    hits
}
