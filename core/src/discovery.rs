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
//!
//! A hello carries only the Ed25519 half of the identity, so its signature cannot show that the
//! fingerprint belongs to the signer: anyone can sign a hello that claims someone else's
//! fingerprint. When two hellos claim one fingerprint with different keys, discovery settles it
//! with a secure connection to each claimant (the same check a scan does). The key the real
//! device proves is remembered, and hellos for that fingerprint signed by any other key are
//! dropped from then on, so a forger can neither hide a real device by announcing first nor
//! push it out later.
//!
//! A hidden device ([`Discovery::set_hidden`]) only listens. It sends no datagram and makes none of
//! those secure connections, whatever arrives, because each would tell its name or identity to
//! whoever provoked it. Every datagram leaves through one gate that checks this.

use std::collections::HashMap;
use std::net::{IpAddr, Ipv4Addr, SocketAddr, SocketAddrV4};
use std::sync::{Arc, Mutex, PoisonError};
use std::time::{Duration, Instant};

use serde::{Deserialize, Serialize};
use socket2::{Domain, Protocol, SockRef, Socket, Type};
use tokio::net::UdpSocket;
use tokio::sync::mpsc;
use tokio::task::{JoinHandle, JoinSet};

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
/// Largest hello accepted: one unfragmented UDP payload on a 1500-byte Ethernet link. A real
/// hello is 500 to 950 bytes, depending on the device name; bigger datagrams are dropped
/// before any parsing.
pub const MAX_HELLO_BYTES: usize = 1472;
/// Smallest datagram worth parsing. Anything shorter cannot hold the required fields.
const MIN_HELLO_BYTES: usize = 64;
/// Receive buffer size. Larger than [`MAX_HELLO_BYTES`], so an oversized datagram is seen as
/// oversized (and dropped) rather than silently cut to a parsable length.
const RECV_BUFFER: usize = 2048;
/// Most devices kept in the list. A real network has a handful; the cap stops a flood of
/// made-up identities from using up memory.
pub const MAX_PEERS: usize = 256;
/// Minimum gap between unicast replies to the same IP address.
const REPLY_GAP: Duration = Duration::from_secs(1);
/// Datagrams one IP address may send in a burst before it is throttled.
const SOURCE_BURST: f64 = 8.0;
/// Datagrams per second one IP address may send once its burst is used. A device announces
/// every five seconds and replies at most once a second, far below this.
const SOURCE_RATE: f64 = 4.0;
/// Replies this device may send in a burst, to all addresses together.
const REPLY_BURST: f64 = 32.0;
/// Replies per second this device may send once that burst is used, so a flood of replayed
/// hellos with forged sources cannot turn it into a traffic reflector.
const REPLY_RATE: f64 = 16.0;
/// Minimum gap between two "incompatible device" events for the same IP address.
const INCOMPATIBLE_GAP: Duration = Duration::from_secs(60);
/// "Incompatible device" events in a burst, for all addresses together.
const INCOMPATIBLE_BURST: f64 = 8.0;
/// Such events per second once that burst is used. They need no signature, so anyone can make them up
/// with a new source address each time; each one is a line on the user's screen.
const INCOMPATIBLE_RATE: f64 = 0.1;
/// Shortest gap between two secure checks of the same fingerprint's claimants.
const VERIFY_GAP: Duration = Duration::from_secs(10);
/// Most secure checks in flight at once.
const MAX_VERIFYING: usize = 4;
/// Time one secure check may take, connection and handshake included.
const VERIFY_TIMEOUT: Duration = Duration::from_secs(5);
/// Most IP addresses the rate limiter remembers at once.
const MAX_SOURCES: usize = 1024;
/// An address silent for this long is forgotten when the limiter's table is full.
const SOURCE_IDLE: Duration = Duration::from_secs(2);
/// Shortest allowed announce or interface-poll interval; zero would spin.
const MIN_INTERVAL: Duration = Duration::from_millis(50);
/// After this many receive errors in a row, each further one is followed by [`RECV_PAUSE`]. A few
/// are normal: Windows reports an ICMP "port unreachable" this way.
const RECV_ERRORS: u32 = 16;
/// The pause that keeps a socket that only fails, such as one the operating system has cut off,
/// from keeping a processor core busy.
const RECV_PAUSE: Duration = Duration::from_millis(100);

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

    /// Parses a datagram and checks its size, version, suite and signature.
    pub fn decode(datagram: &[u8]) -> Result<Self> {
        if datagram.len() > MAX_HELLO_BYTES {
            return Err(Error::MessageTooLarge);
        }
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
    /// How often the interface list is checked for networks that came or went, such as a
    /// hotspot being turned on or the Wi-Fi switching networks. A change re-joins the
    /// multicast group and announces straight away.
    pub interface_poll: Duration,
    /// How long a silent device stays in the list.
    pub peer_timeout: Duration,
    /// Listen only: see [`Discovery::set_hidden`].
    pub hidden: bool,
}

impl Default for DiscoveryConfig {
    fn default() -> Self {
        Self {
            group: MULTICAST_GROUP,
            port: DEFAULT_PORT,
            interfaces: None,
            announce_interval: Duration::from_secs(5),
            interface_poll: Duration::from_secs(3),
            peer_timeout: Duration::from_secs(16),
            hidden: false,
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
    /// Pin the interfaces, or follow the operating system again with `None`.
    SetInterfaces(Option<Vec<Ipv4Addr>>),
    /// The gate was closed: stop the secure checks that are running.
    Hidden,
    /// The gate was opened: announce this device.
    Shown,
}

/// Decides whether this device may say anything. Shared between [`Discovery`] and its worker, so
/// that hiding holds from the moment [`Discovery::set_hidden`] returns, not from when the worker
/// gets to it.
struct Gate {
    hidden: Mutex<bool>,
}

impl Gate {
    fn lock(&self) -> std::sync::MutexGuard<'_, bool> {
        self.hidden.lock().unwrap_or_else(PoisonError::into_inner)
    }

    fn is_closed(&self) -> bool {
        *self.lock()
    }

    /// Sends one datagram, unless this device is hidden. Failures are ignored: hellos are repeated.
    async fn send(&self, socket: &UdpSocket, datagram: &[u8], to: SocketAddr) {
        while socket.writable().await.is_ok() {
            // Held while sending: whoever closes the gate waits for this datagram, and none follows.
            let hidden = self.lock();
            if *hidden {
                return;
            }
            match socket.try_send_to(datagram, to) {
                Err(e) if e.kind() == std::io::ErrorKind::WouldBlock => {}
                _ => return,
            }
        }
    }
}

/// A running discovery service. Dropping it stops announcing and listening.
pub struct Discovery {
    commands: mpsc::UnboundedSender<Command>,
    peers: Arc<Mutex<HashMap<Fingerprint, Peer>>>,
    gate: Arc<Gate>,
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
        identity: &Arc<Identity>,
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
        let gate = Arc::new(Gate {
            hidden: Mutex::new(config.hidden),
        });
        let worker = Worker {
            socket,
            gate: gate.clone(),
            own: identity.fingerprint(),
            announce,
            reply,
            config,
            memberships: Memberships::default(),
            peers: peers.clone(),
            limiter: Limiter::new(Instant::now()),
            events,
            verifier: Verifier::new(identity.clone()),
        };
        let task = tokio::spawn(worker.run(command_rx));
        Ok((
            Self {
                commands,
                peers,
                gate,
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

    /// Hides this device, or shows it again. While hidden nothing at all is sent: no
    /// announcements, no answers, no probes and no secure checks. Devices that announce
    /// themselves are still found. Two devices that claim one fingerprint cannot be told apart
    /// without a secure check, so meanwhile the one that is listed already stays.
    ///
    /// Nothing is sent any more once this returns, except that a secure check already under way
    /// may take a moment to stop. Others keep listing this device until their timeout. Showing it
    /// again announces it straight away.
    pub fn set_hidden(&self, hidden: bool) {
        let was = std::mem::replace(&mut *self.gate.lock(), hidden);
        if was != hidden {
            let _ = self.commands.send(if hidden {
                Command::Hidden
            } else {
                Command::Shown
            });
        }
    }

    /// Pins the interfaces discovery multicasts on (`Some`), or goes back to following the
    /// operating system's list (`None`). Takes effect straight away: new interfaces are joined
    /// and announced on.
    pub fn set_interfaces(&self, interfaces: Option<Vec<Ipv4Addr>>) {
        let _ = self.commands.send(Command::SetInterfaces(interfaces));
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
    /// The only way out of `socket`.
    gate: Arc<Gate>,
    own: Fingerprint,
    announce: Vec<u8>,
    reply: Vec<u8>,
    config: DiscoveryConfig,
    memberships: Memberships,
    peers: Arc<Mutex<HashMap<Fingerprint, Peer>>>,
    limiter: Limiter,
    events: mpsc::UnboundedSender<DiscoveryEvent>,
    verifier: Verifier,
}

impl Worker {
    async fn run(mut self, mut commands: mpsc::UnboundedReceiver<Command>) {
        let mut announce = ticker(self.config.announce_interval);
        let mut poll = ticker(self.config.interface_poll);
        let mut prune = ticker(Duration::from_secs(1));
        let mut buf = vec![0u8; RECV_BUFFER];
        let mut errors = 0u32;
        self.refresh_interfaces();
        loop {
            tokio::select! {
                _ = announce.tick() => self.announce().await,
                _ = poll.tick() => {
                    if self.refresh_interfaces() {
                        self.announce().await;
                    }
                }
                _ = prune.tick() => self.prune(),
                command = commands.recv() => match command {
                    Some(Command::AnnounceNow) => {
                        // Someone is waiting, perhaps because the network was only just turned on
                        // or allowed: look at it now, not at the next poll.
                        self.refresh_interfaces();
                        self.announce().await;
                    }
                    Some(Command::Probe(addr)) => {
                        self.gate.send(&self.socket, &self.announce, addr).await;
                    }
                    Some(Command::Update { announce, reply }) => {
                        self.announce = announce;
                        self.reply = reply;
                        // Peers that heard the old name recently should hear the new one now.
                        self.limiter.forget_replies();
                    }
                    Some(Command::SetInterfaces(interfaces)) => {
                        self.config.interfaces = interfaces;
                        if self.refresh_interfaces() {
                            self.announce().await;
                        }
                    }
                    // Dropping them aborts them.
                    Some(Command::Hidden) => self.verifier.checks = JoinSet::new(),
                    Some(Command::Shown) => {
                        self.refresh_interfaces();
                        self.announce().await;
                    }
                    None => return,
                },
                Some(proof) = self.verifier.checks.join_next(), if !self.verifier.checks.is_empty() => {
                    if let Ok(Some(proof)) = proof {
                        self.apply_proof(proof);
                    }
                }
                received = self.socket.recv_from(&mut buf) => {
                    // Errors here are per datagram (for example an ICMP "port unreachable"
                    // reported by Windows, or a datagram too big for the buffer); keep listening.
                    if let Ok((len, from)) = received {
                        errors = 0;
                        self.handle(&buf[..len], from).await;
                    } else {
                        errors = errors.saturating_add(1);
                        if errors > RECV_ERRORS {
                            tokio::time::sleep(RECV_PAUSE).await;
                        }
                    }
                }
            }
        }
    }

    /// The interfaces discovery should use now: the pinned list, or the operating system's.
    fn wanted_interfaces(&self) -> Vec<LocalAddr> {
        match &self.config.interfaces {
            // Pinned addresses come without a prefix; /24 is what home networks and hotspots use.
            Some(pinned) => pinned
                .iter()
                .map(|&ip| LocalAddr { ip, prefix_len: 24 })
                .collect(),
            None => crate::net::local_ipv4_interfaces()
                .into_iter()
                .map(|i| LocalAddr {
                    ip: i.ip,
                    prefix_len: i.prefix_len,
                })
                .collect(),
        }
    }

    /// Re-reads the interface list and brings the multicast memberships in line with it.
    /// Returns whether the list changed, in which case the caller announces straight away.
    fn refresh_interfaces(&mut self) -> bool {
        let wanted = self.wanted_interfaces();
        let mut ops = SocketMembership {
            socket: SockRef::from(&self.socket),
            group: self.config.group,
        };
        self.memberships.sync(wanted, &mut ops)
    }

    /// Multicasts an announcement on each interface, unless this device is hidden.
    async fn announce(&mut self) {
        if self.gate.is_closed() {
            return;
        }
        let target = SocketAddr::from((self.config.group, self.config.port));
        for ip in self
            .memberships
            .wanted
            .iter()
            .map(|l| l.ip)
            .collect::<Vec<_>>()
        {
            if SockRef::from(&self.socket).set_multicast_if_v4(&ip).is_ok() {
                // An interface without a multicast route just fails; the others still work. So
                // does every one while Android 17 withholds its local network permission (EPERM);
                // the socket stays good, and the first hello after that gets through.
                self.gate.send(&self.socket, &self.announce, target).await;
            }
        }
    }

    /// Whether `ip` is on the local network, and a reply to it stays there: loopback, a private or link-local
    /// address, or an address on one of this device's own networks (some LANs use public
    /// addresses). Private addresses are always allowed, so a hotspot interface the operating
    /// system does not list still gets answers; the reply budget bounds anything else.
    fn on_link(&self, ip: Ipv4Addr) -> bool {
        ip.is_loopback()
            || ip.is_private()
            || ip.is_link_local()
            || self
                .memberships
                .wanted
                .iter()
                .any(|l| crate::net::same_network(ip, l.ip, l.prefix_len))
    }

    async fn handle(&mut self, datagram: &[u8], from: SocketAddr) {
        let IpAddr::V4(source) = from.ip() else {
            return;
        };
        // Cheap checks first, before any parsing or signature work.
        if !plausible_hello(datagram) || datagram == self.announce || datagram == self.reply {
            return;
        }
        let now = Instant::now();
        if !self.limiter.admit(from.ip(), now) {
            return;
        }
        let hello = match Hello::decode(datagram) {
            Ok(hello) => hello,
            Err(Error::UnsupportedSuite(_)) => {
                if self.on_link(source)
                    && self.limiter.allow_incompatible(from.ip(), now)
                    && let Ok(probe) = serde_json::from_slice::<VersionProbe>(datagram)
                {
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
        // Only local addresses are listed and answered: nearby devices have no others, and forged
        // sources cannot aim replies at hosts on the internet.
        if hello.fingerprint == self.own || !self.on_link(source) {
            return;
        }
        // Answer announcements within the reply budget, unless this device is hidden.
        let hidden = self.gate.is_closed();
        if hello.announce && !hidden && self.limiter.allow_reply(from.ip(), now) {
            self.gate.send(&self.socket, &self.reply, from).await;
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
            last_seen: now,
        };
        // A key other than the one this fingerprint's device proved: forged.
        if self
            .verifier
            .proven
            .get(&peer.fingerprint)
            .is_some_and(|key| *key != peer.ed25519)
        {
            return;
        }
        let changed = {
            let mut peers = self.peers.lock().unwrap_or_else(PoisonError::into_inner);
            let full = peers.len() >= MAX_PEERS;
            match peers.get_mut(&peer.fingerprint) {
                // Two keys claim one fingerprint, and at most one of them can be the device's.
                // Neither wins on timing: both are checked over a secure channel, and the list
                // follows whichever proves the fingerprint.
                Some(old) if old.ed25519 != peer.ed25519 => {
                    // Not while hidden: a check tells the claimant who is asking, and anyone can
                    // provoke one with two hellos.
                    let listed = old.clone();
                    drop(peers);
                    // Asked again, since a reply may have gone out in between, and held, so that
                    // hiding stops this check too if it comes a moment later.
                    let hidden = self.gate.lock();
                    if !*hidden {
                        self.verifier.check(listed, peer, now);
                    }
                    return;
                }
                Some(old) => {
                    let changed = old.name != peer.name
                        || old.device_type != peer.device_type
                        || old.addr != peer.addr;
                    *old = peer.clone();
                    changed
                }
                // A full list keeps the devices it has rather than letting a flood push them out.
                None if full => return,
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

    /// Applies the outcome of a secure check: the list shows the claimant whose key the device
    /// proved, and nobody if no listed or checked claimant has it.
    fn apply_proof(&mut self, proof: Proof) {
        let fingerprint = proof.candidate.fingerprint;
        self.verifier.remember(fingerprint, proof.ed25519);
        let event = {
            let mut peers = self.peers.lock().unwrap_or_else(PoisonError::into_inner);
            match peers.get(&fingerprint) {
                Some(listed) if listed.ed25519 == proof.ed25519 => None,
                _ if proof.candidate.ed25519 == proof.ed25519 => {
                    let mut real = proof.candidate;
                    real.last_seen = Instant::now();
                    peers.insert(fingerprint, real.clone());
                    Some(DiscoveryEvent::Found(real))
                }
                Some(_) => {
                    peers.remove(&fingerprint);
                    Some(DiscoveryEvent::Lost(fingerprint))
                }
                None => None,
            }
        };
        if let Some(event) = event {
            let _ = self.events.send(event);
        }
    }

    fn prune(&mut self) {
        let now = Instant::now();
        self.verifier.prune(now);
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
        self.limiter.prune(now);
    }
}

/// What a secure check proved: the Ed25519 key of the device that owns a fingerprint.
struct Proof {
    /// The claimant that was checked, as its hello described it.
    candidate: Peer,
    /// The Ed25519 half of the identity the device at the candidate's address proved.
    ed25519: [u8; 32],
}

/// Settles fingerprints claimed with two different keys, with bounded work: at most
/// [`MAX_VERIFYING`] checks in flight, one round per fingerprint per [`VERIFY_GAP`], and at most
/// [`MAX_PEERS`] remembered results.
struct Verifier {
    identity: Arc<Identity>,
    /// Running checks. Dropped (and so aborted) with the worker.
    checks: JoinSet<Option<Proof>>,
    /// Ed25519 keys proven over a secure channel, by fingerprint.
    proven: HashMap<Fingerprint, [u8; 32]>,
    /// When each fingerprint's claimants were last checked.
    last_check: HashMap<Fingerprint, Instant>,
}

impl Verifier {
    fn new(identity: Arc<Identity>) -> Self {
        Self {
            identity,
            checks: JoinSet::new(),
            proven: HashMap::new(),
            last_check: HashMap::new(),
        }
    }

    /// Starts a secure check of both claimants of a fingerprint, unless one ran recently or too
    /// many are running.
    fn check(&mut self, listed: Peer, newcomer: Peer, now: Instant) {
        let fingerprint = listed.fingerprint;
        if self
            .last_check
            .get(&fingerprint)
            .is_some_and(|at| now.duration_since(*at) < VERIFY_GAP)
        {
            return;
        }
        if self.checks.len() + 2 > MAX_VERIFYING || self.last_check.len() >= MAX_PEERS {
            return;
        }
        self.last_check.insert(fingerprint, now);
        for candidate in [listed, newcomer] {
            let identity = self.identity.clone();
            self.checks.spawn(async move {
                let proven = tokio::time::timeout(VERIFY_TIMEOUT, async {
                    let conn = crate::transfer::connect(
                        &identity,
                        candidate.addr,
                        Some(candidate.fingerprint),
                    )
                    .await
                    .ok()?;
                    <[u8; 32]>::try_from(conn.peer().peer.ed25519.as_slice()).ok()
                })
                .await
                .ok()??;
                Some(Proof {
                    candidate,
                    ed25519: proven,
                })
            });
        }
    }

    /// Records a fingerprint's proven key, keeping the table bounded.
    fn remember(&mut self, fingerprint: Fingerprint, ed25519: [u8; 32]) {
        if self.proven.len() >= MAX_PEERS && !self.proven.contains_key(&fingerprint) {
            // Arbitrary eviction is fine: a forgotten key is proven again on the next conflict.
            if let Some(old) = self.proven.keys().next().copied() {
                self.proven.remove(&old);
            }
        }
        self.proven.insert(fingerprint, ed25519);
    }

    /// Forgets check times old enough not to matter.
    fn prune(&mut self, now: Instant) {
        self.last_check
            .retain(|_, at| now.duration_since(*at) < VERIFY_GAP);
    }
}

/// A Tokio interval that never spins and does not burst after the computer wakes up.
fn ticker(period: Duration) -> tokio::time::Interval {
    let mut interval = tokio::time::interval(period.max(MIN_INTERVAL));
    interval.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Delay);
    interval
}

/// Size and shape checks done before parsing: a hello is a JSON object of bounded size.
fn plausible_hello(datagram: &[u8]) -> bool {
    (MIN_HELLO_BYTES..=MAX_HELLO_BYTES).contains(&datagram.len()) && datagram.first() == Some(&b'{')
}

/// One of this device's IPv4 addresses and its network's prefix length.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
struct LocalAddr {
    ip: Ipv4Addr,
    prefix_len: u8,
}

/// Joining and leaving the multicast group on one interface.
trait MembershipOps {
    fn join(&mut self, ip: Ipv4Addr) -> std::io::Result<()>;
    fn leave(&mut self, ip: Ipv4Addr) -> std::io::Result<()>;
}

/// [`MembershipOps`] on the discovery socket.
struct SocketMembership<'a> {
    socket: SockRef<'a>,
    group: Ipv4Addr,
}

impl MembershipOps for SocketMembership<'_> {
    fn join(&mut self, ip: Ipv4Addr) -> std::io::Result<()> {
        self.socket.join_multicast_v4(&self.group, &ip)
    }

    fn leave(&mut self, ip: Ipv4Addr) -> std::io::Result<()> {
        self.socket.leave_multicast_v4(&self.group, &ip)
    }
}

/// Which interfaces discovery uses, and on which of them the multicast group is joined.
#[derive(Debug, Default)]
struct Memberships {
    /// Interfaces in use, sorted, at most [`crate::net::MAX_INTERFACES`].
    wanted: Vec<LocalAddr>,
    /// Interfaces the group is joined on.
    joined: Vec<Ipv4Addr>,
}

impl Memberships {
    /// Moves to `wanted`: leaves the group on interfaces that went away and joins it on new
    /// ones. Joins that failed earlier (an interface still coming up) are retried. Returns
    /// whether the set of interfaces changed.
    fn sync(&mut self, mut wanted: Vec<LocalAddr>, ops: &mut impl MembershipOps) -> bool {
        wanted.sort_by_key(|l| (l.ip, l.prefix_len));
        wanted.dedup_by_key(|l| l.ip);
        wanted.truncate(crate::net::MAX_INTERFACES);
        let changed = wanted != self.wanted;

        let gone: Vec<Ipv4Addr> = self
            .joined
            .iter()
            .copied()
            .filter(|ip| !wanted.iter().any(|l| l.ip == *ip))
            .collect();
        for ip in &gone {
            // The address may already be gone with its interface; nothing to undo then.
            let _ = ops.leave(*ip);
        }
        if !gone.is_empty() {
            // Two addresses on one interface share one membership, so leaving through one can
            // drop the other's. Confirm every remaining one: a join that is already in place
            // answers "address in use".
            self.joined.clear();
        }
        for l in &wanted {
            if self.joined.contains(&l.ip) {
                continue;
            }
            match ops.join(l.ip) {
                Ok(()) => self.joined.push(l.ip),
                Err(e) if e.kind() == std::io::ErrorKind::AddrInUse => self.joined.push(l.ip),
                // Retried at the next poll.
                Err(_) => {}
            }
        }
        self.wanted = wanted;
        changed
    }
}

/// A token bucket: `capacity` tokens, refilled at `rate` per second.
#[derive(Debug, Clone, Copy)]
struct Bucket {
    tokens: f64,
    last: Instant,
}

impl Bucket {
    fn full(capacity: f64, now: Instant) -> Self {
        Self {
            tokens: capacity,
            last: now,
        }
    }

    /// Takes one token if there is one.
    fn take(&mut self, capacity: f64, rate: f64, now: Instant) -> bool {
        let elapsed = now.saturating_duration_since(self.last).as_secs_f64();
        self.tokens = (self.tokens + elapsed * rate).min(capacity);
        self.last = now;
        if self.tokens >= 1.0 {
            self.tokens -= 1.0;
            true
        } else {
            false
        }
    }
}

/// What the limiter remembers about one IP address.
#[derive(Debug, Clone, Copy)]
struct Source {
    packets: Bucket,
    last_seen: Instant,
    last_reply: Option<Instant>,
    last_incompatible: Option<Instant>,
}

/// Per-address and global limits on datagrams handled, replies sent and events raised, in a
/// table of bounded size. Times are passed in, so tests can run it without waiting.
#[derive(Debug)]
struct Limiter {
    sources: HashMap<IpAddr, Source>,
    replies: Bucket,
    incompatible: Bucket,
}

impl Limiter {
    fn new(now: Instant) -> Self {
        Self {
            sources: HashMap::new(),
            replies: Bucket::full(REPLY_BURST, now),
            incompatible: Bucket::full(INCOMPATIBLE_BURST, now),
        }
    }

    /// Whether a datagram from `ip` may be parsed. Fails closed when the table is full of
    /// addresses that are all still active.
    fn admit(&mut self, ip: IpAddr, now: Instant) -> bool {
        if !self.sources.contains_key(&ip) && self.sources.len() >= MAX_SOURCES {
            self.sources
                .retain(|_, s| now.saturating_duration_since(s.last_seen) < SOURCE_IDLE);
            if self.sources.len() >= MAX_SOURCES {
                return false;
            }
        }
        let source = self.sources.entry(ip).or_insert_with(|| Source {
            packets: Bucket::full(SOURCE_BURST, now),
            last_seen: now,
            last_reply: None,
            last_incompatible: None,
        });
        source.last_seen = now;
        source.packets.take(SOURCE_BURST, SOURCE_RATE, now)
    }

    /// Whether this device may reply to `ip` now: at most once per [`REPLY_GAP`] per address,
    /// and within the global reply budget. Only for addresses [`Self::admit`] let in.
    fn allow_reply(&mut self, ip: IpAddr, now: Instant) -> bool {
        let Some(source) = self.sources.get_mut(&ip) else {
            return false;
        };
        if source
            .last_reply
            .is_some_and(|t| now.saturating_duration_since(t) < REPLY_GAP)
        {
            return false;
        }
        if !self.replies.take(REPLY_BURST, REPLY_RATE, now) {
            return false;
        }
        source.last_reply = Some(now);
        true
    }

    /// Whether an "incompatible device" event for `ip` may be raised now.
    fn allow_incompatible(&mut self, ip: IpAddr, now: Instant) -> bool {
        let Some(source) = self.sources.get_mut(&ip) else {
            return false;
        };
        if source
            .last_incompatible
            .is_some_and(|t| now.saturating_duration_since(t) < INCOMPATIBLE_GAP)
        {
            return false;
        }
        if !self
            .incompatible
            .take(INCOMPATIBLE_BURST, INCOMPATIBLE_RATE, now)
        {
            return false;
        }
        source.last_incompatible = Some(now);
        true
    }

    /// Lets every address get a reply again, such as after this device was renamed.
    fn forget_replies(&mut self) {
        for source in self.sources.values_mut() {
            source.last_reply = None;
        }
    }

    /// Forgets addresses that have been quiet long enough to have nothing left to limit.
    fn prune(&mut self, now: Instant) {
        self.sources.retain(|_, s| {
            let quiet = now.saturating_duration_since(s.last_seen);
            quiet < SOURCE_IDLE
                || s.last_incompatible
                    .is_some_and(|t| now.saturating_duration_since(t) < INCOMPATIBLE_GAP)
        });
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

    #[test]
    fn longest_names_still_fit_in_a_hello() {
        let id = Identity::generate().unwrap();
        let name: String = "\u{1F600}\"".repeat(MAX_NAME_CHARS);
        let hello = Hello::new(
            &id,
            &DeviceInfo::new(&name, DeviceType::Tablet),
            65535,
            false,
        );
        let bytes = hello.encode(&id).unwrap();
        assert!(
            bytes.len() <= MAX_HELLO_BYTES,
            "hello is {} bytes",
            bytes.len()
        );
        assert!(plausible_hello(&bytes));
        assert_eq!(Hello::decode(&bytes).unwrap(), hello);
    }

    #[test]
    fn oversized_and_malformed_datagrams_are_dropped_before_parsing() {
        let id = Identity::generate().unwrap();
        let bytes = Hello::new(&id, &device(), 52020, true).encode(&id).unwrap();
        // Padding a valid hello with whitespace keeps it valid JSON, but too big.
        let mut padded = bytes.clone();
        padded.truncate(padded.len() - 1);
        padded.extend(std::iter::repeat_n(b' ', MAX_HELLO_BYTES));
        padded.push(b'}');
        assert!(!plausible_hello(&padded));
        assert!(matches!(
            Hello::decode(&padded),
            Err(Error::MessageTooLarge)
        ));

        assert!(!plausible_hello(b""));
        assert!(!plausible_hello(b"{\"v\":1}"));
        assert!(!plausible_hello(&[b'['; 100]));
        assert!(!plausible_hello(&[0u8; 200]));
        assert!(plausible_hello(&bytes));
    }

    fn v4(last: u8) -> IpAddr {
        IpAddr::V4(Ipv4Addr::new(192, 168, 1, last))
    }

    #[test]
    fn one_source_is_throttled_after_its_burst() {
        let t0 = Instant::now();
        let mut limiter = Limiter::new(t0);
        #[allow(clippy::cast_possible_truncation, clippy::cast_sign_loss)]
        let burst = SOURCE_BURST as usize;
        for _ in 0..burst {
            assert!(limiter.admit(v4(9), t0));
        }
        assert!(!limiter.admit(v4(9), t0), "burst used up");
        // Another address is unaffected.
        assert!(limiter.admit(v4(10), t0));
        // Tokens come back with time.
        assert!(limiter.admit(v4(9), t0 + Duration::from_millis(300)));
        assert!(!limiter.admit(v4(9), t0 + Duration::from_millis(300)));
    }

    #[test]
    fn replies_are_spaced_per_address_and_capped_overall() {
        let t0 = Instant::now();
        let mut limiter = Limiter::new(t0);
        // Only addresses that were admitted get replies.
        assert!(!limiter.allow_reply(v4(1), t0));
        assert!(limiter.admit(v4(1), t0));
        assert!(limiter.allow_reply(v4(1), t0));
        assert!(!limiter.allow_reply(v4(1), t0 + REPLY_GAP / 2));
        assert!(limiter.allow_reply(v4(1), t0 + REPLY_GAP));

        // A flood from many (forged) sources gets at most the global burst at once.
        let mut limiter = Limiter::new(t0);
        let mut replies = 0;
        for i in 0..=255u8 {
            let ip = IpAddr::V4(Ipv4Addr::new(10, 0, 0, i));
            if limiter.admit(ip, t0) && limiter.allow_reply(ip, t0) {
                replies += 1;
            }
        }
        #[allow(clippy::cast_possible_truncation, clippy::cast_sign_loss)]
        let burst = REPLY_BURST as usize;
        assert_eq!(replies, burst);
        // Renaming lets everyone hear the new name, but the global budget still holds.
        limiter.forget_replies();
        assert!(!limiter.allow_reply(IpAddr::V4(Ipv4Addr::new(10, 0, 0, 0)), t0));
    }

    #[test]
    fn incompatible_events_are_rate_limited() {
        let t0 = Instant::now();
        let mut limiter = Limiter::new(t0);
        assert!(limiter.admit(v4(5), t0));
        assert!(limiter.allow_incompatible(v4(5), t0));
        assert!(!limiter.allow_incompatible(v4(5), t0 + Duration::from_secs(1)));
        // Remembered across pruning until the gap is over.
        limiter.prune(t0 + Duration::from_secs(30));
        assert!(limiter.admit(v4(5), t0 + Duration::from_secs(30)));
        assert!(!limiter.allow_incompatible(v4(5), t0 + Duration::from_secs(30)));
        assert!(limiter.allow_incompatible(v4(5), t0 + INCOMPATIBLE_GAP + Duration::from_secs(1)));
    }

    #[test]
    fn incompatible_events_have_a_global_limit() {
        let t0 = Instant::now();
        let mut limiter = Limiter::new(t0);
        let mut events = 0;
        for minute in 0..10u32 {
            for i in 0..600u32 {
                let now = t0 + Duration::from_millis(u64::from(minute * 60_000 + i * 100));
                // A new made-up address every time.
                let ip = IpAddr::V4(Ipv4Addr::from(0x0a00_0000 + minute * 600 + i));
                if limiter.admit(ip, now) && limiter.allow_incompatible(ip, now) {
                    events += 1;
                }
            }
        }
        assert!((8..=70).contains(&events), "{events}");
    }

    #[test]
    fn source_table_is_bounded_and_recovers() {
        let t0 = Instant::now();
        let mut limiter = Limiter::new(t0);
        let ip = |i: usize| IpAddr::V4(Ipv4Addr::from(0x0a00_0000 + u32::try_from(i).unwrap()));
        for i in 0..MAX_SOURCES {
            assert!(limiter.admit(ip(i), t0));
        }
        // Full of active addresses: a new one is refused, known ones still work.
        assert!(!limiter.admit(ip(MAX_SOURCES), t0));
        assert!(limiter.admit(ip(0), t0));
        assert_eq!(limiter.sources.len(), MAX_SOURCES);
        // Once they go quiet, there is room again.
        let later = t0 + SOURCE_IDLE + Duration::from_millis(1);
        assert!(limiter.admit(ip(MAX_SOURCES), later));
        assert!(limiter.sources.len() <= MAX_SOURCES);
        limiter.prune(later + SOURCE_IDLE);
        assert!(limiter.sources.is_empty());
    }

    /// Records joins and leaves; fails joins for addresses in `broken`.
    #[derive(Default)]
    struct FakeOps {
        joins: Vec<Ipv4Addr>,
        leaves: Vec<Ipv4Addr>,
        broken: Vec<Ipv4Addr>,
        in_use: Vec<Ipv4Addr>,
    }

    impl MembershipOps for FakeOps {
        fn join(&mut self, ip: Ipv4Addr) -> std::io::Result<()> {
            self.joins.push(ip);
            if self.broken.contains(&ip) {
                Err(std::io::ErrorKind::AddrNotAvailable.into())
            } else if self.in_use.contains(&ip) {
                Err(std::io::ErrorKind::AddrInUse.into())
            } else {
                Ok(())
            }
        }

        fn leave(&mut self, ip: Ipv4Addr) -> std::io::Result<()> {
            self.leaves.push(ip);
            Ok(())
        }
    }

    fn addrs(list: &[[u8; 4]]) -> Vec<LocalAddr> {
        list.iter()
            .map(|&ip| LocalAddr {
                ip: Ipv4Addr::from(ip),
                prefix_len: 24,
            })
            .collect()
    }

    #[test]
    fn interface_changes_are_detected_and_rejoined() {
        let wifi = [192, 168, 1, 20];
        let hotspot = [192, 168, 43, 1];
        let mut m = Memberships::default();
        let mut ops = FakeOps::default();

        assert!(
            m.sync(addrs(&[wifi]), &mut ops),
            "first interface is a change"
        );
        assert_eq!(ops.joins, vec![Ipv4Addr::from(wifi)]);

        // Same list, in any order: no change, no work.
        assert!(!m.sync(addrs(&[wifi]), &mut ops));
        assert_eq!(ops.joins.len(), 1);

        // Turning on a hotspot adds an interface: joined, and reported as a change.
        assert!(m.sync(addrs(&[hotspot, wifi]), &mut ops));
        assert_eq!(ops.joins.last(), Some(&Ipv4Addr::from(hotspot)));
        assert_eq!(ops.leaves, [] as [Ipv4Addr; 0]);

        // Wi-Fi switching networks: the old address is left, every remaining one confirmed.
        let new_wifi = [10, 0, 0, 7];
        ops.in_use = vec![Ipv4Addr::from(hotspot)];
        assert!(m.sync(addrs(&[hotspot, new_wifi]), &mut ops));
        assert_eq!(ops.leaves, vec![Ipv4Addr::from(wifi)]);
        assert!(
            m.joined.contains(&Ipv4Addr::from(hotspot)),
            "already joined counts"
        );
        assert!(m.joined.contains(&Ipv4Addr::from(new_wifi)));
        assert_eq!(m.joined.len(), 2);

        // Everything gone (airplane mode).
        assert!(m.sync(Vec::new(), &mut ops));
        assert_eq!(m.joined, [] as [Ipv4Addr; 0]);
        assert_eq!(m.wanted, [] as [LocalAddr; 0]);
    }

    #[test]
    fn failed_joins_are_retried_without_counting_as_a_change() {
        let ip = [192, 168, 1, 20];
        let mut m = Memberships::default();
        let mut ops = FakeOps {
            broken: vec![Ipv4Addr::from(ip)],
            ..FakeOps::default()
        };
        assert!(m.sync(addrs(&[ip]), &mut ops));
        assert_eq!(m.joined, [] as [Ipv4Addr; 0]);
        ops.broken.clear();
        assert!(!m.sync(addrs(&[ip]), &mut ops));
        assert_eq!(m.joined, vec![Ipv4Addr::from(ip)]);
        assert_eq!(ops.joins.len(), 2);
    }

    #[test]
    fn interface_work_is_bounded() {
        let many: Vec<[u8; 4]> = (0..100u8).map(|i| [10, i, 0, 1]).collect();
        let mut m = Memberships::default();
        let mut ops = FakeOps::default();
        m.sync(addrs(&many), &mut ops);
        assert_eq!(m.wanted.len(), crate::net::MAX_INTERFACES);
        assert_eq!(ops.joins.len(), crate::net::MAX_INTERFACES);
    }

    #[tokio::test]
    async fn loopback_memberships_join_and_leave_on_a_real_socket() {
        let socket = bind_udp(0).unwrap();
        let mut ops = SocketMembership {
            socket: SockRef::from(&socket),
            group: MULTICAST_GROUP,
        };
        let mut m = Memberships::default();
        assert!(m.sync(addrs(&[[127, 0, 0, 1]]), &mut ops));
        assert_eq!(m.joined, vec![Ipv4Addr::LOCALHOST]);
        // Joining again is answered "already joined" and keeps the membership.
        assert!(!m.sync(addrs(&[[127, 0, 0, 1]]), &mut ops));
        assert!(m.sync(Vec::new(), &mut ops));
        assert_eq!(m.joined, [] as [Ipv4Addr; 0]);
    }
}
