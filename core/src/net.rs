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
    /// A virtual machine or container adapter (VirtualBox, Hyper-V, VMware, WSL, Docker),
    /// which other devices on the Wi-Fi cannot reach.
    pub virtual_adapter: bool,
}

/// Every IPv4 interface that is up, not loopback and not link-local: real networks first,
/// then virtual adapters.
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
                    virtual_adapter: is_virtual_adapter(
                        &iface.name,
                        iface.mac_addr.map(|m| m.octets()),
                    ),
                    name: iface.name.clone(),
                    ip: v4.ip,
                    prefix_len: v4.prefixlen,
                })
            }
            _ => None,
        })
        .collect();
    out.sort_by_key(|i| (i.virtual_adapter, i.ip));
    out.dedup_by_key(|i| i.ip);
    out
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
    fn interface_listing_excludes_loopback() {
        assert!(local_ipv4_interfaces().iter().all(|i| !i.ip.is_loopback()));
    }
}
