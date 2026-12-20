//! Local network helpers: which IPv4 interfaces this device has, and which addresses share them.

use std::net::Ipv4Addr;

/// One IPv4 address of this device.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct LocalInterface {
    /// Operating system name of the interface, such as `wlan0` or `Wi-Fi`.
    pub name: String,
    /// The device's address on it.
    pub ip: Ipv4Addr,
    /// Network prefix length, such as 24 for 255.255.255.0.
    pub prefix_len: u8,
}

/// Every IPv4 interface that can reach other devices: up, not loopback, not link-local.
///
/// This includes the gateway address of a hotspot the device is running, such as 192.168.137.1
/// for Windows Mobile Hotspot, so Way2Go works from either side of a hotspot.
#[must_use]
pub fn local_ipv4_interfaces() -> Vec<LocalInterface> {
    let Ok(all) = if_addrs::get_if_addrs() else {
        return Vec::new();
    };
    let mut out: Vec<LocalInterface> = all
        .into_iter()
        .filter_map(|iface| match iface.addr {
            if_addrs::IfAddr::V4(ref v4)
                if !v4.ip.is_loopback() && !v4.ip.is_link_local() && iface.is_oper_up() =>
            {
                Some(LocalInterface {
                    name: iface.name.clone(),
                    ip: v4.ip,
                    prefix_len: v4.prefixlen,
                })
            }
            _ => None,
        })
        .collect();
    out.sort_by_key(|i| i.ip);
    out.dedup_by_key(|i| i.ip);
    out
}

/// The other host addresses in `ip`'s /24, which the subnet scan probes when multicast is
/// blocked. Leaves out `ip` itself, the network address (.0) and the broadcast address (.255).
///
/// A /24 is used even on larger networks so a scan stays at 253 probes.
#[must_use]
pub fn subnet_24_hosts(ip: Ipv4Addr) -> Vec<Ipv4Addr> {
    let [a, b, c, own] = ip.octets();
    (1..=254u8)
        .filter(|&d| d != own)
        .map(|d| Ipv4Addr::new(a, b, c, d))
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn subnet_hosts_skip_self_network_and_broadcast() {
        let hosts = subnet_24_hosts(Ipv4Addr::new(192, 168, 1, 7));
        assert_eq!(hosts.len(), 253);
        assert!(!hosts.contains(&Ipv4Addr::new(192, 168, 1, 7)));
        assert!(!hosts.contains(&Ipv4Addr::new(192, 168, 1, 0)));
        assert!(!hosts.contains(&Ipv4Addr::new(192, 168, 1, 255)));
        assert_eq!(hosts[0], Ipv4Addr::new(192, 168, 1, 1));
    }

    #[test]
    fn interface_listing_excludes_loopback() {
        assert!(local_ipv4_interfaces().iter().all(|i| !i.ip.is_loopback()));
    }
}
