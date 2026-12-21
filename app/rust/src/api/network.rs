//! Network diagnostics for the app's hints: the interfaces Way2Go uses, and on Windows whether
//! the PC's network is Public, in which case the firewall blocks devices from sending to it.
//!
//! The Windows check uses the Network List Manager through COM, in-process. It starts no
//! process (no PowerShell or netsh), which antivirus tools rightly find suspicious in an app
//! like this one. COM calls need `unsafe`, which `way2go_core` forbids; they live in the small
//! [`windows_nlm`] module below, and everything that decides anything is safe code in
//! [`way2go_core::net::public_lan_network`], tested on every platform.

use way2go_core::net;

/// One network interface Way2Go can use.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct NetworkInterfaceInfo {
    /// Operating system name, such as `wlan0`, `ap0` or `Wi-Fi`.
    pub name: String,
    /// This device's IPv4 address on it.
    pub ip: String,
    /// Network prefix length, such as 24.
    pub prefix_len: u8,
    /// A virtual machine or container adapter that other devices cannot reach.
    pub virtual_adapter: bool,
}

/// What the app needs to explain why devices cannot reach each other.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct NetworkDiagnostics {
    /// Every interface discovery uses: real networks first, then virtual adapters. Empty when
    /// the device is on no Wi-Fi, Ethernet or hotspot at all.
    pub interfaces: Vec<NetworkInterfaceInfo>,
    /// `Some(true)` when Windows treats the PC's Wi-Fi or Ethernet network as Public, so the
    /// firewall rule (Private networks only) blocks incoming transfers; `Some(false)` when it
    /// is Private or a domain network. `None` on Android, or when Windows could not tell.
    pub windows_public_network: Option<bool>,
}

/// Looks at the device's networks now. Takes a few milliseconds; call it when the home screen
/// opens and again after networks change, not in a loop.
#[must_use]
pub fn network_diagnostics() -> NetworkDiagnostics {
    let local = net::local_ipv4_interfaces();
    NetworkDiagnostics {
        windows_public_network: windows_public_network(&local),
        interfaces: local
            .into_iter()
            .map(|i| NetworkInterfaceInfo {
                name: i.name,
                ip: i.ip.to_string(),
                prefix_len: i.prefix_len,
                virtual_adapter: i.virtual_adapter,
            })
            .collect(),
    }
}

#[cfg(windows)]
fn windows_public_network(local: &[net::LocalInterface]) -> Option<bool> {
    let networks = windows_nlm::connected_networks()?;
    net::public_lan_network(&networks, local)
}

#[cfg(not(windows))]
fn windows_public_network(_: &[net::LocalInterface]) -> Option<bool> {
    None
}

/// The Network List Manager calls. Every function here is private to this file, so
/// flutter_rust_bridge does not expose them.
#[cfg(windows)]
mod windows_nlm {
    use way2go_core::net::{ConnectedNetwork, NetworkCategory};
    use windows::Win32::Networking::NetworkListManager::{
        INetwork, INetworkConnection, INetworkListManager, NLM_ENUM_NETWORK_CONNECTED,
        NLM_NETWORK_CATEGORY_DOMAIN_AUTHENTICATED, NLM_NETWORK_CATEGORY_PRIVATE,
        NLM_NETWORK_CATEGORY_PUBLIC, NetworkListManager,
    };
    use windows::Win32::System::Com::{
        CLSCTX_INPROC_SERVER, CLSCTX_LOCAL_SERVER, COINIT_MULTITHREADED, CoCreateInstance,
        CoInitializeEx, CoUninitialize,
    };
    use windows::core::GUID;

    /// Most connected networks read. A PC has a few; the cap bounds the work regardless.
    const MAX_NETWORKS: usize = 32;
    /// Most adapters read per network.
    const MAX_CONNECTIONS: usize = 16;

    /// The networks Windows says the PC is connected to, or `None` if it could not say.
    ///
    /// Runs on a short-lived thread of its own, so COM is initialised and torn down there and
    /// never disturbs the threads Flutter or Tokio own (Flutter's UI thread is a COM
    /// single-threaded apartment).
    pub(super) fn connected_networks() -> Option<Vec<ConnectedNetwork>> {
        std::thread::Builder::new()
            .name("way2go-nlm".into())
            .spawn(read_in_new_apartment)
            .ok()?
            .join()
            .ok()
            .flatten()
    }

    fn read_in_new_apartment() -> Option<Vec<ConnectedNetwork>> {
        // SAFETY: called once on a fresh thread that has no COM state yet. A successful
        // CoInitializeEx is paired with the CoUninitialize below, after every COM object from
        // `read_networks` has been released (they do not outlive that call).
        let init = unsafe { CoInitializeEx(None, COINIT_MULTITHREADED) };
        if init.is_err() {
            return None;
        }
        let networks = read_networks().ok();
        // SAFETY: balances the successful CoInitializeEx above, on the same thread.
        unsafe { CoUninitialize() };
        networks
    }

    fn read_networks() -> windows::core::Result<Vec<ConnectedNetwork>> {
        // SAFETY: plain COM calls on an initialised apartment. Every pointer is owned by a
        // `windows` crate smart pointer that releases it on drop; out-parameters are local.
        unsafe {
            let manager: INetworkListManager = CoCreateInstance(
                &NetworkListManager,
                None,
                CLSCTX_INPROC_SERVER | CLSCTX_LOCAL_SERVER,
            )?;
            let networks = manager.GetNetworks(NLM_ENUM_NETWORK_CONNECTED)?;
            let mut out = Vec::new();
            for _ in 0..MAX_NETWORKS {
                let mut slot: [Option<INetwork>; 1] = [None];
                let mut fetched = 0u32;
                networks.Next(&mut slot, Some(&raw mut fetched))?;
                let Some(network) = slot[0].take().filter(|_| fetched == 1) else {
                    break;
                };
                let category = match network.GetCategory()? {
                    NLM_NETWORK_CATEGORY_PUBLIC => NetworkCategory::Public,
                    NLM_NETWORK_CATEGORY_PRIVATE => NetworkCategory::Private,
                    NLM_NETWORK_CATEGORY_DOMAIN_AUTHENTICATED => NetworkCategory::Domain,
                    _ => continue,
                };
                out.push(ConnectedNetwork {
                    category,
                    adapter_ids: adapter_ids(&network)?,
                });
            }
            Ok(out)
        }
    }

    /// GUIDs of the adapters connected to `network`, in the `{XXXXXXXX-...}` form that
    /// `GetAdaptersAddresses` uses for adapter names.
    fn adapter_ids(network: &INetwork) -> windows::core::Result<Vec<String>> {
        // SAFETY: as in `read_networks`.
        unsafe {
            let connections = network.GetNetworkConnections()?;
            let mut ids = Vec::new();
            for _ in 0..MAX_CONNECTIONS {
                let mut slot: [Option<INetworkConnection>; 1] = [None];
                let mut fetched = 0u32;
                connections.Next(&mut slot, Some(&raw mut fetched))?;
                let Some(connection) = slot[0].take().filter(|_| fetched == 1) else {
                    break;
                };
                ids.push(guid_string(&connection.GetAdapterId()?));
            }
            Ok(ids)
        }
    }

    fn guid_string(g: &GUID) -> String {
        let d = g.data4;
        format!(
            "{{{:08X}-{:04X}-{:04X}-{:02X}{:02X}-{:02X}{:02X}{:02X}{:02X}{:02X}{:02X}}}",
            g.data1, g.data2, g.data3, d[0], d[1], d[2], d[3], d[4], d[5], d[6], d[7]
        )
    }

    #[cfg(test)]
    mod tests {
        use super::*;

        #[test]
        fn guids_are_formatted_like_adapter_names() {
            let g = GUID::from_u128(0x4d36e972_e325_11ce_bfc1_08002be10318);
            assert_eq!(guid_string(&g), "{4D36E972-E325-11CE-BFC1-08002BE10318}");
        }

        #[test]
        fn reading_networks_does_not_fail_or_hang() {
            // CI runs on Windows: the call must come back, whatever the runner's networks.
            let _ = connected_networks();
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn diagnostics_list_interfaces_without_loopback() {
        let d = network_diagnostics();
        assert!(d.interfaces.iter().all(|i| i.ip != "127.0.0.1"));
        if !cfg!(windows) {
            assert_eq!(d.windows_public_network, None);
        }
    }
}
