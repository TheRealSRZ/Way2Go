//! The running Way2Go service behind the app: discovery, the receiver and outgoing sends.
//!
//! Everything here is plain Rust with a callback for events, so it can be tested with
//! `cargo test`. [`crate::api::node`] wraps it for flutter_rust_bridge.

use std::collections::{HashMap, HashSet};
use std::net::{Ipv4Addr, SocketAddr, SocketAddrV4};
use std::path::PathBuf;
use std::sync::{Arc, Mutex, PoisonError};
use std::time::Duration;

use anyhow::{Context, Result, anyhow};
use tokio::runtime::Handle;
use tokio::sync::{mpsc, watch};
use tokio::task::JoinHandle;
use tokio_util::sync::CancellationToken;
use way2go_core::discovery::DEFAULT_PORT;
use way2go_core::link::WebLink;
use way2go_core::plain_text;
use way2go_core::transfer::{IncomingOffer, OfferText, OutgoingFile, collect_files};
use way2go_core::uri::PairingUri;
use way2go_core::{
    CodeConfirmation, DeviceInfo, Discovery, DiscoveryConfig, DiscoveryEvent, Error as CoreError,
    Fingerprint, Identity, Receiver, ReceiverConfig, ReceiverEvent, Recipient, SendEvent,
    SendOptions, net, send_files, send_text,
};
use zeroize::Zeroizing;

use crate::api::types::{
    FileRisk, NearbyDevice, NodeConfig, NodeEvent, PairingLink, ReceivedText, SendFailure,
    SendTarget, SendUpdate, TextLink, TransferFile,
};

/// Where events go: the app's stream, or a channel in tests.
pub type Emit<T> = Arc<dyn Fn(T) + Send + Sync>;

/// How long one address gets to answer a scan or a typed-IP lookup.
const PROBE_TIMEOUT: Duration = way2go_core::scan::DEFAULT_PER_HOST;

/// This device's running service. Dropping it stops discovery and the receiver.
pub struct Node {
    identity: Arc<Identity>,
    /// How this device describes itself; the settings screen can change it.
    device: Mutex<DeviceInfo>,
    runtime: Handle,
    /// Discovery, restarted when receiving is turned on or off (see [`Node::set_receiving`]).
    discovery: Mutex<Discovery>,
    /// The transfer server, or `None` while receiving is off.
    receiver: Mutex<Option<Receiver>>,
    /// The receiver's settings, kept up to date while receiving is off so it can start again.
    receiver_config: Mutex<ReceiverConfig>,
    /// The TCP port receiving tries first.
    preferred_port: u16,
    /// Discovery settings, for restarts. Whether this device is hidden is in `hidden`.
    discovery_config: DiscoveryConfig,
    /// Whether this device is hidden (see [`Node::set_hidden`]). Changed and read for a restart
    /// only while `receiver_config` is locked, which also holds the devices that see it anyway.
    /// Scans watch it, to stop as soon as it is hidden.
    hidden: watch::Sender<bool>,
    /// Where every discovery and receiver instance sends its events, so [`Node::listen`] sees
    /// one stream across restarts.
    pipes: EventPipes,
    /// Serializes [`Node::set_receiving`] calls.
    switching: tokio::sync::Mutex<()>,
    /// Event channels, taken by the first [`Node::listen`].
    pending_events: Mutex<
        Option<(
            mpsc::UnboundedReceiver<DiscoveryEvent>,
            mpsc::UnboundedReceiver<ReceiverEvent>,
        )>,
    >,
    /// Offers waiting for the user's answer, by session id.
    offers: Arc<Mutex<HashMap<String, IncomingOffer>>>,
    /// Running sends, by id.
    sends: Arc<Mutex<HashMap<u32, RunningSend>>>,
    /// Stops the event forwarders.
    shutdown: CancellationToken,
}

/// How the app reaches a send that is under way.
struct RunningSend {
    cancel: CancellationToken,
    confirmation: CodeConfirmation,
}

impl std::fmt::Debug for Node {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("Node")
            .field("device", &*lock(&self.device))
            .field("port", &self.port())
            .field("receiving", &self.is_receiving())
            .finish_non_exhaustive()
    }
}

impl Drop for Node {
    fn drop(&mut self) {
        self.shutdown.cancel();
        for send in lock(&self.sends).values() {
            send.cancel.cancel();
        }
    }
}

impl Node {
    /// Starts discovery and the receiver. Must run inside a Tokio runtime.
    ///
    /// The transfer server binds `config.port`, or any free port if that one is taken (for
    /// example by a second copy of the app); hellos advertise whichever port it got.
    pub async fn start(config: NodeConfig) -> Result<Self> {
        let discovery = DiscoveryConfig {
            port: if config.port == 0 {
                DEFAULT_PORT
            } else {
                config.port
            },
            ..DiscoveryConfig::default()
        };
        Self::start_with(config, discovery).await
    }

    /// [`Node::start`] with explicit discovery settings, so tests can keep to loopback.
    pub(crate) async fn start_with(
        mut config: NodeConfig,
        mut discovery: DiscoveryConfig,
    ) -> Result<Self> {
        let identity = Arc::new(load_identity(&mut config.secret)?);
        let device = DeviceInfo::new(&config.device_name, config.device_kind.into());
        let mut receiver_config = ReceiverConfig::new(device.clone(), &config.save_dir);
        receiver_config.protected_dirs = program_dir().into_iter().collect();
        receiver_config.pin = config.pin.filter(|p| !p.is_empty());
        receiver_config.only_from = parse_allowed(config.allowed_senders)?;
        discovery.hidden = config.hidden;
        if config.hidden {
            receiver_config.visible_to = parse_allowed(config.visible_to)?;
        }
        if !config.receiving {
            // The receiver normally creates the folder; check it can be used all the same.
            std::fs::create_dir_all(&receiver_config.save_dir)
                .context("could not create the folder for received files")?;
        }

        let runtime = Handle::current();
        let shutdown = CancellationToken::new();
        let (pipes, discovery_events, receiver_events) = EventPipes::new();
        let receiver = if config.receiving {
            let (receiver, events) =
                bind_receiver(identity.clone(), receiver_config.clone(), config.port).await?;
            pipe(&runtime, events, pipes.receiver.clone(), shutdown.clone());
            Some(receiver)
        } else {
            None
        };
        let service_port = receiver.as_ref().map_or(0, |r| r.local_addr().port());
        let (discovery_instance, events) =
            Discovery::start(&identity, &device, service_port, discovery.clone())
                .context("could not start looking for devices")?;
        pipe(&runtime, events, pipes.discovery.clone(), shutdown.clone());

        Ok(Self {
            identity,
            device: Mutex::new(device),
            runtime,
            discovery: Mutex::new(discovery_instance),
            receiver: Mutex::new(receiver),
            receiver_config: Mutex::new(receiver_config),
            preferred_port: config.port,
            discovery_config: discovery,
            hidden: watch::Sender::new(config.hidden),
            pipes,
            switching: tokio::sync::Mutex::new(()),
            pending_events: Mutex::new(Some((discovery_events, receiver_events))),
            offers: Arc::default(),
            sends: Arc::default(),
            shutdown,
        })
    }

    /// This device's fingerprint as hex.
    pub fn fingerprint(&self) -> String {
        self.identity.fingerprint().to_hex()
    }

    /// The TCP port the receiver listens on, or 0 while receiving is off.
    pub fn port(&self) -> u16 {
        lock(&self.receiver)
            .as_ref()
            .map_or(0, |r| r.local_addr().port())
    }

    /// Applies the settings screen: the name others see, where received files go, and the
    /// PIN senders must know (`None` or empty for no PIN). Takes effect for the next transfer.
    pub fn update_settings(
        &self,
        device_name: &str,
        save_dir: &str,
        pin: Option<String>,
    ) -> Result<()> {
        let device = {
            let mut device = lock(&self.device);
            *device = DeviceInfo::new(device_name, device.device_type);
            device.clone()
        };
        let pin = pin.filter(|p| !p.is_empty());
        self.update_receiver_config(&device, save_dir, pin)
            .context("could not use that folder for received files")?;
        lock(&self.discovery).set_device(&self.identity, &device)?;
        Ok(())
    }

    /// Limits receiving to the devices with these fingerprints, or lifts the limit with `None`.
    pub fn set_allowed_senders(&self, fingerprints: Option<Vec<String>>) -> Result<()> {
        let only_from = parse_allowed(fingerprints)?;
        // Held over both, so that a receiver starting meanwhile cannot miss the change.
        let mut config = lock(&self.receiver_config);
        config.only_from.clone_from(&only_from);
        if let Some(receiver) = lock(&self.receiver).as_ref() {
            receiver.set_only_from(only_from);
        }
        Ok(())
    }

    /// Hides this device or shows it again; see [`crate::api::node::Way2GoNode::set_hidden`].
    ///
    /// If `visible_to` is not valid while hiding, this fails, but the device is hidden all the
    /// same, from everyone: an error must not leave it in view.
    ///
    /// A running scan stops. Sends go on, and so do transfers and questions already on this
    /// device's screen (see [`Receiver::set_visible_to`]).
    pub fn set_hidden(&self, hidden: bool, visible_to: Option<Vec<String>>) -> Result<()> {
        let (visible_to, outcome) = if !hidden {
            (None, Ok(()))
        } else {
            match parse_allowed(visible_to) {
                Ok(list) => (list, Ok(())),
                Err(e) => (Some(HashSet::new()), Err(e)),
            }
        };
        // Held throughout, so that a receiver or discovery starting meanwhile cannot miss the
        // change.
        let mut config = lock(&self.receiver_config);
        config.visible_to.clone_from(&visible_to);
        self.hidden.send_replace(hidden);
        let set_visible_to = || {
            if let Some(receiver) = lock(&self.receiver).as_ref() {
                receiver.set_visible_to(visible_to);
            }
        };
        // In this order, whoever hears the first hello after this also gets an answer.
        if hidden {
            lock(&self.discovery).set_hidden(true);
            set_visible_to();
        } else {
            set_visible_to();
            lock(&self.discovery).set_hidden(false);
        }
        outcome
    }

    /// Sends every event to `emit`. Only the first call has an effect.
    pub fn listen(&self, emit: Emit<NodeEvent>) {
        let Some((mut found, mut incoming)) = lock(&self.pending_events).take() else {
            return;
        };
        let shutdown = self.shutdown.clone();
        let offers = self.offers.clone();
        self.runtime.spawn(async move {
            loop {
                tokio::select! {
                    () = shutdown.cancelled() => return,
                    event = found.recv() => match event {
                        Some(event) => emit(discovery_event(event)),
                        None => return,
                    },
                    event = incoming.recv() => match event {
                        Some(event) => {
                            emit(receiver_event(event, &offers));
                        }
                        None => return,
                    },
                }
            }
        });
    }

    /// Devices discovery currently lists.
    pub fn nearby(&self) -> Vec<NearbyDevice> {
        lock(&self.discovery)
            .peers()
            .iter()
            .map(NearbyDevice::from)
            .collect()
    }

    /// Announces this device now instead of waiting for the next interval. Not while it is hidden.
    pub fn refresh(&self) {
        lock(&self.discovery).announce_now();
    }

    /// One `way2go://` link per local network, for the QR code.
    pub fn pairing_links(&self) -> Vec<PairingLink> {
        let fingerprint = self.identity.fingerprint();
        let port = self.port();
        if port == 0 {
            // Receiving is off: nobody could connect through a link.
            return Vec::new();
        }
        net::lan_ipv4_interfaces()
            .into_iter()
            .map(|iface| PairingLink {
                link: PairingUri {
                    addr: SocketAddrV4::new(iface.ip, port),
                    fingerprint,
                }
                .to_string(),
                interface_name: iface.name,
                ip: iface.ip.to_string(),
            })
            .collect()
    }

    /// Probes every address on this device's local networks (see
    /// [`way2go_core::scan::lan_scan_targets`]): the fallback when the network drops multicast.
    /// Every device returned has proven its fingerprint.
    ///
    /// Finds nothing while this device is hidden: a probe proves this device's own identity to
    /// whoever is at that address.
    pub async fn scan(&self, port: u16) -> Vec<NearbyDevice> {
        let targets = way2go_core::scan::lan_scan_targets(port);
        self.probe_all(targets, way2go_core::scan::MAX_CONCURRENCY)
            .await
    }

    /// Looks up one address the user typed, such as `192.168.1.20` or `192.168.1.20:52020`. Also
    /// works while this device is hidden, and then tells only the device at that address who it is.
    pub async fn lookup(&self, address: &str) -> Result<NearbyDevice> {
        let addr = parse_address(address)?;
        // A UDP hello too, so the device also appears in the discovered list. Discovery leaves it
        // out while this device is hidden.
        lock(&self.discovery).probe(SocketAddr::new(addr.ip(), DEFAULT_PORT));
        let identity = self.identity.clone();
        let hits =
            self.runtime
                .spawn(async move {
                    way2go_core::scan::scan(&identity, vec![addr], PROBE_TIMEOUT, 1).await
                })
                .await
                .unwrap_or_default();
        match hits.into_iter().next() {
            Some(hit) if hit.fingerprint == self.identity.fingerprint() => {
                Err(anyhow!("{addr} is this device"))
            }
            Some(hit) => Ok(nearby_from_hit(hit)),
            None => Err(anyhow!("no Way2Go device answered at {addr}")),
        }
    }

    async fn probe_all(&self, targets: Vec<SocketAddr>, concurrency: usize) -> Vec<NearbyDevice> {
        let identity = self.identity.clone();
        let mut hidden = self.hidden.subscribe();
        let hits = self
            .runtime
            .spawn(async move {
                tokio::select! {
                    // First, so that nothing is sent if this device is hidden already.
                    biased;
                    _ = hidden.wait_for(|hidden| *hidden) => Vec::new(),
                    hits = way2go_core::scan::scan(
                        &identity,
                        targets,
                        PROBE_TIMEOUT,
                        concurrency,
                    ) => hits,
                }
            })
            .await
            .unwrap_or_default();
        let own = self.identity.fingerprint();
        let mut seen = std::collections::HashSet::new();
        hits.into_iter()
            // This device can answer on another of its addresses, such as a virtual adapter.
            .filter(|hit| hit.fingerprint != own)
            // A device with two addresses on the scanned networks is listed once.
            .filter(|hit| seen.insert(hit.fingerprint))
            .map(nearby_from_hit)
            .collect()
    }

    /// Accepts or declines a waiting offer, or declines a sender whose user is still comparing
    /// codes. Returns `false` if it is no longer waiting.
    pub fn respond_to_offer(&self, session: &str, accept: bool, trusted: bool) -> bool {
        let Some(offer) = lock(&self.offers).remove(session) else {
            return !accept
                && lock(&self.receiver)
                    .as_ref()
                    .is_some_and(|r| r.decline(session));
        };
        if accept && trusted {
            offer.accept_trusted();
        } else if accept {
            offer.accept();
        } else {
            offer.decline();
        }
        true
    }

    /// Cancels an incoming transfer and deletes its partial files.
    pub fn cancel_incoming(&self, session: &str) -> bool {
        if self.respond_to_offer(session, false, false) {
            return true;
        }
        lock(&self.receiver)
            .as_ref()
            .is_some_and(|r| r.cancel(session))
    }

    /// Starts sending `paths` (files or folders) to `target`. `id` is the caller's name for
    /// this send, for [`Node::cancel_send`]. Progress goes to `emit`, ending with `Done`,
    /// `Cancelled` or `Failed`.
    pub fn send(
        &self,
        id: u32,
        target: &SendTarget,
        paths: Vec<String>,
        pin: Option<String>,
        emit: Emit<SendUpdate>,
    ) -> Result<()> {
        self.start_send(id, target, Content::Files(paths), pin, emit)
    }

    /// Starts sending `text` to `target`, otherwise like [`Node::send`]. Control characters are
    /// left out: other apps leave some in what they share, and receivers refuse them.
    pub fn send_text(
        &self,
        id: u32,
        target: &SendTarget,
        text: &str,
        pin: Option<String>,
        emit: Emit<SendUpdate>,
    ) -> Result<()> {
        let text = OfferText::try_from(plain_text::without_controls(text))?;
        self.start_send(id, target, Content::Text(text), pin, emit)
    }

    fn start_send(
        &self,
        id: u32,
        target: &SendTarget,
        content: Content,
        pin: Option<String>,
        emit: Emit<SendUpdate>,
    ) -> Result<()> {
        let ip: Ipv4Addr = target
            .ip
            .parse()
            .with_context(|| format!("not an IPv4 address: {}", target.ip))?;
        let addr = SocketAddr::from((ip, target.port));
        let listed = target
            .fingerprint
            .as_deref()
            .map(Fingerprint::from_hex)
            .transpose()?;
        if listed == Some(self.identity.fingerprint()) {
            emit(failed(SendFailure::OwnDevice, "that is this device"));
            return Ok(());
        }
        let cancel = CancellationToken::new();
        let confirmation = CodeConfirmation::new();
        let recipient = match listed {
            Some(fingerprint) if target.verified => Recipient::Verified(fingerprint),
            listed => Recipient::Unverified {
                listed,
                confirmation: confirmation.clone(),
            },
        };
        {
            let mut sends = lock(&self.sends);
            if sends.contains_key(&id) {
                return Err(anyhow!("send {id} is already running"));
            }
            sends.insert(
                id,
                RunningSend {
                    cancel: cancel.clone(),
                    confirmation,
                },
            );
        }

        let identity = self.identity.clone();
        let mut options = SendOptions::new(lock(&self.device).clone());
        options.pin = pin.filter(|p| !p.is_empty());
        let sends = self.sends.clone();
        self.runtime.spawn(async move {
            let outcome =
                run_send(identity, addr, recipient, content, options, &emit, cancel).await;
            lock(&sends).remove(&id);
            emit(outcome);
        });
        Ok(())
    }

    /// Records that the user compared the codes of a send and they match. Returns `false` if it
    /// already ended.
    pub fn confirm_send(&self, id: u32) -> bool {
        match lock(&self.sends).get(&id) {
            Some(send) => {
                send.confirmation.confirm();
                true
            }
            None => false,
        }
    }

    /// Cancels a running send. Returns `false` if it already ended.
    pub fn cancel_send(&self, id: u32) -> bool {
        match lock(&self.sends).get(&id) {
            Some(send) => {
                send.cancel.cancel();
                true
            }
            None => false,
        }
    }
}

// Receiving on and off. Kept apart from the transfer code above: turning receiving off drops
// the transfer server and restarts discovery with port 0, which means "looking, not
// receiving", so other devices stop listing this one while it can still find and send to them.
impl Node {
    /// Whether this device is accepting connections and announcing itself.
    pub fn is_receiving(&self) -> bool {
        lock(&self.receiver).is_some()
    }

    /// Turns receiving on or off.
    ///
    /// Off: offers waiting for an answer are declined, the transfer server stops (no new
    /// connections, no answers to scans or typed-address lookups), and discovery announces
    /// this device as not receiving. Sending and finding other devices keep working.
    ///
    /// On: the transfer server starts again with the current settings, on the usual port if it
    /// is free, and discovery announces it.
    pub async fn set_receiving(&self, on: bool) -> Result<()> {
        let _switching = self.switching.lock().await;
        if on == self.is_receiving() {
            return Ok(());
        }
        let bound = if on {
            let mut config = lock(&self.receiver_config).clone();
            // Nobody gets an answer until the settings below are in force: this device may be
            // hidden while the server starts.
            config.visible_to = Some(HashSet::new());
            Some(bind_receiver(self.identity.clone(), config, self.preferred_port).await?)
        } else {
            // Nobody can accept these any more; tell their senders now instead of letting
            // them wait for the timeout.
            let waiting: Vec<IncomingOffer> =
                lock(&self.offers).drain().map(|(_, offer)| offer).collect();
            for offer in waiting {
                offer.decline();
            }
            None
        };
        let service_port = bound.as_ref().map_or(0, |(r, _)| r.local_addr().port());
        let device = lock(&self.device).clone();
        // Held until both are swapped, so that neither misses a change of these settings.
        let config = lock(&self.receiver_config);
        let (discovery, discovery_events) = Discovery::start(
            &self.identity,
            &device,
            service_port,
            DiscoveryConfig {
                hidden: *self.hidden.borrow(),
                ..self.discovery_config.clone()
            },
        )
        .context("could not start looking for devices")?;

        // The new discovery starts with an empty list and hears everyone again within a
        // second (they answer its first announcement). Report the old list as lost first, so
        // a device that went away meanwhile does not stay listed forever.
        let old = std::mem::replace(&mut *lock(&self.discovery), discovery);
        let lost = old.peers();
        drop(old);
        for peer in lost {
            let _ = self
                .pipes
                .discovery
                .send(DiscoveryEvent::Lost(peer.fingerprint));
        }
        pipe(
            &self.runtime,
            discovery_events,
            self.pipes.discovery.clone(),
            self.shutdown.clone(),
        );

        let receiver = bound.map(|(receiver, events)| {
            pipe(
                &self.runtime,
                events,
                self.pipes.receiver.clone(),
                self.shutdown.clone(),
            );
            receiver
        });
        // Dropping the old receiver stops its server and every connection it was serving.
        if let Some(receiver) = &receiver {
            // The lists may have changed since the settings were copied.
            receiver.set_only_from(config.only_from.clone());
            receiver.set_visible_to(config.visible_to.clone());
        }
        let old = std::mem::replace(&mut *lock(&self.receiver), receiver);
        drop(config);
        drop(old);
        Ok(())
    }

    /// Records new receiver settings, and applies them to the running receiver if there is
    /// one. Fails, changing nothing, if the folder cannot be created.
    fn update_receiver_config(
        &self,
        device: &DeviceInfo,
        save_dir: &str,
        pin: Option<String>,
    ) -> Result<()> {
        if let Some(receiver) = lock(&self.receiver).as_ref() {
            receiver.update(device.clone(), save_dir, pin.clone())?;
        } else {
            std::fs::create_dir_all(save_dir)?;
        }
        let mut config = lock(&self.receiver_config);
        config.device = device.clone();
        config.save_dir = PathBuf::from(save_dir);
        config.pin = pin;
        Ok(())
    }
}

/// The single event channels behind [`Node::listen`]; each discovery and receiver instance is
/// piped into them by [`pipe`].
struct EventPipes {
    discovery: mpsc::UnboundedSender<DiscoveryEvent>,
    receiver: mpsc::UnboundedSender<ReceiverEvent>,
}

impl EventPipes {
    fn new() -> (
        Self,
        mpsc::UnboundedReceiver<DiscoveryEvent>,
        mpsc::UnboundedReceiver<ReceiverEvent>,
    ) {
        let (discovery, discovery_rx) = mpsc::unbounded_channel();
        let (receiver, receiver_rx) = mpsc::unbounded_channel();
        (
            Self {
                discovery,
                receiver,
            },
            discovery_rx,
            receiver_rx,
        )
    }
}

/// Forwards one instance's events into the node's channel until the instance stops (its
/// sender is dropped) or the node shuts down.
fn pipe<T: Send + 'static>(
    runtime: &Handle,
    mut from: mpsc::UnboundedReceiver<T>,
    to: mpsc::UnboundedSender<T>,
    shutdown: CancellationToken,
) {
    runtime.spawn(async move {
        loop {
            tokio::select! {
                () = shutdown.cancelled() => return,
                event = from.recv() => match event {
                    Some(event) => {
                        if to.send(event).is_err() {
                            return;
                        }
                    }
                    None => return,
                },
            }
        }
    });
}

/// Starts the transfer server on `port`, or on any free port if that one is taken (for
/// example by a second copy of the app, or briefly after receiving was turned off).
async fn bind_receiver(
    identity: Arc<Identity>,
    config: ReceiverConfig,
    port: u16,
) -> Result<(Receiver, mpsc::UnboundedReceiver<ReceiverEvent>)> {
    let bind = |port: u16| {
        Receiver::bind(
            identity.clone(),
            config.clone(),
            SocketAddr::from((Ipv4Addr::UNSPECIFIED, port)),
        )
    };
    match bind(port).await {
        Ok(bound) => Ok(bound),
        Err(_) if port != 0 => bind(0).await.context("could not start receiving"),
        Err(e) => Err(e).context("could not start receiving"),
    }
}

/// What a send carries.
enum Content {
    /// Files and folders, by path.
    Files(Vec<String>),
    /// Text the user wrote, pasted or shared.
    Text(OfferText),
}

async fn run_send(
    identity: Arc<Identity>,
    addr: SocketAddr,
    recipient: Recipient,
    content: Content,
    options: SendOptions,
    emit: &Emit<SendUpdate>,
    cancel: CancellationToken,
) -> SendUpdate {
    let files = match content {
        Content::Files(paths) => match prepare_files(paths, emit).await {
            Ok(files) => files,
            Err(outcome) => return outcome,
        },
        Content::Text(text) => {
            let (events, forwarded) = forward_events(emit);
            let sent = send_text(identity, addr, recipient, text, options, events, cancel).await;
            let _ = forwarded.await;
            return outcome(sent);
        }
    };
    let (events, forwarded) = forward_events(emit);
    let sent = send_files(identity, addr, recipient, files, options, events, cancel).await;
    // Deliver every progress event before the final one.
    let _ = forwarded.await;
    outcome(sent)
}

/// Sends every event of one send to the app until the sender is done.
fn forward_events(emit: &Emit<SendUpdate>) -> (mpsc::UnboundedSender<SendEvent>, JoinHandle<()>) {
    let (tx, mut rx) = mpsc::unbounded_channel();
    let emit = emit.clone();
    let forwarded = tokio::spawn(async move {
        while let Some(event) = rx.recv().await {
            emit(send_update(event));
        }
    });
    (tx, forwarded)
}

/// How a send ended, for the app.
fn outcome<T>(sent: way2go_core::Result<T>) -> SendUpdate {
    match sent {
        Ok(_) => SendUpdate::Done,
        Err(CoreError::Cancelled) => SendUpdate::Cancelled,
        Err(e) => failure(&e),
    }
}

/// Reads what to send and tells the app, or says why that did not work.
async fn prepare_files(
    paths: Vec<String>,
    emit: &Emit<SendUpdate>,
) -> std::result::Result<Vec<OutgoingFile>, SendUpdate> {
    let paths: Vec<PathBuf> = paths.into_iter().map(PathBuf::from).collect();
    let files = match tokio::task::spawn_blocking(move || collect_files(&paths)).await {
        Ok(Ok(files)) if !files.is_empty() => files,
        Ok(Ok(_)) => return Err(failed(SendFailure::FileError, "nothing to send")),
        Ok(Err(e)) => return Err(failure(&e)),
        Err(e) => return Err(failed(SendFailure::Other, e)),
    };
    emit(SendUpdate::Prepared {
        files: files
            .iter()
            .enumerate()
            .map(|(i, f)| TransferFile {
                id: (i + 1).to_string(),
                name: f.name.clone(),
                folder: f.folder.clone(),
                size: f.size,
                risk: FileRisk::of(&f.name),
            })
            .collect(),
        total_size: files.iter().map(|f| f.size).sum(),
    });
    Ok(files)
}

/// Converts a core send event for the app.
fn send_update(event: SendEvent) -> SendUpdate {
    match event {
        SendEvent::Reconnecting { file_id, attempt } => {
            SendUpdate::Reconnecting { file_id, attempt }
        }
        SendEvent::ConfirmCode(peer) => SendUpdate::ConfirmCode {
            fingerprint: peer.peer_fingerprint.to_hex(),
            verification_code: peer.verification_code,
        },
        SendEvent::Connected(peer) => SendUpdate::Connected {
            fingerprint: peer.peer_fingerprint.to_hex(),
            verification_code: peer.verification_code,
        },
        SendEvent::Accepted { .. } => SendUpdate::Accepted,
        SendEvent::Progress {
            file_id,
            sent,
            size,
        } => SendUpdate::Progress {
            file_id,
            sent,
            size,
        },
        SendEvent::FileSent {
            file_id,
            already_there,
        } => SendUpdate::FileSent {
            file_id,
            already_there,
        },
    }
}

fn nearby_from_hit(hit: way2go_core::scan::ScanHit) -> NearbyDevice {
    NearbyDevice {
        fingerprint: hit.fingerprint.to_hex(),
        name: hit.info.device.name,
        kind: hit.info.device.device_type.into(),
        ip: hit.addr.ip().to_string(),
        port: hit.addr.port(),
    }
}

pub(crate) fn failed(reason: SendFailure, message: impl std::fmt::Display) -> SendUpdate {
    SendUpdate::Failed {
        reason,
        message: message.to_string(),
    }
}

/// Sorts a core error into something the app can explain.
fn failure(e: &CoreError) -> SendUpdate {
    let reason = match e {
        CoreError::Declined => SendFailure::Declined,
        CoreError::Busy => SendFailure::Busy,
        CoreError::PinRequired => SendFailure::PinRequired,
        CoreError::RateLimited => SendFailure::RateLimited,
        CoreError::FingerprintMismatch | CoreError::BadSignature => SendFailure::WrongDevice,
        CoreError::UnsupportedSuite(_) | CoreError::NotPostQuantum => SendFailure::Incompatible,
        CoreError::PeerOutdated => SendFailure::Outdated,
        CoreError::CannotVerify => SendFailure::CannotVerify,
        CoreError::TextNotSupported => SendFailure::TextNotSupported,
        CoreError::InsufficientStorage => SendFailure::NoSpace,
        CoreError::Timeout | CoreError::Tls(_) | CoreError::Http(_) => SendFailure::Unreachable,
        CoreError::Io(io) if is_network_error(io) => SendFailure::Unreachable,
        CoreError::Io(_) | CoreError::InvalidPath(_) => SendFailure::FileError,
        _ => SendFailure::Other,
    };
    failed(reason, e)
}

fn is_network_error(e: &std::io::Error) -> bool {
    use std::io::ErrorKind as K;
    matches!(
        e.kind(),
        K::ConnectionRefused
            | K::ConnectionReset
            | K::ConnectionAborted
            | K::NotConnected
            | K::BrokenPipe
            | K::TimedOut
            | K::HostUnreachable
            | K::NetworkUnreachable
            | K::NetworkDown
            | K::AddrNotAvailable
            | K::UnexpectedEof
    )
}

fn discovery_event(event: DiscoveryEvent) -> NodeEvent {
    match event {
        DiscoveryEvent::Found(peer) => NodeEvent::DeviceFound {
            device: NearbyDevice::from(&peer),
        },
        DiscoveryEvent::Lost(fingerprint) => NodeEvent::DeviceLost {
            fingerprint: fingerprint.to_hex(),
        },
        DiscoveryEvent::Incompatible {
            addr,
            name,
            version,
        } => NodeEvent::DeviceIncompatible {
            ip: addr.to_string(),
            name,
            version,
        },
    }
}

/// Converts a receiver event; offers are parked in `offers` until the user answers.
fn receiver_event(
    event: ReceiverEvent,
    offers: &Mutex<HashMap<String, IncomingOffer>>,
) -> NodeEvent {
    match event {
        ReceiverEvent::Verifying {
            session,
            peer,
            verification_code,
            sender,
        } => NodeEvent::IncomingVerifying {
            session,
            fingerprint: peer.to_hex(),
            sender_name: sender.name,
            sender_kind: sender.device_type.into(),
            verification_code,
        },
        ReceiverEvent::Offer(offer) => {
            let converted = NodeEvent::IncomingOffer {
                session: offer.session.clone(),
                fingerprint: offer.peer.to_hex(),
                sender_name: offer.sender.name.clone(),
                sender_kind: offer.sender.device_type.into(),
                verification_code: offer.verification_code.clone(),
                files: offer.files.iter().map(TransferFile::from).collect(),
                total_size: offer.total_size(),
                enough_space: offer.enough_space,
                ample_space: offer.ample_space,
                // At most 64 Ki characters, so it always fits.
                text_chars: offer
                    .text_chars
                    .map(|n| u32::try_from(n).unwrap_or(u32::MAX)),
            };
            lock(offers).insert(offer.session.clone(), offer);
            converted
        }
        ReceiverEvent::TextReceived { session, text } => NodeEvent::IncomingText {
            session,
            text: received_text(text.as_str()),
        },
        ReceiverEvent::Progress {
            session,
            file_id,
            received,
            size,
        } => NodeEvent::IncomingProgress {
            session,
            file_id,
            received,
            size,
        },
        ReceiverEvent::FileReceived {
            session,
            file_id,
            path,
            already_there,
        } => NodeEvent::FileReceived {
            session,
            file_id,
            path: path.display().to_string(),
            already_there,
        },
        ReceiverEvent::FileFailed {
            session,
            file_id,
            error,
        } => NodeEvent::FileFailed {
            session,
            file_id,
            error,
        },
        ReceiverEvent::Finished { session } => {
            lock(offers).remove(&session);
            NodeEvent::IncomingFinished { session }
        }
        ReceiverEvent::Cancelled { session, by_peer } => {
            // An offer the sender withdrew before the user answered.
            lock(offers).remove(&session);
            NodeEvent::IncomingCancelled { session, by_peer }
        }
        ReceiverEvent::Interrupted { session, file_id } => {
            NodeEvent::IncomingInterrupted { session, file_id }
        }
        ReceiverEvent::Resumed { session, file_id } => {
            NodeEvent::IncomingResumed { session, file_id }
        }
    }
}

/// Makes received text ready to show. Links are looked for in what the user will see, so the text
/// on screen and the link always say the same.
fn received_text(text: &str) -> ReceivedText {
    let shown = plain_text::readable(text);
    let link = WebLink::parse(&shown.text).map(|link| TextLink {
        address: link.address().to_owned(),
        host: link.host().to_owned(),
    });
    ReceivedText {
        hidden: u32::try_from(shown.hidden).unwrap_or(u32::MAX),
        link,
        text: shown.text,
    }
}

/// The folder this program runs from, which received files must stay out of: Windows loads
/// libraries from there.
fn program_dir() -> Option<PathBuf> {
    Some(std::env::current_exe().ok()?.parent()?.to_path_buf())
}

/// Loads the identity from its stored bytes and wipes them, whether or not they were valid.
fn load_identity(secret: &mut Vec<u8>) -> Result<Identity> {
    let secret = Zeroizing::new(std::mem::take(secret));
    Identity::from_secret_bytes(&secret).context("stored identity is damaged")
}

/// Reads the fingerprints of the only devices that may send, if there is such a list. One bad
/// entry refuses the whole list: a shorter one would turn a device away without a reason.
fn parse_allowed(fingerprints: Option<Vec<String>>) -> Result<Option<HashSet<Fingerprint>>> {
    fingerprints
        .map(|list| {
            list.iter()
                .map(|hex| Ok(Fingerprint::from_hex(hex)?))
                .collect()
        })
        .transpose()
}

/// Parses `192.168.1.20`, `192.168.1.20:52020` or a `way2go://` link.
pub fn parse_address(text: &str) -> Result<SocketAddr> {
    let text = text.trim();
    if let Ok(link) = text.parse::<PairingUri>() {
        return Ok(link.socket_addr());
    }
    if let Ok(addr) = text.parse::<SocketAddrV4>() {
        return Ok(SocketAddr::V4(addr));
    }
    if let Ok(ip) = text.parse::<Ipv4Addr>() {
        return Ok(SocketAddr::from((ip, DEFAULT_PORT)));
    }
    Err(anyhow!(
        "enter an IPv4 address such as 192.168.1.20, or 192.168.1.20:52020"
    ))
}

/// Locks a mutex, carrying on if another thread panicked while holding it.
fn lock<T>(m: &Mutex<T>) -> std::sync::MutexGuard<'_, T> {
    m.lock().unwrap_or_else(PoisonError::into_inner)
}

#[cfg(test)]
mod tests {
    use std::time::Duration;

    use tokio::sync::mpsc::{UnboundedReceiver, unbounded_channel};
    use tokio::time::timeout;

    use super::*;
    use crate::api::types::DeviceKind;

    const WAIT: Duration = Duration::from_secs(20);

    async fn node(name: &str, save_dir: &std::path::Path) -> (Node, UnboundedReceiver<NodeEvent>) {
        let identity = Identity::generate().unwrap();
        let config = NodeConfig {
            secret: identity.to_secret_bytes().unwrap().to_vec(),
            device_name: name.into(),
            device_kind: DeviceKind::Desktop,
            save_dir: save_dir.display().to_string(),
            port: 0,
            pin: None,
            allowed_senders: None,
            receiving: true,
            hidden: false,
            visible_to: None,
        };
        // Loopback only: no multicast, so parallel tests cannot see each other.
        let discovery = DiscoveryConfig {
            port: 0,
            interfaces: Some(vec![]),
            ..DiscoveryConfig::default()
        };
        let node = Node::start_with(config, discovery).await.unwrap();
        let (tx, rx) = unbounded_channel();
        node.listen(Arc::new(move |e| {
            let _ = tx.send(e);
        }));
        (node, rx)
    }

    fn target(node: &Node, fingerprint: Option<String>) -> SendTarget {
        SendTarget {
            ip: "127.0.0.1".into(),
            port: node.port(),
            verified: fingerprint.is_some(),
            fingerprint,
        }
    }

    fn send(
        from: &Node,
        to: SendTarget,
        paths: Vec<String>,
    ) -> (u32, UnboundedReceiver<SendUpdate>) {
        static NEXT: std::sync::atomic::AtomicU32 = std::sync::atomic::AtomicU32::new(1);
        let id = NEXT.fetch_add(1, std::sync::atomic::Ordering::Relaxed);
        let (tx, rx) = unbounded_channel();
        from.send(
            id,
            &to,
            paths,
            None,
            Arc::new(move |u| {
                let _ = tx.send(u);
            }),
        )
        .unwrap();
        (id, rx)
    }

    /// Collects updates up to and including the final one.
    async fn finish(updates: &mut UnboundedReceiver<SendUpdate>) -> Vec<SendUpdate> {
        timeout(WAIT, async {
            let mut all = Vec::new();
            while let Some(u) = updates.recv().await {
                let last = matches!(
                    u,
                    SendUpdate::Done | SendUpdate::Cancelled | SendUpdate::Failed { .. }
                );
                all.push(u);
                if last {
                    break;
                }
            }
            all
        })
        .await
        .expect("send did not finish")
    }

    async fn next_offer(events: &mut UnboundedReceiver<NodeEvent>) -> NodeEvent {
        timeout(WAIT, async {
            loop {
                let event = events.recv().await.expect("events ended");
                if matches!(event, NodeEvent::IncomingOffer { .. }) {
                    return event;
                }
            }
        })
        .await
        .expect("no offer arrived")
    }

    async fn wait_for(
        events: &mut UnboundedReceiver<NodeEvent>,
        wanted: impl Fn(&NodeEvent) -> bool,
    ) -> NodeEvent {
        timeout(WAIT, async {
            loop {
                let event = events.recv().await.expect("events ended");
                if wanted(&event) {
                    return event;
                }
            }
        })
        .await
        .expect("event did not arrive")
    }

    fn session_of(offer: &NodeEvent) -> String {
        match offer {
            NodeEvent::IncomingOffer { session, .. } => session.clone(),
            _ => unreachable!(),
        }
    }

    #[tokio::test(flavor = "multi_thread")]
    async fn accepted_send_delivers_files_and_reports_progress() {
        let out = tempfile::tempdir().unwrap();
        let inbox = tempfile::tempdir().unwrap();
        std::fs::create_dir_all(out.path().join("Trip")).unwrap();
        std::fs::write(out.path().join("note.txt"), b"hello").unwrap();
        std::fs::write(out.path().join("Trip/photo.bin"), vec![7u8; 3 << 20]).unwrap();

        let (sender, _) = node("Sender", out.path()).await;
        let (receiver, mut events) = node("Receiver", inbox.path()).await;
        let (_, mut updates) = send(
            &sender,
            target(&receiver, Some(receiver.fingerprint())),
            vec![
                out.path().join("note.txt").display().to_string(),
                out.path().join("Trip").display().to_string(),
            ],
        );

        let offer = next_offer(&mut events).await;
        let NodeEvent::IncomingOffer {
            ref sender_name,
            ref files,
            total_size,
            ref verification_code,
            ref fingerprint,
            ..
        } = offer
        else {
            unreachable!()
        };
        assert_eq!(sender_name, "Sender");
        assert_eq!(fingerprint, &sender.fingerprint());
        assert_eq!(total_size, 5 + (3 << 20));
        assert_eq!(files.len(), 2);
        assert_eq!(files[1].folder.as_deref(), Some("Trip/"));
        assert!(receiver.respond_to_offer(&session_of(&offer), true, false));

        let all = finish(&mut updates).await;
        assert!(
            matches!(all.first(), Some(SendUpdate::Prepared { files, .. }) if files.len() == 2)
        );
        let code = all.iter().find_map(|u| match u {
            SendUpdate::Connected {
                verification_code, ..
            } => Some(verification_code.clone()),
            _ => None,
        });
        assert_eq!(code.as_ref(), Some(verification_code));
        assert!(all.contains(&SendUpdate::Accepted));
        assert!(all.iter().any(|u| matches!(u, SendUpdate::Progress { .. })));
        assert_eq!(all.last(), Some(&SendUpdate::Done));

        wait_for(&mut events, |e| {
            matches!(e, NodeEvent::IncomingFinished { .. })
        })
        .await;
        assert_eq!(
            std::fs::read(inbox.path().join("note.txt")).unwrap(),
            b"hello"
        );
        assert_eq!(
            std::fs::read(inbox.path().join("Trip/photo.bin"))
                .unwrap()
                .len(),
            3 << 20
        );
    }

    #[tokio::test(flavor = "multi_thread")]
    async fn sends_to_several_devices_do_not_wait_for_each_other() {
        let out = tempfile::tempdir().unwrap();
        let photo = vec![7u8; 3 << 20];
        std::fs::write(out.path().join("photo.bin"), &photo).unwrap();
        let paths = || vec![out.path().join("photo.bin").display().to_string()];
        let inboxes: [_; 3] = std::array::from_fn(|_| tempfile::tempdir().unwrap());
        let (sender, _) = node("Sender", out.path()).await;
        let (quick, mut quick_events) = node("Quick", inboxes[0].path()).await;
        let (strict, mut strict_events) = node("Strict", inboxes[1].path()).await;
        let (slow, mut slow_events) = node("Slow", inboxes[2].path()).await;

        // All three have been asked before anyone answers.
        let trusted = |to: &Node| target(to, Some(to.fingerprint()));
        let (_, mut to_slow) = send(&sender, trusted(&slow), paths());
        let (_, mut to_strict) = send(&sender, trusted(&strict), paths());
        let (_, mut to_quick) = send(&sender, trusted(&quick), paths());
        let slow_offer = next_offer(&mut slow_events).await;
        let strict_offer = next_offer(&mut strict_events).await;
        let quick_offer = next_offer(&mut quick_events).await;

        // One that declines, and one that lets the others wait, change nothing for the third.
        assert!(strict.respond_to_offer(&session_of(&strict_offer), false, false));
        assert!(quick.respond_to_offer(&session_of(&quick_offer), true, false));
        assert_eq!(finish(&mut to_quick).await.last(), Some(&SendUpdate::Done));
        assert!(matches!(
            finish(&mut to_strict).await.last(),
            Some(SendUpdate::Failed {
                reason: SendFailure::Declined,
                ..
            })
        ));
        assert!(slow.respond_to_offer(&session_of(&slow_offer), true, false));
        assert_eq!(finish(&mut to_slow).await.last(), Some(&SendUpdate::Done));

        for (events, inbox) in [
            (&mut quick_events, &inboxes[0]),
            (&mut slow_events, &inboxes[2]),
        ] {
            wait_for(events, |e| matches!(e, NodeEvent::IncomingFinished { .. })).await;
            assert_eq!(
                std::fs::read(inbox.path().join("photo.bin")).unwrap(),
                photo
            );
        }
        assert!(!inboxes[1].path().join("photo.bin").exists());
    }

    #[tokio::test(flavor = "multi_thread")]
    async fn declined_send_says_so() {
        let dir = tempfile::tempdir().unwrap();
        std::fs::write(dir.path().join("a.txt"), b"a").unwrap();
        let (sender, _) = node("Sender", dir.path()).await;
        let (receiver, mut events) = node("Receiver", &dir.path().join("in")).await;
        let (_, mut updates) = send(
            &sender,
            target(&receiver, Some(receiver.fingerprint())),
            vec![dir.path().join("a.txt").display().to_string()],
        );
        let offer = next_offer(&mut events).await;
        assert!(receiver.respond_to_offer(&session_of(&offer), false, false));
        // A second answer finds nothing waiting.
        assert!(!receiver.respond_to_offer(&session_of(&offer), true, false));
        let all = finish(&mut updates).await;
        assert!(matches!(
            all.last(),
            Some(SendUpdate::Failed {
                reason: SendFailure::Declined,
                ..
            })
        ));
    }

    /// A device discovery listed but the user has not checked: the offer waits for them.
    #[tokio::test(flavor = "multi_thread")]
    async fn unverified_send_waits_until_the_user_confirms_the_code() {
        let dir = tempfile::tempdir().unwrap();
        std::fs::write(dir.path().join("a.txt"), b"a").unwrap();
        let (sender, _) = node("Sender", dir.path()).await;
        let (receiver, mut events) = node("Receiver", &dir.path().join("in")).await;
        let discovered = || SendTarget {
            verified: false,
            ..target(&receiver, Some(receiver.fingerprint()))
        };
        let paths = || vec![dir.path().join("a.txt").display().to_string()];

        let (id, mut updates) = send(&sender, discovered(), paths());
        let NodeEvent::IncomingVerifying {
            session,
            verification_code: shown,
            ..
        } = events.recv().await.unwrap()
        else {
            panic!("expected the code comparison first")
        };
        let code = timeout(WAIT, async {
            loop {
                if let SendUpdate::ConfirmCode {
                    verification_code, ..
                } = updates.recv().await.unwrap()
                {
                    return verification_code;
                }
            }
        })
        .await
        .unwrap();
        assert_eq!(code, shown);
        assert!(events.try_recv().is_err(), "the offer did not wait");
        // Too early to accept.
        assert!(!receiver.respond_to_offer(&session, true, false));

        assert!(sender.confirm_send(id));
        let offer = next_offer(&mut events).await;
        assert_eq!(session_of(&offer), session);
        assert!(receiver.respond_to_offer(&session, true, false));
        assert_eq!(finish(&mut updates).await.last(), Some(&SendUpdate::Done));
        assert!(!sender.confirm_send(id), "confirmed a send that ended");
        wait_for(&mut events, |e| {
            matches!(e, NodeEvent::IncomingFinished { .. })
        })
        .await;

        // The receiver's user can turn it down at that step already.
        let (id, mut updates) = send(&sender, discovered(), paths());
        let NodeEvent::IncomingVerifying { session, .. } = events.recv().await.unwrap() else {
            panic!("expected the code comparison first")
        };
        assert!(receiver.respond_to_offer(&session, false, false));
        sender.confirm_send(id);
        assert!(matches!(
            finish(&mut updates).await.last(),
            Some(SendUpdate::Failed {
                reason: SendFailure::Declined,
                ..
            })
        ));
        assert!(events.try_recv().is_err());
    }

    #[tokio::test(flavor = "multi_thread")]
    async fn only_allowed_senders_reach_the_user() {
        let dir = tempfile::tempdir().unwrap();
        std::fs::write(dir.path().join("a.txt"), b"a").unwrap();
        let (sender, _) = node("Sender", dir.path()).await;
        let (receiver, mut events) = node("Receiver", &dir.path().join("in")).await;
        let start = || {
            let paths = vec![dir.path().join("a.txt").display().to_string()];
            let to = target(&receiver, Some(receiver.fingerprint()));
            send(&sender, to, paths).1
        };

        receiver.set_allowed_senders(Some(vec![])).unwrap();
        // The limit outlives turning receiving off and on.
        receiver.set_receiving(false).await.unwrap();
        receiver.set_receiving(true).await.unwrap();
        assert!(matches!(
            finish(&mut start()).await.last(),
            Some(SendUpdate::Failed {
                reason: SendFailure::Declined,
                ..
            })
        ));
        assert!(events.try_recv().is_err(), "the user was asked");

        assert!(
            receiver
                .set_allowed_senders(Some(vec!["not hex".into()]))
                .is_err()
        );
        receiver
            .set_allowed_senders(Some(vec![sender.fingerprint()]))
            .unwrap();
        let mut updates = start();
        let offer = next_offer(&mut events).await;
        assert!(receiver.respond_to_offer(&session_of(&offer), true, false));
        assert_eq!(finish(&mut updates).await.last(), Some(&SendUpdate::Done));
    }

    #[tokio::test(flavor = "multi_thread")]
    async fn sending_to_the_wrong_device_is_refused() {
        let dir = tempfile::tempdir().unwrap();
        std::fs::write(dir.path().join("a.txt"), b"a").unwrap();
        let (sender, _) = node("Sender", dir.path()).await;
        let (receiver, _) = node("Receiver", &dir.path().join("in")).await;
        // Expect some other device's fingerprint at the receiver's address.
        let someone_else = Identity::generate().unwrap().fingerprint().to_hex();
        let (_, mut updates) = send(
            &sender,
            target(&receiver, Some(someone_else)),
            vec![dir.path().join("a.txt").display().to_string()],
        );
        let all = finish(&mut updates).await;
        assert!(matches!(
            all.last(),
            Some(SendUpdate::Failed {
                reason: SendFailure::WrongDevice,
                ..
            })
        ));
    }

    #[tokio::test(flavor = "multi_thread")]
    async fn cancelling_while_waiting_withdraws_the_offer() {
        let dir = tempfile::tempdir().unwrap();
        std::fs::write(dir.path().join("a.txt"), b"a").unwrap();
        let (sender, _) = node("Sender", dir.path()).await;
        let (receiver, mut events) = node("Receiver", &dir.path().join("in")).await;
        let (id, mut updates) = send(
            &sender,
            target(&receiver, Some(receiver.fingerprint())),
            vec![dir.path().join("a.txt").display().to_string()],
        );
        let offer = next_offer(&mut events).await;
        assert!(sender.cancel_send(id));
        let all = finish(&mut updates).await;
        assert_eq!(all.last(), Some(&SendUpdate::Cancelled));
        assert!(!sender.cancel_send(id));

        let session = session_of(&offer);
        wait_for(&mut events, |e| {
            matches!(e, NodeEvent::IncomingCancelled { session: s, by_peer: true } if *s == session)
        })
        .await;
        assert!(!receiver.respond_to_offer(&session, true, false));
    }

    #[tokio::test(flavor = "multi_thread")]
    async fn missing_files_fail_before_connecting() {
        let dir = tempfile::tempdir().unwrap();
        let (sender, _) = node("Sender", dir.path()).await;
        let (_, mut updates) = send(
            &sender,
            SendTarget {
                ip: "127.0.0.1".into(),
                port: 9,
                fingerprint: None,
                verified: false,
            },
            vec![dir.path().join("nope.txt").display().to_string()],
        );
        let all = finish(&mut updates).await;
        assert!(matches!(
            all.as_slice(),
            [SendUpdate::Failed {
                reason: SendFailure::FileError,
                ..
            }]
        ));
    }

    #[tokio::test(flavor = "multi_thread")]
    async fn typed_address_lookup_proves_the_device() {
        let dir = tempfile::tempdir().unwrap();
        let (me, _) = node("Me", dir.path()).await;
        let (other, _) = node("Other", &dir.path().join("in")).await;
        let found = me
            .lookup(&format!("127.0.0.1:{}", other.port()))
            .await
            .unwrap();
        assert_eq!(found.fingerprint, other.fingerprint());
        assert_eq!(found.name, "Other");
        assert_eq!(found.kind, DeviceKind::Desktop);
        assert!(me.lookup("127.0.0.1:9").await.is_err());
        assert!(me.lookup("not an address").await.is_err());
    }

    #[tokio::test(flavor = "multi_thread")]
    async fn this_device_is_never_a_target() {
        let dir = tempfile::tempdir().unwrap();
        let (me, _) = node("Me", dir.path()).await;
        let err = me
            .lookup(&format!("127.0.0.1:{}", me.port()))
            .await
            .unwrap_err();
        assert!(err.to_string().contains("this device"), "{err}");
        let found = me
            .probe_all(vec![SocketAddr::from((Ipv4Addr::LOCALHOST, me.port()))], 1)
            .await;
        assert!(found.is_empty(), "the scan listed this device: {found:?}");

        std::fs::write(dir.path().join("a.txt"), b"x").unwrap();
        let (_, mut updates) = send(
            &me,
            target(&me, Some(me.fingerprint())),
            vec![dir.path().join("a.txt").display().to_string()],
        );
        let all = finish(&mut updates).await;
        assert!(
            matches!(
                all.as_slice(),
                [SendUpdate::Failed {
                    reason: SendFailure::OwnDevice,
                    ..
                }]
            ),
            "{all:?}"
        );
    }

    #[tokio::test(flavor = "multi_thread")]
    async fn settings_apply_to_the_next_transfer() {
        let out = tempfile::tempdir().unwrap();
        let inbox = tempfile::tempdir().unwrap();
        std::fs::write(out.path().join("a.txt"), b"moved").unwrap();
        let (sender, _) = node("Sender", out.path()).await;
        let (receiver, mut events) = node("Receiver", inbox.path()).await;
        let new_dir = inbox.path().join("Chosen");
        receiver
            .update_settings(
                "Renamed",
                &new_dir.display().to_string(),
                Some(String::new()),
            )
            .unwrap();
        sender
            .update_settings("Sender 2", &out.path().display().to_string(), None)
            .unwrap();

        let found = sender
            .lookup(&format!("127.0.0.1:{}", receiver.port()))
            .await
            .unwrap();
        assert_eq!(found.name, "Renamed");

        let (_, mut updates) = send(
            &sender,
            target(&receiver, Some(receiver.fingerprint())),
            vec![out.path().join("a.txt").display().to_string()],
        );
        let offer = next_offer(&mut events).await;
        let NodeEvent::IncomingOffer { sender_name, .. } = &offer else {
            unreachable!()
        };
        assert_eq!(sender_name, "Sender 2");
        assert!(receiver.respond_to_offer(&session_of(&offer), true, false));
        assert!(matches!(
            finish(&mut updates).await.last(),
            Some(SendUpdate::Done)
        ));
        assert_eq!(std::fs::read(new_dir.join("a.txt")).unwrap(), b"moved");
    }

    #[tokio::test(flavor = "multi_thread")]
    async fn receiving_can_be_turned_off_and_on() {
        let out = tempfile::tempdir().unwrap();
        let inbox = tempfile::tempdir().unwrap();
        std::fs::write(out.path().join("a.txt"), b"again").unwrap();
        let (sender, _) = node("Sender", out.path()).await;
        let (receiver, mut events) = node("Receiver", inbox.path()).await;
        let old_port = receiver.port();
        assert!(receiver.is_receiving());

        receiver.set_receiving(false).await.unwrap();
        assert!(!receiver.is_receiving());
        assert_eq!(receiver.port(), 0);
        assert!(receiver.pairing_links().is_empty());
        // Nothing answers on the old port: no lookups, no offers.
        assert!(
            sender
                .lookup(&format!("127.0.0.1:{old_port}"))
                .await
                .is_err()
        );
        let (_, mut updates) = send(
            &sender,
            SendTarget {
                ip: "127.0.0.1".into(),
                port: old_port,
                fingerprint: Some(receiver.fingerprint()),
                verified: true,
            },
            vec![out.path().join("a.txt").display().to_string()],
        );
        assert!(matches!(
            finish(&mut updates).await.last(),
            Some(SendUpdate::Failed {
                reason: SendFailure::Unreachable,
                ..
            })
        ));
        // Settings changed while off are used once receiving is back on.
        let chosen = inbox.path().join("Chosen");
        receiver
            .update_settings("Receiver", &chosen.display().to_string(), None)
            .unwrap();
        // Turning it off twice is harmless.
        receiver.set_receiving(false).await.unwrap();

        receiver.set_receiving(true).await.unwrap();
        assert!(receiver.is_receiving());
        assert_ne!(receiver.port(), 0);
        let (_, mut updates) = send(
            &sender,
            target(&receiver, Some(receiver.fingerprint())),
            vec![out.path().join("a.txt").display().to_string()],
        );
        // Events from the new server reach the same listener.
        let offer = next_offer(&mut events).await;
        assert!(receiver.respond_to_offer(&session_of(&offer), true, false));
        assert_eq!(finish(&mut updates).await.last(), Some(&SendUpdate::Done));
        assert_eq!(std::fs::read(chosen.join("a.txt")).unwrap(), b"again");
    }

    #[tokio::test(flavor = "multi_thread")]
    async fn turning_receiving_off_declines_waiting_offers() {
        let dir = tempfile::tempdir().unwrap();
        std::fs::write(dir.path().join("a.txt"), b"a").unwrap();
        let (sender, _) = node("Sender", dir.path()).await;
        let (receiver, mut events) = node("Receiver", &dir.path().join("in")).await;
        let (_, mut updates) = send(
            &sender,
            target(&receiver, Some(receiver.fingerprint())),
            vec![dir.path().join("a.txt").display().to_string()],
        );
        let offer = next_offer(&mut events).await;
        receiver.set_receiving(false).await.unwrap();
        assert!(!receiver.respond_to_offer(&session_of(&offer), true, false));
        let last = finish(&mut updates).await.pop();
        assert!(
            matches!(last, Some(SendUpdate::Failed { .. })),
            "the sender was not told: {last:?}"
        );
    }

    #[tokio::test(flavor = "multi_thread")]
    async fn turning_receiving_off_mid_transfer_ends_it_and_deletes_partial_files() {
        let out = tempfile::tempdir().unwrap();
        let inbox = tempfile::tempdir().unwrap();
        std::fs::write(out.path().join("big.bin"), vec![1u8; 64 << 20]).unwrap();
        let (sender, _) = node("Sender", out.path()).await;
        let (receiver, mut events) = node("Receiver", inbox.path()).await;
        let (id, _updates) = send(
            &sender,
            target(&receiver, Some(receiver.fingerprint())),
            vec![out.path().join("big.bin").display().to_string()],
        );
        let offer = next_offer(&mut events).await;
        let session = session_of(&offer);
        assert!(receiver.respond_to_offer(&session, true, false));
        wait_for(&mut events, |e| {
            matches!(e, NodeEvent::IncomingProgress { .. })
        })
        .await;

        receiver.set_receiving(false).await.unwrap();
        wait_for(&mut events, |e| {
            matches!(e, NodeEvent::IncomingCancelled { session: s, by_peer: false } if *s == session)
        })
        .await;
        timeout(WAIT, async {
            while std::fs::read_dir(inbox.path()).unwrap().next().is_some() {
                tokio::time::sleep(Duration::from_millis(50)).await;
            }
        })
        .await
        .expect("partial files were left behind");
        // The sender would keep trying to resume for a while.
        sender.cancel_send(id);
    }

    #[tokio::test(flavor = "multi_thread")]
    async fn a_node_can_start_with_receiving_off() {
        let dir = tempfile::tempdir().unwrap();
        let identity = Identity::generate().unwrap();
        let config = NodeConfig {
            secret: identity.to_secret_bytes().unwrap().to_vec(),
            device_name: "Quiet".into(),
            device_kind: DeviceKind::Phone,
            save_dir: dir.path().join("in").display().to_string(),
            port: 0,
            pin: None,
            allowed_senders: None,
            receiving: false,
            hidden: false,
            visible_to: None,
        };
        let discovery = DiscoveryConfig {
            port: 0,
            interfaces: Some(vec![]),
            ..DiscoveryConfig::default()
        };
        let quiet = Node::start_with(config, discovery).await.unwrap();
        assert!(!quiet.is_receiving());
        assert_eq!(quiet.port(), 0);
        assert!(dir.path().join("in").is_dir());

        // It can still send.
        let (other, mut events) = node("Other", &dir.path().join("other")).await;
        std::fs::write(dir.path().join("a.txt"), b"a").unwrap();
        let (_, mut updates) = send(
            &quiet,
            target(&other, Some(other.fingerprint())),
            vec![dir.path().join("a.txt").display().to_string()],
        );
        let offer = next_offer(&mut events).await;
        assert!(other.respond_to_offer(&session_of(&offer), true, false));
        assert_eq!(finish(&mut updates).await.last(), Some(&SendUpdate::Done));
    }

    #[test]
    fn core_errors_become_failures_the_app_can_explain() {
        let reason = |e: CoreError| match failure(&e) {
            SendUpdate::Failed { reason, .. } => reason,
            other => panic!("{other:?}"),
        };
        assert_eq!(reason(CoreError::PeerOutdated), SendFailure::Outdated);
        assert_eq!(reason(CoreError::InsufficientStorage), SendFailure::NoSpace);
        assert_eq!(reason(CoreError::NotPostQuantum), SendFailure::Incompatible);
        assert_eq!(
            reason(CoreError::UnsupportedSuite("x".into())),
            SendFailure::Incompatible
        );
        assert_eq!(reason(CoreError::Declined), SendFailure::Declined);
        assert_eq!(reason(CoreError::Timeout), SendFailure::Unreachable);
        assert_eq!(
            reason(CoreError::Io(std::io::ErrorKind::ConnectionRefused.into())),
            SendFailure::Unreachable
        );
        assert_eq!(
            reason(CoreError::Io(std::io::ErrorKind::NotFound.into())),
            SendFailure::FileError
        );
    }

    #[test]
    fn resume_states_reach_the_app() {
        assert_eq!(
            send_update(SendEvent::Reconnecting {
                file_id: "2".into(),
                attempt: 3,
            }),
            SendUpdate::Reconnecting {
                file_id: "2".into(),
                attempt: 3,
            }
        );
        let offers = Mutex::default();
        assert_eq!(
            receiver_event(
                ReceiverEvent::Interrupted {
                    session: "s".into(),
                    file_id: "1".into(),
                },
                &offers,
            ),
            NodeEvent::IncomingInterrupted {
                session: "s".into(),
                file_id: "1".into(),
            }
        );
        assert_eq!(
            receiver_event(
                ReceiverEvent::Resumed {
                    session: "s".into(),
                    file_id: "1".into(),
                },
                &offers,
            ),
            NodeEvent::IncomingResumed {
                session: "s".into(),
                file_id: "1".into(),
            }
        );
    }

    #[test]
    fn identity_secret_is_taken_and_never_shown() {
        let identity = Identity::generate().unwrap();
        let mut secret = identity.to_secret_bytes().unwrap().to_vec();
        let config = NodeConfig {
            secret: secret.clone(),
            device_name: "PC".into(),
            device_kind: DeviceKind::Desktop,
            save_dir: "/tmp".into(),
            port: 0,
            pin: Some("4321".into()),
            allowed_senders: None,
            receiving: true,
            hidden: false,
            visible_to: None,
        };
        let shown = format!("{config:?}");
        assert!(!shown.contains("4321"), "{shown}");
        assert!(!shown.contains("secret"), "{shown}");

        let loaded = load_identity(&mut secret).unwrap();
        assert_eq!(loaded.fingerprint(), identity.fingerprint());
        assert!(secret.is_empty(), "the caller's copy was left behind");
        let mut damaged = vec![1u8; 40];
        assert!(load_identity(&mut damaged).is_err());
        assert!(damaged.is_empty());

        let created = crate::api::device::create_identity().unwrap();
        assert_eq!(
            crate::api::device::identity_fingerprint(created.secret).unwrap(),
            created.fingerprint
        );
    }

    #[test]
    fn addresses_parse_with_and_without_port() {
        assert_eq!(
            parse_address(" 192.168.1.20 ").unwrap(),
            "192.168.1.20:52020".parse().unwrap()
        );
        assert_eq!(
            parse_address("10.0.0.2:4000").unwrap(),
            "10.0.0.2:4000".parse().unwrap()
        );
        let link = format!("way2go://10.0.0.3:52020/{}", "ab".repeat(32));
        assert_eq!(
            parse_address(&link).unwrap(),
            "10.0.0.3:52020".parse().unwrap()
        );
        assert!(parse_address("phone.local").is_err());
        assert!(parse_address("::1").is_err());
    }

    #[test]
    fn pairing_links_round_trip() {
        let link = format!("way2go://192.168.137.1:52020/{}", "0f".repeat(32));
        let target = crate::api::node::parse_pairing_link(link).unwrap();
        assert_eq!(target.ip, "192.168.137.1");
        assert_eq!(target.port, 52020);
        assert_eq!(target.fingerprint, Some("0f".repeat(32)));
        assert!(crate::api::node::parse_pairing_link("https://example.com".into()).is_err());
    }

    fn say(from: &Node, to: &SendTarget, text: &str) -> (u32, UnboundedReceiver<SendUpdate>) {
        static NEXT: std::sync::atomic::AtomicU32 = std::sync::atomic::AtomicU32::new(5000);
        let id = NEXT.fetch_add(1, std::sync::atomic::Ordering::Relaxed);
        let (tx, rx) = unbounded_channel();
        let emit = Arc::new(move |u| {
            let _ = tx.send(u);
        });
        from.send_text(id, to, text, None, emit).unwrap();
        (id, rx)
    }

    #[tokio::test(flavor = "multi_thread")]
    async fn text_arrives_after_accept_and_ready_to_show() {
        let dir = tempfile::tempdir().unwrap();
        let (sender, _) = node("Sender", dir.path()).await;
        let (receiver, mut events) = node("Receiver", &dir.path().join("in")).await;
        let to = target(&receiver, Some(receiver.fingerprint()));

        // The bell is dropped before sending; the character that reverses text is not shown.
        let (_, mut updates) = say(&sender, &to, "two\r\nlines\u{7}\u{202e}!");
        let offer = next_offer(&mut events).await;
        let NodeEvent::IncomingOffer {
            files,
            text_chars,
            enough_space,
            ..
        } = &offer
        else {
            unreachable!()
        };
        assert!(files.is_empty() && *enough_space);
        assert_eq!(*text_chars, Some(12));
        assert!(events.try_recv().is_err(), "the text did not wait");
        assert!(receiver.respond_to_offer(&session_of(&offer), true, false));
        let NodeEvent::IncomingText { session, text } = events.recv().await.unwrap() else {
            panic!("expected the text")
        };
        assert_eq!(session, session_of(&offer));
        assert_eq!(text.text, "two\nlines!");
        assert_eq!(text.hidden, 1);
        assert_eq!(text.link, None);
        let all = finish(&mut updates).await;
        assert!(matches!(
            all[..],
            [
                SendUpdate::Connected { .. },
                SendUpdate::Accepted,
                SendUpdate::Done
            ]
        ));

        let (_, mut updates) = say(&sender, &to, "not wanted");
        let offer = next_offer(&mut events).await;
        receiver.respond_to_offer(&session_of(&offer), false, false);
        assert!(matches!(
            finish(&mut updates).await.last(),
            Some(SendUpdate::Failed {
                reason: SendFailure::Declined,
                ..
            })
        ));
        assert!(events.try_recv().is_err(), "declined text was handed over");
        assert_eq!(
            std::fs::read_dir(dir.path().join("in")).unwrap().count(),
            0,
            "text was saved"
        );
    }

    #[test]
    fn received_text_offers_a_link_only_if_it_is_one() {
        let link = |text: &str| received_text(text).link;
        let found = link("  https://b\u{fc}cher.example/x\n").unwrap();
        assert_eq!(found.host, "xn--bcher-kva.example");
        assert_eq!(found.address, "https://xn--bcher-kva.example/x");
        assert!(link("see https://way2go.fyi").is_none());
        // What is left out of the shown text is not in the link either.
        let split = received_text("https://way2go\u{200b}.fyi");
        assert_eq!(split.text, "https://way2go.fyi");
        assert_eq!(split.link.unwrap().host, "way2go.fyi");
        // Neither ends up in a log.
        let logged = format!("{:?}", received_text("https://way2go.fyi/secret"));
        assert!(!logged.contains("way2go") && !logged.contains("secret"));
    }

    async fn hidden_node(
        save_dir: &std::path::Path,
        visible_to: Option<Vec<String>>,
        receiving: bool,
    ) -> Node {
        let identity = Identity::generate().unwrap();
        let config = NodeConfig {
            secret: identity.to_secret_bytes().unwrap().to_vec(),
            device_name: "Hidden".into(),
            device_kind: DeviceKind::Phone,
            save_dir: save_dir.display().to_string(),
            port: 0,
            pin: None,
            allowed_senders: None,
            receiving,
            hidden: true,
            visible_to,
        };
        let discovery = DiscoveryConfig {
            port: 0,
            interfaces: Some(vec![]),
            ..DiscoveryConfig::default()
        };
        Node::start_with(config, discovery).await.unwrap()
    }

    /// Whether `node` answers someone looking for devices.
    async fn answers_hellos(node: &Node) -> bool {
        let looker = Identity::generate().unwrap();
        let device = DeviceInfo::new("Looker", way2go_core::DeviceType::Phone);
        let hello = way2go_core::discovery::Hello::new(&looker, &device, 0, true)
            .encode(&looker)
            .unwrap();
        let socket = std::net::UdpSocket::bind("127.0.0.1:0").unwrap();
        socket.set_nonblocking(true).unwrap();
        // One address gets at most one answer a second.
        for _ in 0..5 {
            let port = lock(&node.discovery).local_port();
            socket.send_to(&hello, ("127.0.0.1", port)).unwrap();
            tokio::time::sleep(Duration::from_millis(300)).await;
            if socket.recv(&mut [0; 2048]).is_ok() {
                return true;
            }
        }
        false
    }

    /// Whether `node` tells `who` that it is there.
    async fn answers(node: &Node, who: &Identity) -> bool {
        let addr = SocketAddr::from((Ipv4Addr::LOCALHOST, node.port()));
        let hits = way2go_core::scan::scan(who, vec![addr], WAIT, 1).await;
        !hits.is_empty()
    }

    #[tokio::test(flavor = "multi_thread")]
    async fn a_node_can_start_hidden_and_switch() {
        let dir = tempfile::tempdir().unwrap();
        let friend = Identity::generate().unwrap();
        let stranger = Identity::generate().unwrap();
        let friends = || Some(vec![friend.fingerprint().to_hex()]);
        let node = hidden_node(dir.path(), friends(), true).await;
        assert!(!answers_hellos(&node).await);
        assert!(!answers(&node, &stranger).await);
        assert!(answers(&node, &friend).await);

        // For while the QR code is on the screen: silent, but it answers whoever connects.
        node.set_hidden(true, None).unwrap();
        assert!(answers(&node, &stranger).await);
        assert!(!answers_hellos(&node).await);

        // In view, the list means nothing.
        node.set_hidden(false, friends()).unwrap();
        assert!(answers(&node, &stranger).await);
        assert!(answers_hellos(&node).await);

        node.set_hidden(true, friends()).unwrap();
        assert!(!answers_hellos(&node).await);
        assert!(!answers(&node, &stranger).await);
        assert!(answers(&node, &friend).await);
    }

    #[tokio::test(flavor = "multi_thread")]
    async fn turning_receiving_off_and_on_keeps_a_node_hidden() {
        let dir = tempfile::tempdir().unwrap();
        let friend = Identity::generate().unwrap();
        let stranger = Identity::generate().unwrap();
        let friends = || Some(vec![friend.fingerprint().to_hex()]);
        let node = hidden_node(dir.path(), friends(), true).await;
        node.set_receiving(false).await.unwrap();
        assert!(!answers_hellos(&node).await);
        node.set_receiving(true).await.unwrap();
        assert!(!answers_hellos(&node).await);
        assert!(!answers(&node, &stranger).await);
        assert!(answers(&node, &friend).await);

        // A change while receiving is off holds once it is on, both ways.
        node.set_receiving(false).await.unwrap();
        node.set_hidden(false, None).unwrap();
        node.set_receiving(true).await.unwrap();
        assert!(answers(&node, &stranger).await);
        assert!(answers_hellos(&node).await);
        node.set_receiving(false).await.unwrap();
        node.set_hidden(true, friends()).unwrap();
        node.set_receiving(true).await.unwrap();
        assert!(!answers(&node, &stranger).await);
        assert!(answers(&node, &friend).await);
        assert!(!answers_hellos(&node).await);
    }

    #[tokio::test(flavor = "multi_thread")]
    async fn a_list_that_cannot_be_read_hides_from_everyone() {
        let dir = tempfile::tempdir().unwrap();
        let friend = Identity::generate().unwrap();
        let (node, _events) = node("Receiver", dir.path()).await;
        assert!(answers(&node, &friend).await);
        let list = vec![friend.fingerprint().to_hex(), "not a fingerprint".into()];
        assert!(node.set_hidden(true, Some(list)).is_err());
        assert!(!answers(&node, &friend).await);
        assert!(!answers_hellos(&node).await);
    }

    #[tokio::test(flavor = "multi_thread")]
    async fn a_hidden_node_looks_up_an_address_but_does_not_scan() {
        let dir = tempfile::tempdir().unwrap();
        let (other, _events) = node("Other", dir.path()).await;
        let other_addr = SocketAddr::from((Ipv4Addr::LOCALHOST, other.port()));
        let node = hidden_node(dir.path(), Some(vec![]), false).await;
        assert_eq!(node.probe_all(vec![other_addr], 1).await, []);
        let found = node.lookup(&other_addr.to_string()).await.unwrap();
        assert_eq!(found.name, "Other");
        node.set_hidden(false, None).unwrap();
        assert_eq!(node.probe_all(vec![other_addr], 1).await.len(), 1);

        // Hiding stops a scan: this server would keep it waiting until its time is up.
        let silent = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
        let started = std::time::Instant::now();
        let scan = node.probe_all(vec![silent.local_addr().unwrap()], 1);
        let hide = async {
            tokio::time::sleep(Duration::from_millis(200)).await;
            node.set_hidden(true, Some(vec![])).unwrap();
        };
        let (hits, ()) = tokio::join!(scan, hide);
        assert_eq!(hits, []);
        assert!(started.elapsed() < PROBE_TIMEOUT);
    }

    #[tokio::test(flavor = "multi_thread")]
    async fn a_hidden_node_sends_and_receives_with_a_trusted_device() {
        let dir = tempfile::tempdir().unwrap();
        std::fs::write(dir.path().join("a.txt"), b"a").unwrap();
        let file = vec![dir.path().join("a.txt").display().to_string()];
        let (friend, mut friend_events) = node("Friend", &dir.path().join("friend")).await;
        let (hidden, mut events) = node("Hidden", &dir.path().join("hidden")).await;
        hidden
            .set_hidden(true, Some(vec![friend.fingerprint()]))
            .unwrap();
        for (from, to, events) in [
            (&hidden, &friend, &mut friend_events),
            (&friend, &hidden, &mut events),
        ] {
            let (_, mut updates) = send(from, target(to, Some(to.fingerprint())), file.clone());
            let offer = next_offer(events).await;
            assert!(to.respond_to_offer(&session_of(&offer), true, true));
            assert_eq!(finish(&mut updates).await.last(), Some(&SendUpdate::Done));
        }

        // To a stranger it looks like nobody is there.
        let (stranger, _) = node("Stranger", &dir.path().join("stranger")).await;
        let to = target(&hidden, Some(hidden.fingerprint()));
        let (_, mut updates) = send(&stranger, to, file);
        assert!(matches!(
            finish(&mut updates).await.last(),
            Some(SendUpdate::Failed {
                reason: SendFailure::Unreachable,
                ..
            })
        ));
    }

    #[tokio::test(flavor = "multi_thread")]
    async fn text_waits_for_the_code_like_files() {
        let dir = tempfile::tempdir().unwrap();
        let (sender, _) = node("Sender", dir.path()).await;
        let (receiver, mut events) = node("Receiver", &dir.path().join("in")).await;
        let discovered = SendTarget {
            verified: false,
            ..target(&receiver, Some(receiver.fingerprint()))
        };
        let (id, mut updates) = say(&sender, &discovered, "hello");
        assert!(matches!(
            events.recv().await.unwrap(),
            NodeEvent::IncomingVerifying { .. }
        ));
        assert!(matches!(
            updates.recv().await.unwrap(),
            SendUpdate::ConfirmCode { .. }
        ));
        assert!(events.try_recv().is_err(), "the offer did not wait");
        assert!(sender.confirm_send(id));
        let offer = next_offer(&mut events).await;
        assert!(receiver.respond_to_offer(&session_of(&offer), true, false));
        assert_eq!(finish(&mut updates).await.last(), Some(&SendUpdate::Done));
    }

    #[tokio::test(flavor = "multi_thread")]
    async fn text_that_no_device_would_take_is_not_sent() {
        let dir = tempfile::tempdir().unwrap();
        let (sender, _) = node("Sender", dir.path()).await;
        let to = target(&sender, None);
        for bad in ["", " \n\t", "\u{0}\u{7}", &"x".repeat((64 << 10) + 1)] {
            let refused = sender.send_text(1, &to, bad, None, Arc::new(|_| {}));
            assert!(refused.is_err());
        }
        assert!(matches!(
            failure(&CoreError::TextNotSupported),
            SendUpdate::Failed {
                reason: SendFailure::TextNotSupported,
                ..
            }
        ));
    }
}
