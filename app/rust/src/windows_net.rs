//! The Windows calls behind [`crate::api::network`] and [`crate::api::app`]: the Network List
//! Manager, the Windows Firewall API, and opening Settings or a web page. This is the only
//! module of the app with `unsafe` code of its own, because COM needs it. It only reads; it never
//! changes the network or the firewall.

use std::path::Path;

use way2go_core::firewall::{FirewallProfile, FirewallProfiles, FirewallRule, expand_variables};
use way2go_core::link::WebLink;
use way2go_core::net::{ConnectedNetwork, NetworkCategory};
use windows::Win32::Foundation::E_FAIL;
use windows::Win32::NetworkManagement::WindowsFirewall::{
    INetFwPolicy2, INetFwRule3, NET_FW_ACTION_ALLOW, NET_FW_PROFILE_TYPE2, NET_FW_PROFILE2_DOMAIN,
    NET_FW_PROFILE2_PRIVATE, NET_FW_PROFILE2_PUBLIC, NET_FW_RULE_DIR_IN, NetFwPolicy2,
};
use windows::Win32::Networking::NetworkListManager::{
    INetwork, INetworkConnection, INetworkListManager, NLM_ENUM_NETWORK_CONNECTED,
    NLM_NETWORK_CATEGORY_DOMAIN_AUTHENTICATED, NLM_NETWORK_CATEGORY_PRIVATE,
    NLM_NETWORK_CATEGORY_PUBLIC, NetworkListManager,
};
use windows::Win32::System::Com::{
    CLSCTX_INPROC_SERVER, CLSCTX_LOCAL_SERVER, COINIT, COINIT_APARTMENTTHREADED,
    COINIT_MULTITHREADED, CoCreateInstance, CoInitializeEx, CoUninitialize, IDispatch,
};
use windows::Win32::System::Ole::IEnumVARIANT;
use windows::Win32::System::Variant::VARIANT;
use windows::Win32::UI::Shell::ShellExecuteW;
use windows::Win32::UI::WindowsAndMessaging::SW_SHOWNORMAL;
use windows::core::{BSTR, GUID, Interface, PCWSTR, w};

/// Most connected networks read. A PC has a few; the cap bounds the work regardless.
const MAX_NETWORKS: usize = 32;
/// Most adapters read per network.
const MAX_CONNECTIONS: usize = 16;

/// Most firewall rules read. A PC has several hundred.
const MAX_RULES: usize = 20_000;

/// The parts of the firewall's settings that decide whether one program can receive.
#[derive(Debug)]
pub(crate) struct FirewallPolicy {
    /// Settings per network category.
    pub(crate) profiles: FirewallProfiles,
    /// The enabled inbound rules that apply to the program.
    pub(crate) rules: Vec<FirewallRule>,
}

/// The networks the PC is connected to and the firewall's settings for the program `exe`, or
/// `None` if Windows could not say.
pub(crate) fn read(exe: &Path) -> Option<(Vec<ConnectedNetwork>, FirewallPolicy)> {
    let exe = exe.to_owned();
    in_new_apartment(COINIT_MULTITHREADED, move || {
        Some((read_networks().ok()?, read_firewall(&exe).ok()?))
    })
}

/// Opens a fixed address, as clicking a link to it would: a page of Windows Settings
/// (`ms-settings:`) or of Way2Go's website. Only for `w!` literals, never for text that came
/// from somewhere else.
pub(crate) fn open_address(address: PCWSTR) -> bool {
    // PCWSTR is a raw pointer and cannot move to the thread below; a copy of the text can.
    // SAFETY: the only callers pass `w!` literals, which are valid and NUL-terminated.
    shell_open(windows::core::HSTRING::from_wide(unsafe {
        address.as_wide()
    }))
}

/// Opens a link another device sent, as clicking it in a browser would. The shell would also run
/// programs and open folders, so this takes only a [`WebLink`]: always `http` or `https`, plain
/// ASCII, of limited length, and without quotes, spaces or backslashes.
pub(crate) fn open_link(link: &WebLink) -> bool {
    shell_open(windows::core::HSTRING::from(link.address()))
}

fn shell_open(address: windows::core::HSTRING) -> bool {
    // The shell asks for a single-threaded apartment.
    in_new_apartment(COINIT_APARTMENTTHREADED, move || {
        // SAFETY: every string is NUL-terminated and outlives the call; no window owns it.
        let result = unsafe {
            ShellExecuteW(
                None,
                w!("open"),
                &address,
                PCWSTR::null(),
                PCWSTR::null(),
                SW_SHOWNORMAL,
            )
        };
        // By contract, values above 32 mean success.
        (result.0 as usize > 32).then_some(())
    })
    .is_some()
}

/// Runs `work` on a short-lived thread of its own, so COM is initialised and torn down there
/// and never disturbs the threads Flutter or Tokio own (Flutter's UI thread is a COM
/// single-threaded apartment).
///
/// `work` must not return COM objects: the apartment is gone by then.
fn in_new_apartment<T: Send + 'static>(
    kind: COINIT,
    work: impl FnOnce() -> Option<T> + Send + 'static,
) -> Option<T> {
    let run = move || {
        // SAFETY: called once on a fresh thread that has no COM state yet. A successful
        // CoInitializeEx is paired with the CoUninitialize below, after every COM object
        // `work` created has been released (they do not outlive that call).
        let init = unsafe { CoInitializeEx(None, kind) };
        if init.is_err() {
            return None;
        }
        let result = work();
        // SAFETY: balances the successful CoInitializeEx above, on the same thread.
        unsafe { CoUninitialize() };
        result
    };
    std::thread::Builder::new()
        .name("way2go-com".into())
        .spawn(run)
        .ok()?
        .join()
        .ok()
        .flatten()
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

/// Reads the firewall's settings and the rules that apply to `exe`. Read-only: nothing here
/// calls a method that changes the firewall, and none of it needs administrator rights.
fn read_firewall(exe: &Path) -> windows::core::Result<FirewallPolicy> {
    // SAFETY: as in `read_networks`. The enumerator fills at most the one slot it is given.
    unsafe {
        let policy: INetFwPolicy2 = CoCreateInstance(&NetFwPolicy2, None, CLSCTX_INPROC_SERVER)?;
        let profiles = FirewallProfiles {
            public: read_profile(&policy, NET_FW_PROFILE2_PUBLIC)?,
            private: read_profile(&policy, NET_FW_PROFILE2_PRIVATE)?,
            domain: read_profile(&policy, NET_FW_PROFILE2_DOMAIN)?,
        };
        let all: IEnumVARIANT = policy.Rules()?._NewEnum()?.cast()?;
        let mut rules = Vec::new();
        let mut any_read = false;
        for _ in 0..MAX_RULES {
            let mut slot = [VARIANT::default()];
            let mut fetched = 0u32;
            all.Next(&mut slot, &raw mut fetched).ok()?;
            if fetched != 1 {
                break;
            }
            // Rules arrive as `VT_DISPATCH`. One that cannot be read is skipped; the others
            // still count.
            let rule = IDispatch::try_from(&slot[0]).and_then(|r| r.cast::<INetFwRule3>());
            if let Ok(rule) = rule.and_then(|r| read_rule(&r, exe)) {
                any_read = true;
                rules.extend(rule);
            }
        }
        // Windows always has rules. Reading none means the check failed, and must not look like
        // "nothing allows Way2Go".
        if !any_read {
            return Err(E_FAIL.into());
        }
        Ok(FirewallPolicy { profiles, rules })
    }
}

fn read_profile(
    policy: &INetFwPolicy2,
    profile: NET_FW_PROFILE_TYPE2,
) -> windows::core::Result<FirewallProfile> {
    // SAFETY: plain COM getters on a live object.
    unsafe {
        Ok(FirewallProfile {
            enabled: policy.get_FirewallEnabled(profile)?.as_bool(),
            blocks_all_inbound: policy.get_BlockAllInboundTraffic(profile)?.as_bool(),
            allows_by_default: policy.get_DefaultInboundAction(profile)? == NET_FW_ACTION_ALLOW,
        })
    }
}

/// `rule` if it is an enabled inbound rule that applies to `exe`: one that names it, or one
/// without a program. Rules for Windows services and Store apps are not, as far as they say so.
fn read_rule(rule: &INetFwRule3, exe: &Path) -> windows::core::Result<Option<FirewallRule>> {
    // SAFETY: plain COM getters on a live object; strings are owned `BSTR`s.
    unsafe {
        // The checks that rule out most rules come first.
        if rule.Direction()? != NET_FW_RULE_DIR_IN || !rule.Enabled()?.as_bool() {
            return Ok(None);
        }
        let program = text(&rule.ApplicationName()?);
        let names_app = !program.is_empty();
        let applies = if names_app {
            same_program(&program, exe)
        } else {
            rule.ServiceName()?.is_empty() && rule.LocalAppPackageId()?.is_empty()
        };
        if !applies {
            return Ok(None);
        }
        let is_any = |value: &str| value.is_empty() || value == "*";
        let remote = text(&rule.RemoteAddresses()?);
        let interfaces = text(&rule.InterfaceTypes()?);
        let everywhere = (is_any(&remote) || remote.eq_ignore_ascii_case("LocalSubnet"))
            && is_any(&text(&rule.LocalAddresses()?))
            && (interfaces.is_empty() || interfaces.eq_ignore_ascii_case("All"));
        Ok(Some(FirewallRule {
            names_app,
            allows: rule.Action()? == NET_FW_ACTION_ALLOW,
            profiles: rule.Profiles()?,
            protocol: rule.Protocol()?,
            local_ports: text(&rule.LocalPorts()?),
            restricted: !everywhere,
        }))
    }
}

fn text(value: &BSTR) -> String {
    String::from_utf16_lossy(value)
}

/// Whether a rule's program path means `exe`, ignoring case, environment variables, short
/// (8.3) names and links.
fn same_program(program: &str, exe: &Path) -> bool {
    let program = expand_variables(program, |name| std::env::var(name).ok());
    let program = Path::new(&program);
    let same_text = |a: &Path, b: &Path| {
        a.to_string_lossy().to_lowercase() == b.to_string_lossy().to_lowercase()
    };
    if same_text(program, exe) {
        return true;
    }
    // Only a file of the same name is worth a look at the disk.
    match (program.file_name(), exe.file_name()) {
        (Some(a), Some(b)) if a.eq_ignore_ascii_case(b) => {
            match (program.canonicalize(), exe.canonicalize()) {
                (Ok(a), Ok(b)) => same_text(&a, &b),
                _ => false,
            }
        }
        _ => false,
    }
}

#[cfg(test)]
mod tests {
    use way2go_core::firewall::{FirewallStatus, firewall_status};

    use super::*;

    #[test]
    fn guids_are_formatted_like_adapter_names() {
        let g = GUID::from_u128(0x4d36e972_e325_11ce_bfc1_08002be10318);
        assert_eq!(guid_string(&g), "{4D36E972-E325-11CE-BFC1-08002BE10318}");
    }

    #[test]
    fn reading_networks_and_firewall_works() {
        // The call must come back, whatever the PC's networks. The firewall is always readable.
        let started = std::time::Instant::now();
        let exe = std::env::current_exe().unwrap();
        let (networks, policy) = read(&exe).expect("Windows answers");
        println!("{networks:?}\n{policy:?}\nread in {:?}", started.elapsed());
    }

    #[test]
    fn programs_match_whatever_the_case_and_variables() {
        let exe = Path::new(r"C:\Windows\System32\notepad.exe");
        assert!(same_program(r"c:\windows\system32\NOTEPAD.EXE", exe));
        assert!(same_program(r"%SystemRoot%\System32\notepad.exe", exe));
        assert!(!same_program(r"C:\Other\notepad.exe", exe));
        assert!(!same_program("System", exe));
    }

    /// Adds real firewall rules for this test program and checks what is read back. Needs
    /// administrator rights and changes the firewall (it cleans up), so it only runs when asked
    /// for: `cargo test -p way2go_bridge -- --ignored`. CI does.
    #[test]
    #[ignore = "adds and removes Windows Firewall rules; needs administrator rights"]
    fn real_firewall_rules_are_recognised() {
        const NAME: &str = "Way2Go test rule";

        struct RemoveRules;
        impl Drop for RemoveRules {
            fn drop(&mut self) {
                powershell(&format!("Remove-NetFirewallRule -DisplayName '{NAME}'"));
            }
        }
        fn powershell(command: &str) -> bool {
            std::process::Command::new("powershell")
                .args(["-NoProfile", "-Command", command])
                .status()
                .unwrap()
                .success()
        }
        let exe = std::env::current_exe().unwrap();
        let add = |action: &str, profile: &str| {
            assert!(powershell(&format!(
                "New-NetFirewallRule -DisplayName '{NAME}' -Direction Inbound -Action {action} \
                 -Profile {profile} -Program '{}' -Protocol TCP -ErrorAction Stop | Out-Null",
                exe.display()
            )));
        };
        let status = |network| {
            let (_, mut policy) = read(&exe).unwrap();
            // The runner may have its firewall off; the rules are what is tested here.
            let on = FirewallProfile {
                enabled: true,
                blocks_all_inbound: false,
                allows_by_default: false,
            };
            policy.profiles = FirewallProfiles {
                public: on,
                private: on,
                domain: on,
            };
            firewall_status(&[network], &policy.profiles, &policy.rules, 52020).unwrap()
        };
        use NetworkCategory::{Private, Public};

        assert_eq!(status(Public), FirewallStatus::AppBlocked(Public));
        let _cleanup = RemoveRules;
        add("Allow", "Private");
        assert_eq!(status(Public), FirewallStatus::PublicNetwork);
        assert_eq!(status(Private), FirewallStatus::Allowed);
        add("Allow", "Public");
        assert_eq!(status(Public), FirewallStatus::Allowed);
        // What Windows adds when its prompt is cancelled.
        add("Block", "Public,Private");
        assert_eq!(status(Public), FirewallStatus::AppBlocked(Public));
        assert_eq!(status(Private), FirewallStatus::AppBlocked(Private));
    }
}
