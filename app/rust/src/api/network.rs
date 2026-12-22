//! Network diagnostics for the app's hints: the interfaces Way2Go uses, and on Windows whether
//! the firewall lets other devices send to this PC.
//!
//! The Windows checks use the Network List Manager and the Windows Firewall API through COM,
//! in-process and read-only: Way2Go never changes the firewall. They start no process (no
//! PowerShell or netsh), which antivirus tools rightly find suspicious in an app like this
//! one. COM calls need `unsafe`, which `way2go_core` forbids; they live in the small
//! [`crate::windows_net`] module, and everything that decides anything is safe code in
//! [`way2go_core::net`] and [`way2go_core::firewall`], tested on every platform.

use way2go_core::firewall::FirewallStatus;
use way2go_core::net::{self, NetworkCategory};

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
    /// Whether Windows Firewall lets other devices send to this PC. `None` on Android, or when
    /// Windows could not tell.
    pub windows_firewall: Option<WindowsFirewall>,
}

/// Whether Windows Firewall lets other devices send to this PC, and otherwise what fixes it.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum WindowsFirewall {
    /// It does.
    Allows,
    /// The network is set to Public, and Way2Go is allowed on Private networks only. Setting
    /// the network to Private fixes it.
    PublicNetwork,
    /// Way2Go has to be allowed through the firewall for Public networks.
    BlocksOnPublic,
    /// Way2Go has to be allowed through the firewall for Private networks.
    BlocksOnPrivate,
    /// Way2Go has to be allowed through the firewall for a workplace (domain) network.
    BlocksOnDomain,
    /// The firewall is set to block every incoming connection, even for allowed apps.
    BlocksEverything,
}

/// A page of Windows Settings that a hint sends the user to.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum WindowsSettingsPage {
    /// Windows Security, which leads to the firewall's list of allowed apps.
    WindowsSecurity,
    /// Network & internet, which leads to the network's Public or Private setting.
    Network,
}

/// Looks at the device's networks now. Call it when the home screen opens and every so often
/// after that, not in a tight loop: on Windows it reads every firewall rule.
#[must_use]
pub fn network_diagnostics() -> NetworkDiagnostics {
    let local = net::local_ipv4_interfaces();
    NetworkDiagnostics {
        windows_firewall: windows_firewall(&local),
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

/// Opens a page of Windows Settings, where the user can change what a hint is about. Returns
/// whether Windows opened it; always false on other systems.
#[must_use]
pub fn open_windows_settings(page: WindowsSettingsPage) -> bool {
    #[cfg(windows)]
    {
        crate::windows_net::open_settings(match page {
            WindowsSettingsPage::WindowsSecurity => {
                windows::core::w!("ms-settings:windowsdefender")
            }
            WindowsSettingsPage::Network => windows::core::w!("ms-settings:network-status"),
        })
    }
    #[cfg(not(windows))]
    {
        let _ = page;
        false
    }
}

#[cfg(windows)]
fn windows_firewall(local: &[net::LocalInterface]) -> Option<WindowsFirewall> {
    let exe = std::env::current_exe().ok()?;
    let (networks, policy) = crate::windows_net::read(&exe)?;
    way2go_core::firewall::firewall_status(
        &net::lan_categories(&networks, local),
        &policy.profiles,
        &policy.rules,
        way2go_core::discovery::DEFAULT_PORT,
    )
    .map(Into::into)
}

#[cfg(not(windows))]
fn windows_firewall(_: &[net::LocalInterface]) -> Option<WindowsFirewall> {
    None
}

impl From<FirewallStatus> for WindowsFirewall {
    fn from(status: FirewallStatus) -> Self {
        match status {
            FirewallStatus::Allowed => Self::Allows,
            FirewallStatus::PublicNetwork => Self::PublicNetwork,
            FirewallStatus::AppBlocked(NetworkCategory::Public) => Self::BlocksOnPublic,
            FirewallStatus::AppBlocked(NetworkCategory::Private) => Self::BlocksOnPrivate,
            FirewallStatus::AppBlocked(NetworkCategory::Domain) => Self::BlocksOnDomain,
            FirewallStatus::EverythingBlocked => Self::BlocksEverything,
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
            assert_eq!(d.windows_firewall, None);
            assert!(!open_windows_settings(WindowsSettingsPage::Network));
        }
    }
}
