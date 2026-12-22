//! Works out whether Windows Firewall lets other devices send to this PC, and what the user
//! has to change if it does not.
//!
//! Everything here is plain data and pure functions, so it is tested on every platform. The
//! Windows-only calls that read the firewall's settings live in the bridge crate, because they
//! need COM and this crate forbids `unsafe`. Way2Go only ever reads the firewall: changing it
//! is up to the user, in Windows' own settings.
//!
//! Where a rule is too unusual to judge, the answer leans towards "allowed": a missing hint is
//! better than telling someone to change a firewall that is fine.

use crate::net::NetworkCategory;

/// `NET_FW_IP_PROTOCOL_TCP`, the protocol transfers use.
const PROTOCOL_TCP: i32 = 6;
/// `NET_FW_IP_PROTOCOL_ANY`.
const PROTOCOL_ANY: i32 = 256;

/// The firewall's settings for one network category.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct FirewallProfile {
    /// Windows Firewall is on. It is off when the user or another firewall product turned it off.
    pub enabled: bool,
    /// "Block all incoming connections, including those in the list of allowed apps".
    pub blocks_all_inbound: bool,
    /// Incoming connections that no rule mentions are allowed. Windows blocks them by default.
    pub allows_by_default: bool,
}

/// The settings for all three network categories.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct FirewallProfiles {
    /// For [`NetworkCategory::Public`].
    pub public: FirewallProfile,
    /// For [`NetworkCategory::Private`].
    pub private: FirewallProfile,
    /// For [`NetworkCategory::Domain`].
    pub domain: FirewallProfile,
}

impl FirewallProfiles {
    fn get(&self, category: NetworkCategory) -> FirewallProfile {
        match category {
            NetworkCategory::Public => self.public,
            NetworkCategory::Private => self.private,
            NetworkCategory::Domain => self.domain,
        }
    }
}

/// An enabled inbound firewall rule that applies to Way2Go, by name or because it applies to
/// every program.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct FirewallRule {
    /// The rule names Way2Go's program file, rather than no program at all.
    pub names_app: bool,
    /// The rule allows connections; otherwise it blocks them.
    pub allows: bool,
    /// `NET_FW_PROFILE_TYPE2` bits of the network categories it applies to.
    pub profiles: i32,
    /// IP protocol number, or 256 for any.
    pub protocol: i32,
    /// Local ports as Windows writes them: `*`, or a list such as `80,5000-5010`.
    pub local_ports: String,
    /// The rule applies only to some addresses or kinds of network adapter.
    pub restricted: bool,
}

impl FirewallRule {
    fn applies(&self, category: NetworkCategory, port: u16) -> bool {
        self.profiles & profile_bit(category) != 0
            && matches!(self.protocol, PROTOCOL_TCP | PROTOCOL_ANY)
            && ports_include(&self.local_ports, port)
            // Every PC has rules without a program that seem to cover everything. They belong
            // to Store apps and let nothing else through, so without a program only a rule
            // for certain ports counts.
            && (self.names_app || !covers_every_port(&self.local_ports))
    }
}

/// Whether other devices can send to this PC, and otherwise what fixes it.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum FirewallStatus {
    /// Windows Firewall lets Way2Go receive.
    Allowed,
    /// The network is Public. Way2Go is allowed on Private networks but not on Public ones, so
    /// setting the network to Private is enough.
    PublicNetwork,
    /// Way2Go has to be allowed through the firewall on networks of this category.
    AppBlocked(NetworkCategory),
    /// The firewall blocks every incoming connection, whatever the list of allowed apps says.
    EverythingBlocked,
}

/// Judges the firewall for the networks this PC is on (see [`crate::net::lan_categories`]).
///
/// `rules` are the rules that apply to Way2Go and `port` is the TCP port it receives on. If
/// several networks are affected, the answer is about the first one in `networks` that is.
/// `None` means the PC is on no known network, so nothing can be said.
#[must_use]
pub fn firewall_status(
    networks: &[NetworkCategory],
    profiles: &FirewallProfiles,
    rules: &[FirewallRule],
    port: u16,
) -> Option<FirewallStatus> {
    if networks.is_empty() {
        return None;
    }
    let judge = |category| judge(category, profiles.get(category), rules, port);
    let blocked = networks
        .iter()
        .map(|&category| judge(category))
        .find(|&status| status != FirewallStatus::Allowed);
    Some(match blocked {
        None => FirewallStatus::Allowed,
        Some(FirewallStatus::AppBlocked(NetworkCategory::Public))
            if judge(NetworkCategory::Private) == FirewallStatus::Allowed =>
        {
            FirewallStatus::PublicNetwork
        }
        Some(status) => status,
    })
}

fn judge(
    category: NetworkCategory,
    profile: FirewallProfile,
    rules: &[FirewallRule],
    port: u16,
) -> FirewallStatus {
    if !profile.enabled {
        return FirewallStatus::Allowed;
    }
    if profile.blocks_all_inbound {
        return FirewallStatus::EverythingBlocked;
    }
    let mut relevant = rules.iter().filter(|r| r.applies(category, port));
    // Block rules win over allow rules. Windows adds block rules for an app when its firewall
    // prompt is cancelled, so an allow rule alone does not settle it.
    let blocked = relevant.clone().any(|r| !r.allows && !r.restricted);
    let allowed = profile.allows_by_default || relevant.any(|r| r.allows);
    if allowed && !blocked {
        FirewallStatus::Allowed
    } else {
        FirewallStatus::AppBlocked(category)
    }
}

/// The `NET_FW_PROFILE_TYPE2` bit of a network category.
fn profile_bit(category: NetworkCategory) -> i32 {
    match category {
        NetworkCategory::Domain => 1,
        NetworkCategory::Private => 2,
        NetworkCategory::Public => 4,
    }
}

/// Whether a rule's port list means every port.
fn covers_every_port(list: &str) -> bool {
    matches!(list.trim(), "" | "*")
}

/// Whether a rule's port list covers `port`. Names such as `RPC` stand for ports Way2Go does
/// not use.
fn ports_include(list: &str, port: u16) -> bool {
    covers_every_port(list)
        || list.split(',').map(str::trim).any(|entry| {
            let (from, to) = entry.split_once('-').unwrap_or((entry, entry));
            match (from.trim().parse::<u16>(), to.trim().parse::<u16>()) {
                (Ok(from), Ok(to)) => (from..=to).contains(&port),
                _ => false,
            }
        })
}

/// Replaces `%NAME%` with the environment variable `NAME`, as firewall rules may name programs
/// like `%ProgramFiles%\Way2Go\way2go.exe`. Unknown variables stay as they are.
#[must_use]
pub fn expand_variables(path: &str, lookup: impl Fn(&str) -> Option<String>) -> String {
    let mut out = String::with_capacity(path.len());
    let mut rest = path;
    while let Some((before, after)) = rest.split_once('%') {
        out.push_str(before);
        match after.split_once('%') {
            Some((name, tail)) if !name.is_empty() => {
                if let Some(value) = lookup(name) {
                    out.push_str(&value);
                    rest = tail;
                } else {
                    // Keep the closing '%' in `rest`: it may open the next variable.
                    out.push('%');
                    out.push_str(name);
                    rest = &after[name.len()..];
                }
            }
            _ => {
                out.push('%');
                rest = after;
            }
        }
    }
    out.push_str(rest);
    out
}

#[cfg(test)]
mod tests {
    use NetworkCategory::{Domain, Private, Public};

    use super::*;

    const PORT: u16 = 52020;
    const DEFAULT: FirewallProfile = FirewallProfile {
        enabled: true,
        blocks_all_inbound: false,
        allows_by_default: false,
    };

    fn all(profile: FirewallProfile) -> FirewallProfiles {
        FirewallProfiles {
            public: profile,
            private: profile,
            domain: profile,
        }
    }

    fn rule(allows: bool, categories: &[NetworkCategory]) -> FirewallRule {
        FirewallRule {
            names_app: true,
            allows,
            profiles: categories.iter().map(|&c| profile_bit(c)).sum(),
            protocol: PROTOCOL_TCP,
            local_ports: "*".into(),
            restricted: false,
        }
    }

    fn status(networks: &[NetworkCategory], rules: &[FirewallRule]) -> Option<FirewallStatus> {
        firewall_status(networks, &all(DEFAULT), rules, PORT)
    }

    #[test]
    fn portable_exe_without_any_rule_is_blocked() {
        assert_eq!(
            status(&[Public], &[]),
            Some(FirewallStatus::AppBlocked(Public))
        );
        assert_eq!(
            status(&[Private], &[]),
            Some(FirewallStatus::AppBlocked(Private))
        );
    }

    #[test]
    fn cancelled_windows_prompt_is_blocked_even_with_an_allow_rule() {
        let rules = [
            rule(true, &[Public, Private]),
            rule(false, &[Public, Private]),
        ];
        assert_eq!(
            status(&[Public], &rules),
            Some(FirewallStatus::AppBlocked(Public))
        );
    }

    #[test]
    fn private_only_rule_on_a_public_hotspot_needs_a_private_network() {
        // What the installer adds, and what ticking only "Private" in the prompt gives.
        let installer = [rule(true, &[Private])];
        assert_eq!(
            status(&[Public], &installer),
            Some(FirewallStatus::PublicNetwork)
        );
        let prompt = [rule(true, &[Private]), rule(false, &[Public])];
        assert_eq!(
            status(&[Public], &prompt),
            Some(FirewallStatus::PublicNetwork)
        );
        assert_eq!(status(&[Private], &prompt), Some(FirewallStatus::Allowed));
    }

    #[test]
    fn allowed_on_public_networks_is_allowed() {
        let rules = [rule(true, &[Public, Private])];
        assert_eq!(status(&[Public], &rules), Some(FirewallStatus::Allowed));
    }

    #[test]
    fn every_network_the_pc_is_on_counts() {
        let rules = [rule(true, &[Private])];
        assert_eq!(
            status(&[Private, Public], &rules),
            Some(FirewallStatus::PublicNetwork)
        );
        assert_eq!(
            status(&[Private, Domain], &rules),
            Some(FirewallStatus::AppBlocked(Domain))
        );
        assert_eq!(status(&[], &rules), None);
    }

    #[test]
    fn profile_settings_override_rules() {
        let off = FirewallProfile {
            enabled: false,
            blocks_all_inbound: true,
            ..DEFAULT
        };
        let block_all = FirewallProfile {
            blocks_all_inbound: true,
            ..DEFAULT
        };
        let open = FirewallProfile {
            allows_by_default: true,
            ..DEFAULT
        };
        let allow = [rule(true, &[Public])];
        let block = [rule(false, &[Public, Private])];
        let status = |profile, rules| firewall_status(&[Public], &all(profile), rules, PORT);
        assert_eq!(status(off, &block), Some(FirewallStatus::Allowed));
        assert_eq!(
            status(block_all, &allow),
            Some(FirewallStatus::EverythingBlocked)
        );
        assert_eq!(status(open, &[]), Some(FirewallStatus::Allowed));
        assert_eq!(
            status(open, &block),
            Some(FirewallStatus::AppBlocked(Public))
        );
    }

    #[test]
    fn rules_for_other_protocols_and_ports_do_not_count() {
        let udp = FirewallRule {
            protocol: 17,
            ..rule(true, &[Public])
        };
        let web = FirewallRule {
            local_ports: "80,443,RPC,5000-5010".into(),
            ..rule(true, &[Public])
        };
        assert_eq!(
            status(&[Public], &[udp, web]),
            Some(FirewallStatus::AppBlocked(Public))
        );
        for (protocol, ports) in [
            (PROTOCOL_ANY, ""),
            (6, "52020"),
            (6, "80, 52000-53000"),
            (6, "*"),
        ] {
            let matching = FirewallRule {
                protocol,
                local_ports: ports.into(),
                ..rule(true, &[Public])
            };
            assert_eq!(
                status(&[Public], &[matching]),
                Some(FirewallStatus::Allowed),
                "{ports}"
            );
        }
    }

    #[test]
    fn rules_without_a_program_count_only_for_certain_ports() {
        let without_program = |ports: &str| FirewallRule {
            names_app: false,
            protocol: PROTOCOL_ANY,
            local_ports: ports.into(),
            ..rule(true, &[Public])
        };
        // Store apps' rules, present on every PC.
        for ports in ["", "*"] {
            assert_eq!(
                status(&[Public], &[without_program(ports)]),
                Some(FirewallStatus::AppBlocked(Public))
            );
        }
        // Someone opened Way2Go's port by hand.
        assert_eq!(
            status(&[Public], &[without_program("52020")]),
            Some(FirewallStatus::Allowed)
        );
    }

    #[test]
    fn restricted_rules_never_cause_a_false_alarm() {
        let restricted = |allows| FirewallRule {
            restricted: true,
            ..rule(allows, &[Public])
        };
        let rules = [restricted(true), restricted(false)];
        assert_eq!(status(&[Public], &rules), Some(FirewallStatus::Allowed));
    }

    #[test]
    fn variables_in_program_paths_are_expanded() {
        let lookup = |name: &str| {
            name.eq_ignore_ascii_case("ProgramFiles")
                .then(|| r"C:\Program Files".to_owned())
        };
        let expand = |path| expand_variables(path, lookup);
        assert_eq!(
            expand(r"%programfiles%\Way2Go\way2go.exe"),
            r"C:\Program Files\Way2Go\way2go.exe"
        );
        assert_eq!(expand(r"C:\a\way2go.exe"), r"C:\a\way2go.exe");
        assert_eq!(expand(r"%NOPE%\x"), r"%NOPE%\x");
        assert_eq!(
            expand(r"C:\100%\%ProgramFiles%"),
            r"C:\100%\C:\Program Files"
        );
        assert_eq!(expand("%%"), "%%");
    }
}
