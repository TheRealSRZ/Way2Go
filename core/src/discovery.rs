//! Finding other Way2Go devices on the local network with signed UDP hellos.
//!
//! While receiving is on, each device multicasts a small JSON hello to `224.0.0.168:52020` on
//! start-up and every few seconds, and answers hellos it sees with a unicast reply. A hello can
//! also be sent straight to one address ([`Discovery::probe`]), which is how a typed IP address
//! finds a device on a network that drops multicast.
//!
//! Hellos are hints only. They are signed with the device's Ed25519 key to stop casual spoofing,
//! but nothing is trusted until the post-quantum secure channel ([`crate::channel`]) has proven
//! the full hybrid identity behind the fingerprint.

use std::collections::HashMap;
use std::net::{IpAddr, Ipv4Addr, SocketAddr, SocketAddrV4};
use std::sync::{Arc, Mutex, PoisonError};
use std::time::{Duration, Instant};

use serde::{Deserialize, Serialize};
use socket2::{Domain, Protocol, SockRef, Socket, Type};
use tokio::net::UdpSocket;
use tokio::sync::mpsc;
use tokio::task::JoinHandle;

use crate::channel::SUITE;
use crate::device::{DeviceInfo, DeviceType, MAX_NAME_CHARS, clean_name};
use crate::error::{Error, Result};
use crate::identity::{Fingerprint, Identity, verify_ed25519};

/// Multicast group for hellos. Inside 224.0.0.0/24, which Android devices reliably deliver.
pub const MULTICAST_GROUP: Ipv4Addr = Ipv4Addr::new(224, 0, 0, 168);
/// Default port for discovery (UDP) and transfers (TCP).
pub const DEFAULT_PORT: u16 = 52020;
/// Domain string for hello signatures.
const HELLO_DOMAIN: &str = "way2go/hello/v1";
/// Receive buffer size. A real hello is about 500 bytes.
const MAX_DATAGRAM: usize = 2048;
/// Minimum gap between unicast replies to the same address.
const REPLY_GAP: Duration = Duration::from_secs(1);

/// What a device says about itself in a hello.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Hello {
    /// Protocol major version.
    pub v: u32,
    /// Crypto suite, `w2g-pq1`.
    pub suite: String,
    /// Device name.
    pub name: String,
    /// Kind of device.
    #[serde(rename = "type")]
    pub device_type: DeviceType,
    /// TCP port of the device's transfer server.
    pub port: u16,
    /// Fingerprint over the device's hybrid identity.
    pub fingerprint: Fingerprint,
    /// The device's Ed25519 public key, which verifies this hello's signature.
    #[serde(with = "crate::hexser::array")]
    pub ed25519: [u8; 32],
    /// `true` for unsolicited hellos, `false` for replies.
    pub announce: bool,
}

#[derive(Serialize, Deserialize)]
struct SignedHello {
    #[serde(flatten)]
    hello: Hello,
    #[serde(with = "crate::hexser::vec")]
    sig: Vec<u8>,
}

/// The first fields of any hello, read before the version is known.
#[derive(Deserialize)]
struct VersionProbe {
    v: u32,
    #[serde(default)]
    suite: String,
    #[serde(default)]
    name: String,
}

impl Hello {
    /// Describes `identity` and `device`, whose transfer server listens on `port`.
    #[must_use]
    pub fn new(identity: &Identity, device: &DeviceInfo, port: u16, announce: bool) -> Self {
        Self {
            v: crate::PROTOCOL_VERSION,
            suite: SUITE.to_owned(),
            name: clean_name(&device.name),
            device_type: device.device_type,
            port,
            fingerprint: identity.fingerprint(),
            ed25519: identity.ed25519_public(),
            announce,
        }
    }

    /// Signs the hello and serializes it as one datagram.
    pub fn encode(&self, identity: &Identity) -> Result<Vec<u8>> {
        let body = serde_json::to_vec(self)?;
        let sig = identity.sign_ed25519(HELLO_DOMAIN, &body).to_vec();
        Ok(serde_json::to_vec(&SignedHello {
            hello: self.clone(),
            sig,
        })?)
    }

    /// Parses a datagram and checks its version, suite and signature.
    pub fn decode(datagram: &[u8]) -> Result<Self> {
        let probe: VersionProbe = serde_json::from_slice(datagram)?;
        if probe.v != crate::PROTOCOL_VERSION || probe.suite != SUITE {
            return Err(Error::UnsupportedSuite(format!(
                "v{} {}",
                probe.v, probe.suite
            )));
        }
        let signed: SignedHello = serde_json::from_slice(datagram)?;
        let hello = signed.hello;
        if hello.name.chars().count() > MAX_NAME_CHARS * 2 {
            return Err(Error::Protocol("device name too long".into()));
        }
        // The signature covers the canonical serialization: fields in declaration order, as
        // every Way2Go build writes them.
        let body = serde_json::to_vec(&hello)?;
        verify_ed25519(&hello.ed25519, HELLO_DOMAIN, &body, &signed.sig)?;
        Ok(hello)
    }
}

/// A device seen on the network.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Peer {
    /// Fingerprint the device claims. Proven only once a secure channel to it succeeds.
    pub fingerprint: Fingerprint,
    /// The Ed25519 key that signed its hellos.
    pub ed25519: [u8; 32],
    /// Device name, cleaned for display.
    pub name: String,
    /// Kind of device.
    pub device_type: DeviceType,
    /// Address of its transfer server.
    pub addr: SocketAddr,
    /// When the last hello arrived.
    pub last_seen: Instant,
}

/// Changes to the list of nearby devices.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum DiscoveryEvent {
    /// A device appeared, or its name, type or address changed.
    Found(Peer),
    /// A device has not been heard from for [`DiscoveryConfig::peer_timeout`].
    Lost(Fingerprint),
    /// A device speaks a protocol version or suite this build does not. Show "Update Way2Go
    /// to connect to this device" instead of trying.
    Incompatible {
        /// Where the hello came from.
        addr: IpAddr,
        /// The name it gave, possibly empty.
        name: String,
        /// The protocol version it speaks.
        version: u32,
    },
}

/// Discovery settings. The defaults are what the apps use.
#[derive(Debug, Clone)]
pub struct DiscoveryConfig {
    /// Multicast group.
    pub group: Ipv4Addr,
    /// UDP port to listen on and send hellos to.
    pub port: u16,
    /// Interfaces to multicast on. `None` means every interface from
    /// [`crate::net::local_ipv4_interfaces`], refreshed as networks come and go.
    pub interfaces: Option<Vec<Ipv4Addr>>,
    /// Gap between announcements.
    pub announce_interval: Duration,
    /// How long a silent device stays in the list.
    pub peer_timeout: Duration,
}

impl Default for DiscoveryConfig {
    fn default() -> Self {
        Self {
            group: MULTICAST_GROUP,
            port: DEFAULT_PORT,
            interfaces: None,
            announce_interval: Duration::from_secs(5),
            peer_timeout: Duration::from_secs(16),
        }
    }
}

enum Command {
    AnnounceNow,
    Probe(SocketAddr),
    /// New signed hellos after the device's name changed.
    Update {
        announce: Vec<u8>,
        reply: Vec<u8>,
    },
}

/// A running discovery service. Dropping it stops announcing and listening.
pub struct Discovery {
    commands: mpsc::UnboundedSender<Command>,
    peers: Arc<Mutex<HashMap<Fingerprint, Peer>>>,
    local_port: u16,
    service_port: u16,
    task: JoinHandle<()>,
}

impl std::fmt::Debug for Discovery {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("Discovery")
            .field("local_port", &self.local_port)
            .finish_non_exhaustive()
    }
}

impl Drop for Discovery {
    fn drop(&mut self) {
        self.task.abort();
    }
}

impl Discovery {
    /// Starts listening and announcing. `service_port` is the TCP port of this device's
    /// transfer server, which hellos advertise; 0 means this device is only looking for others
    /// and will not be listed by them. Must be called inside a Tokio runtime.
    pub fn start(
        identity: &Identity,
        device: &DeviceInfo,
        service_port: u16,
        config: DiscoveryConfig,
    ) -> Result<(Self, mpsc::UnboundedReceiver<DiscoveryEvent>)> {
        let socket = bind_udp(config.port)?;
        let local_port = socket.local_addr()?.port();
        let announce = Hello::new(identity, device, service_port, true).encode(identity)?;
        let reply = Hello::new(identity, device, service_port, false).encode(identity)?;

        let (commands, command_rx) = mpsc::unbounded_channel();
        let (events, event_rx) = mpsc::unbounded_channel();
        let peers = Arc::new(Mutex::new(HashMap::new()));
        let worker = Worker {
            socket,
            own: identity.fingerprint(),
            announce,
            reply,
            config,
            joined: Vec::new(),
            peers: peers.clone(),
            replied: HashMap::new(),
            events,
        };
        let task = tokio::spawn(worker.run(command_rx));
        Ok((
            Self {
                commands,
                peers,
                local_port,
                service_port,
                task,
            },
            event_rx,
        ))
    }

    /// The UDP port actually bound (useful when the configured port was 0).
    #[must_use]
    pub fn local_port(&self) -> u16 {
        self.local_port
    }

    /// Devices currently in the list.
    #[must_use]
    pub fn peers(&self) -> Vec<Peer> {
        let peers = self.peers.lock().unwrap_or_else(PoisonError::into_inner);
        let mut list: Vec<Peer> = peers.values().cloned().collect();
        list.sort_by(|a, b| a.name.cmp(&b.name));
        list
    }

    /// Sends an announcement now instead of waiting for the next interval.
    pub fn announce_now(&self) {
        let _ = self.commands.send(Command::AnnounceNow);
    }

    /// Sends a hello straight to one address, such as an IP the user typed. A Way2Go device
    /// there replies, and appears as [`DiscoveryEvent::Found`].
    pub fn probe(&self, addr: SocketAddr) {
        let _ = self.commands.send(Command::Probe(addr));
    }

    /// Changes how this device describes itself, such as after the user renames it, and
    /// announces the new name straight away. `identity` must be the one discovery started with.
    pub fn set_device(&self, identity: &Identity, device: &DeviceInfo) -> Result<()> {
        let announce = Hello::new(identity, device, self.service_port, true).encode(identity)?;
        let reply = Hello::new(identity, device, self.service_port, false).encode(identity)?;
        let _ = self.commands.send(Command::Update { announce, reply });
        let _ = self.commands.send(Command::AnnounceNow);
        Ok(())
    }
}

fn bind_udp(port: u16) -> Result<UdpSocket> {
    let socket = Socket::new(Domain::IPV4, Type::DGRAM, Some(Protocol::UDP))?;
    // Lets several Way2Go instances on one machine share the discovery port.
    socket.set_reuse_address(true)?;
    socket.set_nonblocking(true)?;
    socket.bind(&SocketAddrV4::new(Ipv4Addr::UNSPECIFIED, port).into())?;
    // Hellos never leave the local network, and same-machine instances see each other.
    socket.set_multicast_ttl_v4(1)?;
    socket.set_multicast_loop_v4(true)?;
    Ok(UdpSocket::from_std(socket.into())?)
}

struct Worker {
    socket: UdpSocket,
    own: Fingerprint,
    announce: Vec<u8>,
    reply: Vec<u8>,
    config: DiscoveryConfig,
    joined: Vec<Ipv4Addr>,
    peers: Arc<Mutex<HashMap<Fingerprint, Peer>>>,
    replied: HashMap<SocketAddr, Instant>,
    events: mpsc::UnboundedSender<DiscoveryEvent>,
}

impl Worker {
    async fn run(mut self, mut commands: mpsc::UnboundedReceiver<Command>) {
        let mut announce = tokio::time::interval(self.config.announce_interval);
        let mut prune = tokio::time::interval(Duration::from_secs(1));
        let mut buf = vec![0u8; MAX_DATAGRAM];
        loop {
            tokio::select! {
                _ = announce.tick() => self.announce().await,
                _ = prune.tick() => self.prune(),
                command = commands.recv() => match command {
                    Some(Command::AnnounceNow) => self.announce().await,
                    Some(Command::Probe(addr)) => {
                        let _ = self.socket.send_to(&self.announce, addr).await;
                    }
                    Some(Command::Update { announce, reply }) => {
                        self.announce = announce;
                        self.reply = reply;
                        // Peers that heard the old name recently should hear the new one now.
                        self.replied.clear();
                    }
                    None => return,
                },
                received = self.socket.recv_from(&mut buf) => {
                    // Errors here are per datagram (for example an ICMP "port unreachable"
                    // reported by Windows); keep listening.
                    if let Ok((len, from)) = received {
                        self.handle(&buf[..len], from).await;
                    }
                }
            }
        }
    }

    /// Joins the group on any new interface, then multicasts an announcement on each.
    async fn announce(&mut self) {
        let interfaces = self.config.interfaces.clone().unwrap_or_else(|| {
            crate::net::local_ipv4_interfaces()
                .into_iter()
                .map(|i| i.ip)
                .collect()
        });
        let target = SocketAddrV4::new(self.config.group, self.config.port);
        for ip in interfaces {
            let sock = SockRef::from(&self.socket);
            if !self.joined.contains(&ip) && sock.join_multicast_v4(&self.config.group, &ip).is_ok()
            {
                self.joined.push(ip);
            }
            if sock.set_multicast_if_v4(&ip).is_ok() {
                // An interface without a multicast route just fails; the others still work.
                let _ = self.socket.send_to(&self.announce, target).await;
            }
        }
    }

    async fn handle(&mut self, datagram: &[u8], from: SocketAddr) {
        let hello = match Hello::decode(datagram) {
            Ok(hello) => hello,
            Err(Error::UnsupportedSuite(_)) => {
                if let Ok(probe) = serde_json::from_slice::<VersionProbe>(datagram) {
                    let _ = self.events.send(DiscoveryEvent::Incompatible {
                        addr: from.ip(),
                        name: clean_name(&probe.name),
                        version: probe.v,
                    });
                }
                return;
            }
            Err(_) => return,
        };
        if hello.fingerprint == self.own {
            return;
        }
        if hello.announce {
            self.reply_to(from).await;
        }
        // Port 0 means "looking, not receiving": answer it, but do not list it.
        if hello.port == 0 {
            return;
        }
        let peer = Peer {
            fingerprint: hello.fingerprint,
            ed25519: hello.ed25519,
            name: clean_name(&hello.name),
            device_type: hello.device_type,
            addr: SocketAddr::new(from.ip(), hello.port),
            last_seen: Instant::now(),
        };
        let changed = {
            let mut peers = self.peers.lock().unwrap_or_else(PoisonError::into_inner);
            match peers.get_mut(&peer.fingerprint) {
                // Someone else claiming a fingerprint we already hear from with another key:
                // ignore it until the real device times out.
                Some(old) if old.ed25519 != peer.ed25519 => return,
                Some(old) => {
                    let changed = old.name != peer.name
                        || old.device_type != peer.device_type
                        || old.addr != peer.addr;
                    *old = peer.clone();
                    changed
                }
                None => {
                    peers.insert(peer.fingerprint, peer.clone());
                    true
                }
            }
        };
        if changed {
            let _ = self.events.send(DiscoveryEvent::Found(peer));
        }
    }

    /// Answers an announcement by unicast, at most once per [`REPLY_GAP`] per address.
    async fn reply_to(&mut self, to: SocketAddr) {
        let now = Instant::now();
        let recent = self
            .replied
            .get(&to)
            .is_some_and(|t| now.duration_since(*t) < REPLY_GAP);
        if !recent {
            self.replied.insert(to, now);
            let _ = self.socket.send_to(&self.reply, to).await;
        }
    }

    fn prune(&mut self) {
        let now = Instant::now();
        let timeout = self.config.peer_timeout;
        let lost: Vec<Fingerprint> = {
            let mut peers = self.peers.lock().unwrap_or_else(PoisonError::into_inner);
            let lost = peers
                .values()
                .filter(|p| now.duration_since(p.last_seen) > timeout)
                .map(|p| p.fingerprint)
                .collect::<Vec<_>>();
            for fp in &lost {
                peers.remove(fp);
            }
            lost
        };
        for fp in lost {
            let _ = self.events.send(DiscoveryEvent::Lost(fp));
        }
        self.replied
            .retain(|_, t| now.duration_since(*t) < REPLY_GAP * 2);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn device() -> DeviceInfo {
        DeviceInfo::new("Test PC", DeviceType::Desktop)
    }

    #[test]
    fn hello_round_trip() {
        let id = Identity::generate().unwrap();
        let hello = Hello::new(&id, &device(), 52020, true);
        let bytes = hello.encode(&id).unwrap();
        assert!(bytes.len() < 700, "hello is {} bytes", bytes.len());
        assert_eq!(Hello::decode(&bytes).unwrap(), hello);
    }

    #[test]
    fn tampered_hello_is_rejected() {
        let id = Identity::generate().unwrap();
        let bytes = Hello::new(&id, &device(), 52020, true).encode(&id).unwrap();
        let tampered = String::from_utf8(bytes)
            .unwrap()
            .replace("Test PC", "Evil PC");
        assert!(matches!(
            Hello::decode(tampered.as_bytes()),
            Err(Error::BadSignature)
        ));
    }

    #[test]
    fn hello_signed_by_another_key_is_rejected() {
        let id = Identity::generate().unwrap();
        let other = Identity::generate().unwrap();
        let mut hello = Hello::new(&id, &device(), 52020, true);
        hello.ed25519 = other.ed25519_public();
        let bytes = hello.encode(&id).unwrap();
        assert!(Hello::decode(&bytes).is_err());
    }

    #[test]
    fn other_versions_are_reported_as_unsupported() {
        let id = Identity::generate().unwrap();
        let mut hello = Hello::new(&id, &device(), 52020, true);
        hello.v = 2;
        let bytes = hello.encode(&id).unwrap();
        assert!(matches!(
            Hello::decode(&bytes),
            Err(Error::UnsupportedSuite(_))
        ));
        hello.v = 1;
        hello.suite = "w2g-classic".into();
        let bytes = hello.encode(&id).unwrap();
        assert!(matches!(
            Hello::decode(&bytes),
            Err(Error::UnsupportedSuite(_))
        ));
    }

    #[test]
    fn garbage_is_rejected() {
        assert!(Hello::decode(b"").is_err());
        assert!(Hello::decode(b"{\"v\":1}").is_err());
        assert!(Hello::decode(&[0xff; 64]).is_err());
    }
}
