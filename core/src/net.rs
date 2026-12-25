//! Local network helpers: which IPv4 interfaces this device has, which addresses share them,
//! and how to read Windows' network categories.
//!
//! Everything here is plain data and pure functions, so it is tested on every platform. The
//! Windows-only call that reads network categories lives in the bridge crate, because it needs
//! COM and this crate forbids `unsafe`.

use std::net::{IpAddr, Ipv4Addr};

use crate::error::{Error, Result};

/// Most interfaces Way2Go uses at once. A PC with dozens of virtual adapters still does a
/// bounded amount of work per discovery round and scan.
pub const MAX_INTERFACES: usize = 16;

/// Smallest prefix length (largest network) the subnet scan accepts. Networks larger than a /24
/// are scanned only around this device's own address, so a scan stays at 253 probes; networks
/// larger than a /16 are not scanned at all, because they are carrier or corporate networks
/// rather than a home Wi-Fi or a hotspot.
pub const MIN_SCAN_PREFIX: u8 = 16;

/// One IPv4 address of this device.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct LocalInterface {
    /// Operating system name of the interface, such as `wlan0` or `Wi-Fi`.
    pub name: String,
    /// The device's address on it.
    pub ip: Ipv4Addr,
    /// Network prefix length, such as 24 for 255.255.255.0.
    pub prefix_len: u8,
    /// A virtual machine or container adapter (VirtualBox, Hyper-V, VMware, WSL, Docker),
    /// which other devices on the Wi-Fi cannot reach.
    pub virtual_adapter: bool,
    /// Windows' identifier for the adapter, a GUID such as
    /// `{4D36E972-E325-11CE-BFC1-08002BE10318}`. Empty on other systems. Used to match an
    /// interface to the network Windows says it is on (see [`lan_categories`]).
    pub adapter_id: String,
}

/// Every IPv4 interface that could reach a nearby device: up, not loopback, not link-local,
/// not mobile data and not a VPN or other point-to-point tunnel. Real networks come first,
/// then virtual adapters; at most [`MAX_INTERFACES`].
///
/// This includes the gateway address of a hotspot the device is running, such as 192.168.137.1
/// for Windows Mobile Hotspot or the `ap0`/`wlan1`/`swlan0` address of an Android hotspot, so
/// Way2Go works from either side of a hotspot.
#[must_use]
pub fn local_ipv4_interfaces() -> Vec<LocalInterface> {
    let Ok(all) = if_addrs::get_if_addrs() else {
        return Vec::new();
    };
    let found = all.into_iter().filter_map(|iface| match iface.addr {
        if_addrs::IfAddr::V4(ref v4)
            if !v4.ip.is_loopback()
                && !v4.ip.is_link_local()
                && !v4.ip.is_unspecified()
                && iface.is_oper_up()
                && !is_mobile_or_tunnel(&iface.name, iface.is_p2p()) =>
        {
            Some(LocalInterface {
                virtual_adapter: is_virtual_adapter(
                    &iface.name,
                    iface.mac_addr.map(|m| m.octets()),
                ),
                name: iface.name.clone(),
                ip: v4.ip,
                prefix_len: v4.prefixlen,
                adapter_id: adapter_id(&iface),
            })
        }
        _ => None,
    });
    tidy(found.collect())
}

#[cfg(windows)]
fn adapter_id(iface: &if_addrs::Interface) -> String {
    iface.adapter_name.clone()
}

#[cfg(not(windows))]
fn adapter_id(_: &if_addrs::Interface) -> String {
    String::new()
}

/// Sorts real networks first, drops repeated addresses and keeps at most [`MAX_INTERFACES`].
fn tidy(mut list: Vec<LocalInterface>) -> Vec<LocalInterface> {
    list.sort_by_key(|i| (i.virtual_adapter, i.ip));
    list.dedup_by_key(|i| i.ip);
    list.truncate(MAX_INTERFACES);
    list
}

/// The interfaces other devices can reach this one on: [`local_ipv4_interfaces`] without
/// virtual machine and container adapters, unless those are all there is.
///
/// Pairing codes and the subnet scan use these, so a PC with VirtualBox or Hyper-V installed
/// shows its Wi-Fi address rather than an address only its virtual machines can reach.
#[must_use]
pub fn lan_ipv4_interfaces() -> Vec<LocalInterface> {
    prefer_lan(local_ipv4_interfaces())
}

fn prefer_lan(all: Vec<LocalInterface>) -> Vec<LocalInterface> {
    if all.iter().all(|i| i.virtual_adapter) {
        return all;
    }
    all.into_iter().filter(|i| !i.virtual_adapter).collect()
}

/// MAC address prefixes that hypervisors and container runtimes give their adapters.
const VIRTUAL_MAC_PREFIXES: &[&[u8]] = &[
    &[0x0a, 0x00, 0x27], // VirtualBox host-only
    &[0x08, 0x00, 0x27], // VirtualBox
    &[0x00, 0x15, 0x5d], // Hyper-V, WSL and the Windows "Default Switch"
    &[0x00, 0x50, 0x56], // VMware
    &[0x00, 0x0c, 0x29], // VMware
    &[0x00, 0x05, 0x69], // VMware
    &[0x00, 0x1c, 0x14], // VMware
    &[0x00, 0x1c, 0x42], // Parallels
    &[0x02, 0x42],       // Docker
];

/// Words in adapter names that mark them as virtual. Windows names adapters like
/// "VirtualBox Host-Only Network" or "vEthernet (WSL)"; Linux uses `docker0`, `virbr0` and so on.
const VIRTUAL_NAME_HINTS: &[&str] = &[
    "virtualbox",
    "vbox",
    "vmware",
    "vmnet",
    "vethernet",
    "hyper-v",
    "wsl",
    "docker",
    "veth",
    "virbr",
    "host-only",
];

/// Whether an adapter belongs to a virtual machine or container host, by its name or MAC.
#[must_use]
pub fn is_virtual_adapter(name: &str, mac: Option<[u8; 6]>) -> bool {
    let name = name.to_ascii_lowercase();
    if VIRTUAL_NAME_HINTS.iter().any(|hint| name.contains(hint)) || name.starts_with("br-") {
        return true;
    }
    mac.is_some_and(|mac| VIRTUAL_MAC_PREFIXES.iter().any(|p| mac.starts_with(p)))
}

/// Name prefixes of mobile data and tunnel interfaces on Android and Linux: Qualcomm
/// (`rmnet`), MediaTek (`ccmni`), Unisoc (`seth_`), generic modems (`wwan`, `pdp`, `ppp`), the
/// IPv4-over-IPv6 translator (`v4-`, `clat`), VPNs (`tun`, `wg`, `ipsec`) and placeholders
/// (`dummy`). Nearby devices are never behind these, and probing them could cost mobile data.
const MOBILE_OR_TUNNEL_PREFIXES: &[&str] = &[
    "rmnet", "ccmni", "seth_", "wwan", "pdp", "ppp", "v4-", "clat", "tun", "wg", "ipsec", "dummy",
];

/// Whether an interface carries mobile data or a tunnel rather than a local network.
/// `point_to_point` is the operating system's flag for PPP and tunnel links.
#[must_use]
pub fn is_mobile_or_tunnel(name: &str, point_to_point: bool) -> bool {
    let name = name.to_ascii_lowercase();
    point_to_point
        || MOBILE_OR_TUNNEL_PREFIXES.iter().any(|p| name.starts_with(p))
        // Windows calls its mobile broadband adapters "Cellular".
        || name.starts_with("cellular")
}

/// The other host addresses in `ip`'s /24, which the subnet scan probes when multicast is
/// blocked. Leaves out `ip` itself, the network address (.0) and the broadcast address (.255).
///
/// A /24 is used even on larger networks so a scan stays at 253 probes. [`scan_hosts`] also
/// handles smaller networks and refuses huge ones.
#[must_use]
pub fn subnet_24_hosts(ip: Ipv4Addr) -> Vec<Ipv4Addr> {
    let [a, b, c, own] = ip.octets();
    (1..=254u8)
        .filter(|&d| d != own)
        .map(|d| Ipv4Addr::new(a, b, c, d))
        .collect()
}

/// The addresses a subnet scan probes for an interface with address `ip` on a `/prefix_len`
/// network, leaving out `ip` itself:
/// - /24 to /30: every host address of the network (a /28 hotspot is 13 probes, not 253);
/// - /31: the one other address (RFC 3021 point-to-point links);
/// - /32: none;
/// - /16 to /23: the hosts of `ip`'s own /24, as [`subnet_24_hosts`];
/// - larger than /16: refused with [`Error::SubnetTooLarge`].
pub fn scan_hosts(ip: Ipv4Addr, prefix_len: u8) -> Result<Vec<Ipv4Addr>> {
    if prefix_len < MIN_SCAN_PREFIX {
        return Err(Error::SubnetTooLarge { prefix_len });
    }
    let own = u32::from(ip);
    let hosts = match prefix_len {
        32.. => Vec::new(),
        31 => vec![Ipv4Addr::from(own ^ 1)],
        24..=30 => {
            let mask = u32::MAX << (32 - u32::from(prefix_len));
            let network = own & mask;
            let broadcast = network | !mask;
            (network + 1..broadcast)
                .filter(|&h| h != own)
                .map(Ipv4Addr::from)
                .collect()
        }
        _ => subnet_24_hosts(ip),
    };
    Ok(hosts)
}

/// Whether `ip` is on the same network as `local`, a `/prefix_len` network. Prefixes shorter
/// than /8 count as /8, so a misconfigured /0 never makes the whole internet "local".
#[must_use]
pub fn same_network(ip: Ipv4Addr, local: Ipv4Addr, prefix_len: u8) -> bool {
    let prefix = u32::from(prefix_len.clamp(8, 32));
    let mask = if prefix == 32 {
        u32::MAX
    } else {
        u32::MAX << (32 - prefix)
    };
    u32::from(ip) & mask == u32::from(local) & mask
}

/// Whether a connection from `ip` can come from a nearby device: loopback, a private or link-local
/// address, the shared range 100.64.0.0/10 (which Tailscale uses), or an address on one of this
/// device's own networks (some LANs use public addresses).
///
/// Anything else came over the internet, to a device without a router or firewall in front of it.
/// Way2Go has no use for those.
#[must_use]
pub fn is_nearby(ip: IpAddr) -> bool {
    match ip.to_canonical() {
        IpAddr::V4(ip) => {
            is_local_range(ip)
                || local_ipv4_interfaces()
                    .iter()
                    .any(|l| same_network(ip, l.ip, l.prefix_len))
        }
        IpAddr::V6(ip) => ip.is_loopback() || ip.is_unique_local() || ip.is_unicast_link_local(),
    }
}

/// Whether `ip` is from a range that is never used on the internet.
fn is_local_range(ip: Ipv4Addr) -> bool {
    let [a, b, ..] = ip.octets();
    ip.is_loopback() || ip.is_private() || ip.is_link_local() || (a == 100 && b & 0xC0 == 64)
}

/// How Windows classifies a network, which decides the firewall profile that applies to it.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum NetworkCategory {
    /// "Public network": the firewall blocks most incoming connections. The default for new
    /// networks, including hotspots.
    Public,
    /// "Private network": a home or work network the user trusts.
    Private,
    /// A network where the PC is signed in to a Windows domain.
    Domain,
}

/// A network Windows says the PC is connected to, as the Network List Manager reports it.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ConnectedNetwork {
    /// Its category.
    pub category: NetworkCategory,
    /// GUIDs of the adapters connected to it, in any case, with or without braces.
    pub adapter_ids: Vec<String>,
}

/// The categories of the networks that the real (non-virtual) interfaces in `interfaces` are on,
/// each once, Public first.
///
/// Empty when none of `networks` could be matched to a real interface: nothing can be said
/// then, so the app shows no hint rather than risk a false alarm.
///
/// Virtual adapters are ignored on purpose: the Hyper-V "Default Switch" that WSL uses is
/// always an unidentified Public network, and it has nothing to do with the Wi-Fi.
#[must_use]
pub fn lan_categories(
    networks: &[ConnectedNetwork],
    interfaces: &[LocalInterface],
) -> Vec<NetworkCategory> {
    let real: Vec<String> = interfaces
        .iter()
        .filter(|i| !i.virtual_adapter && !i.adapter_id.is_empty())
        .map(|i| normalize_guid(&i.adapter_id))
        .collect();
    [
        NetworkCategory::Public,
        NetworkCategory::Private,
        NetworkCategory::Domain,
    ]
    .into_iter()
    .filter(|&category| {
        networks.iter().any(|network| {
            network.category == category
                && network
                    .adapter_ids
                    .iter()
                    .any(|id| real.contains(&normalize_guid(id)))
        })
    })
    .collect()
}

/// Upper case without braces, so `{abc-...}` and `ABC-...` compare equal.
fn normalize_guid(id: &str) -> String {
    id.trim()
        .trim_start_matches('{')
        .trim_end_matches('}')
        .to_ascii_uppercase()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn only_addresses_that_stay_off_the_internet_are_local() {
        for ip in [
            "127.0.0.1",
            "10.1.2.3",
            "172.20.10.2",
            "192.168.137.1",
            "169.254.7.7",
            "100.64.0.1",
            "100.127.255.254",
        ] {
            assert!(is_local_range(ip.parse().unwrap()), "{ip}");
            assert!(is_nearby(ip.parse().unwrap()), "{ip}");
        }
        for ip in [
            "8.8.8.8",
            "100.63.0.1",
            "100.128.0.1",
            "172.32.0.1",
            "192.169.0.1",
        ] {
            assert!(!is_local_range(ip.parse().unwrap()), "{ip}");
        }
        // Set aside for documentation, so no device has them.
        assert!(!is_nearby("203.0.113.9".parse().unwrap()));
        assert!(!is_nearby("2001:db8::1".parse().unwrap()));
        assert!(is_nearby("::ffff:192.168.1.5".parse().unwrap()));
        assert!(is_nearby("fe80::1".parse().unwrap()));
    }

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
    fn virtual_adapters_are_recognised() {
        assert!(is_virtual_adapter("VirtualBox Host-Only Network", None));
        assert!(is_virtual_adapter("vEthernet (WSL)", None));
        assert!(is_virtual_adapter("docker0", None));
        assert!(is_virtual_adapter("br-3f2a", None));
        // VirtualBox's host-only adapter often has a plain name such as "Ethernet 2".
        assert!(is_virtual_adapter(
            "Ethernet 2",
            Some([0x0a, 0x00, 0x27, 0x00, 0x00, 0x0c])
        ));
        assert!(!is_virtual_adapter(
            "Wi-Fi",
            Some([0x3c, 0x22, 0xfb, 0x01, 0x02, 0x03])
        ));
        assert!(!is_virtual_adapter("wlan0", None));
        assert!(!is_virtual_adapter("Ethernet", None));
    }

    fn iface(name: &str, ip: [u8; 4], virtual_adapter: bool) -> LocalInterface {
        LocalInterface {
            name: name.into(),
            ip: Ipv4Addr::from(ip),
            prefix_len: 24,
            virtual_adapter,
            adapter_id: String::new(),
        }
    }

    #[test]
    fn lan_interfaces_leave_out_virtual_ones() {
        let lan = prefer_lan(vec![
            iface("Wi-Fi", [192, 168, 1, 20], false),
            iface("VirtualBox Host-Only Network", [192, 168, 56, 1], true),
        ]);
        assert_eq!(lan, vec![iface("Wi-Fi", [192, 168, 1, 20], false)]);
        // A PC with only virtual adapters still gets an address.
        let only = vec![iface("vEthernet (WSL)", [172, 20, 0, 1], true)];
        assert_eq!(prefer_lan(only.clone()), only);
    }

    #[test]
    fn mobile_data_and_tunnels_are_recognised() {
        for name in [
            "rmnet_data0",
            "ccmni1",
            "v4-rmnet_data0",
            "tun0",
            "wg0",
            "ppp0",
            "Cellular",
        ] {
            assert!(is_mobile_or_tunnel(name, false), "{name}");
        }
        assert!(is_mobile_or_tunnel("Ethernet 3", true));
        // Wi-Fi, Ethernet, USB tethering and hotspot interfaces on either side are local networks.
        for name in [
            "wlan0",
            "wlan1",
            "ap0",
            "swlan0",
            "rndis0",
            "Wi-Fi",
            "Ethernet",
            "Local Area Connection* 10",
        ] {
            assert!(!is_mobile_or_tunnel(name, false), "{name}");
        }
    }

    #[test]
    fn tidy_caps_sorts_and_dedups() {
        let mut list: Vec<LocalInterface> = (0..40u8)
            .map(|i| iface("eth", [10, 0, i, 1], i % 2 == 0))
            .collect();
        list.push(iface("dup", [10, 0, 1, 1], false));
        let tidy = tidy(list);
        assert_eq!(tidy.len(), MAX_INTERFACES);
        assert!(
            tidy.iter().all(|i| !i.virtual_adapter),
            "real networks come first"
        );
        let mut ips: Vec<_> = tidy.iter().map(|i| i.ip).collect();
        ips.dedup();
        assert_eq!(ips.len(), MAX_INTERFACES);
    }

    #[test]
    fn scan_hosts_cover_small_networks_exactly() {
        let ip = Ipv4Addr::new(192, 168, 43, 1);
        let hosts = scan_hosts(ip, 24).unwrap();
        assert_eq!(hosts, subnet_24_hosts(ip));

        // A /28 hotspot: .32 network, .47 broadcast, 14 hosts minus this one.
        let hosts = scan_hosts(Ipv4Addr::new(10, 1, 2, 33), 28).unwrap();
        assert_eq!(hosts.len(), 13);
        assert_eq!(hosts[0], Ipv4Addr::new(10, 1, 2, 34));
        assert_eq!(hosts[12], Ipv4Addr::new(10, 1, 2, 46));

        assert_eq!(
            scan_hosts(Ipv4Addr::new(10, 0, 0, 4), 31).unwrap(),
            vec![Ipv4Addr::new(10, 0, 0, 5)]
        );
        assert_eq!(
            scan_hosts(Ipv4Addr::new(10, 0, 0, 4), 32).unwrap(),
            [] as [Ipv4Addr; 0]
        );
        assert_eq!(
            scan_hosts(Ipv4Addr::new(10, 0, 0, 4), 30).unwrap(),
            vec![Ipv4Addr::new(10, 0, 0, 5), Ipv4Addr::new(10, 0, 0, 6)]
        );
    }

    #[test]
    fn scan_hosts_stay_at_one_24_on_larger_networks() {
        let ip = Ipv4Addr::new(172, 16, 5, 9);
        for prefix in MIN_SCAN_PREFIX..24 {
            assert_eq!(scan_hosts(ip, prefix).unwrap(), subnet_24_hosts(ip));
        }
    }

    #[test]
    fn huge_networks_are_refused() {
        for prefix in 0..MIN_SCAN_PREFIX {
            assert!(matches!(
                scan_hosts(Ipv4Addr::new(10, 20, 30, 40), prefix),
                Err(Error::SubnetTooLarge { prefix_len }) if prefix_len == prefix
            ));
        }
    }

    #[test]
    fn same_network_uses_the_prefix() {
        let local = Ipv4Addr::new(192, 168, 1, 20);
        assert!(same_network(Ipv4Addr::new(192, 168, 1, 99), local, 24));
        assert!(!same_network(Ipv4Addr::new(192, 168, 2, 99), local, 24));
        assert!(same_network(Ipv4Addr::new(192, 168, 2, 99), local, 16));
        assert!(!same_network(Ipv4Addr::new(192, 168, 1, 21), local, 32));
        // A /0 is treated as /8, never as "everything".
        assert!(!same_network(Ipv4Addr::new(8, 8, 8, 8), local, 0));
    }

    fn windows_iface(guid: &str, virtual_adapter: bool) -> LocalInterface {
        LocalInterface {
            adapter_id: guid.into(),
            ..iface("x", [192, 168, 1, 2], virtual_adapter)
        }
    }

    fn network(category: NetworkCategory, ids: &[&str]) -> ConnectedNetwork {
        ConnectedNetwork {
            category,
            adapter_ids: ids.iter().map(|s| (*s).to_owned()).collect(),
        }
    }

    #[test]
    fn categories_of_real_networks_are_reported() {
        use NetworkCategory::{Domain, Private, Public};
        let wifi = "{AAAAAAAA-0000-0000-0000-000000000001}";
        let hyperv = "{BBBBBBBB-0000-0000-0000-000000000002}";
        let ethernet = "{DDDDDDDD-0000-0000-0000-000000000003}";
        let ifaces = [
            windows_iface(wifi, false),
            windows_iface(hyperv, true),
            windows_iface(ethernet, false),
        ];
        // GUIDs match whatever their case and braces.
        let public_wifi = [network(Public, &["aaaaaaaa-0000-0000-0000-000000000001"])];
        assert_eq!(lan_categories(&public_wifi, &ifaces), [Public]);

        // The Hyper-V Default Switch is always Public; that alone is no reason for a hint.
        let private_wifi = [network(Private, &[wifi]), network(Public, &[hyperv])];
        assert_eq!(lan_categories(&private_wifi, &ifaces), [Private]);

        // Public comes first, and each category is listed once.
        let both = [
            network(Domain, &[ethernet]),
            network(Public, &[wifi]),
            network(Public, &[wifi]),
        ];
        assert_eq!(lan_categories(&both, &ifaces), [Public, Domain]);

        // Nothing matched: unknown, not "Public".
        let unknown = [network(Public, &["{CCCC}"])];
        assert_eq!(lan_categories(&unknown, &ifaces), []);
        assert_eq!(lan_categories(&[], &ifaces), []);
    }

    #[test]
    fn interface_listing_excludes_loopback() {
        assert!(local_ipv4_interfaces().iter().all(|i| !i.ip.is_loopback()));
    }
}
