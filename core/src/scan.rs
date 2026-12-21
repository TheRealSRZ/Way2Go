//! Subnet scan: the fallback when a network drops multicast hellos.
//!
//! Each candidate address gets a full secure connection (post-quantum TLS and channel binding)
//! followed by `GET /api/v1/info`, so every device found has already proven its identity.
//!
//! A scan's cost is bounded: at most [`MAX_SCAN_TARGETS`] addresses, [`MAX_CONCURRENCY`] in
//! flight and [`MAX_PER_HOST`] each, so it always ends within [`worst_case_duration`].

use std::net::{Ipv4Addr, SocketAddr};
use std::time::Duration;

use futures_util::StreamExt;

use crate::identity::{Fingerprint, Identity};
use crate::net::{LocalInterface, scan_hosts};
use crate::transfer::{InfoResponse, connect};

/// Most addresses one scan probes: four /24 networks' worth. More are dropped.
pub const MAX_SCAN_TARGETS: usize = 1024;
/// Most probes in flight at once. Higher would mostly fill the phone's or router's ARP table
/// with unanswered requests; hotspots in particular handle bursts poorly.
pub const MAX_CONCURRENCY: usize = 64;
/// Longest time one address may take, connection and handshake included.
pub const MAX_PER_HOST: Duration = Duration::from_secs(10);
/// Time per address the apps use: enough for a phone's post-quantum handshake over a busy
/// hotspot, short enough that a /24 takes at most about 12 seconds.
pub const DEFAULT_PER_HOST: Duration = Duration::from_secs(3);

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

/// Probes every address in `targets` (up to `concurrency` in flight) and returns the Way2Go
/// devices that answered within `per_host` each.
///
/// Repeated addresses are probed once. `targets` beyond [`MAX_SCAN_TARGETS`] are dropped,
/// `concurrency` is kept between 1 and [`MAX_CONCURRENCY`] and `per_host` at most
/// [`MAX_PER_HOST`], so the scan ends within [`worst_case_duration`].
pub async fn scan(
    identity: &Identity,
    mut targets: Vec<SocketAddr>,
    per_host: Duration,
    concurrency: usize,
) -> Vec<ScanHit> {
    targets.sort_unstable();
    targets.dedup();
    targets.truncate(MAX_SCAN_TARGETS);
    let per_host = per_host.min(MAX_PER_HOST);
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
        .buffer_unordered(concurrency.clamp(1, MAX_CONCURRENCY))
        .filter_map(|hit| async move { hit })
        .collect()
        .await;
    hits.sort_by_key(|h| h.addr);
    hits
}

/// The longest a [`scan`] of `targets` addresses can take with these settings.
#[must_use]
pub fn worst_case_duration(targets: usize, per_host: Duration, concurrency: usize) -> Duration {
    let rounds = targets
        .min(MAX_SCAN_TARGETS)
        .div_ceil(concurrency.clamp(1, MAX_CONCURRENCY));
    per_host.min(MAX_PER_HOST) * u32::try_from(rounds).unwrap_or(u32::MAX)
}

/// The addresses to scan on `interfaces`, at `port`: each interface's network as
/// [`scan_hosts`] chooses (networks larger than a /16 are skipped), without any address in
/// `own` (this device's addresses), repeated addresses removed, at most [`MAX_SCAN_TARGETS`].
#[must_use]
pub fn scan_targets(interfaces: &[LocalInterface], own: &[Ipv4Addr], port: u16) -> Vec<SocketAddr> {
    let mut targets: Vec<SocketAddr> = interfaces
        .iter()
        .filter_map(|iface| scan_hosts(iface.ip, iface.prefix_len).ok())
        .flatten()
        .filter(|ip| !own.contains(ip))
        .map(|ip| SocketAddr::from((ip, port)))
        .collect();
    targets.sort_unstable();
    targets.dedup();
    targets.truncate(MAX_SCAN_TARGETS);
    targets
}

/// [`scan_targets`] for this device's local networks right now
/// ([`crate::net::lan_ipv4_interfaces`]), leaving out all of its own addresses.
#[must_use]
pub fn lan_scan_targets(port: u16) -> Vec<SocketAddr> {
    let own: Vec<Ipv4Addr> = crate::net::local_ipv4_interfaces()
        .into_iter()
        .map(|i| i.ip)
        .collect();
    scan_targets(&crate::net::lan_ipv4_interfaces(), &own, port)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn iface(ip: [u8; 4], prefix_len: u8) -> LocalInterface {
        LocalInterface {
            name: "wlan0".into(),
            ip: Ipv4Addr::from(ip),
            prefix_len,
            virtual_adapter: false,
            adapter_id: String::new(),
        }
    }

    #[test]
    fn targets_skip_own_addresses_and_huge_networks() {
        let wifi = iface([192, 168, 1, 20], 24);
        let other_own = Ipv4Addr::new(192, 168, 1, 21);
        let carrier = iface([10, 1, 2, 3], 8);
        let targets = scan_targets(&[wifi.clone(), carrier], &[wifi.ip, other_own], 52020);
        assert_eq!(targets.len(), 252);
        assert!(targets.iter().all(|t| t.port() == 52020));
        assert!(!targets.contains(&SocketAddr::from((other_own, 52020))));
        assert!(
            targets
                .iter()
                .all(|t| !t.ip().to_string().starts_with("10."))
        );
    }

    #[test]
    fn targets_are_deduplicated_and_capped() {
        // Two addresses on one network are scanned once.
        let a = iface([192, 168, 1, 20], 24);
        let b = iface([192, 168, 1, 30], 24);
        assert_eq!(scan_targets(&[a, b], &[], 1).len(), 254);

        let many: Vec<LocalInterface> = (0..10u8).map(|i| iface([10, 0, i, 1], 24)).collect();
        assert_eq!(scan_targets(&many, &[], 1).len(), MAX_SCAN_TARGETS);
    }

    #[test]
    fn worst_case_is_bounded() {
        // A /24 at the app's settings: four rounds of three seconds.
        assert_eq!(
            worst_case_duration(253, DEFAULT_PER_HOST, 64),
            Duration::from_secs(12)
        );
        // Silly settings are clamped.
        assert_eq!(
            worst_case_duration(usize::MAX, Duration::from_secs(3600), 0),
            MAX_PER_HOST * u32::try_from(MAX_SCAN_TARGETS).unwrap()
        );
        assert_eq!(worst_case_duration(0, DEFAULT_PER_HOST, 64), Duration::ZERO);
    }

    #[tokio::test]
    async fn scan_of_closed_ports_ends_in_time() {
        // Nothing listens on these loopback ports. Each probe fails or times out (Windows
        // retries refused loopback connections for about two seconds); either way the scan
        // ends within its worst case, whatever the requested concurrency.
        let identity = Identity::generate().unwrap();
        let targets: Vec<SocketAddr> = (0..8u16)
            .map(|i| SocketAddr::from((Ipv4Addr::LOCALHOST, 1 + i)))
            .collect();
        let started = std::time::Instant::now();
        let per_host = Duration::from_millis(500);
        let hits = scan(&identity, targets, per_host, 0).await;
        assert_eq!(hits, [] as [ScanHit; 0]);
        let limit = worst_case_duration(8, per_host, 1) + Duration::from_secs(2);
        assert!(started.elapsed() < limit, "took {:?}", started.elapsed());
    }
}
