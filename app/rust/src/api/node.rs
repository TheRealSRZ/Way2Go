//! This device's running Way2Go service, exposed to Dart as `Way2GoNode`.

use std::sync::Arc;

use flutter_rust_bridge::frb;
use way2go_core::uri::PairingUri;

use crate::api::types::{
    NearbyDevice, NodeConfig, NodeEvent, PairingLink, SendFailure, SendTarget, SendUpdate,
};
use crate::frb_generated::StreamSink;
use crate::node::{Emit, Node, failed};

/// Discovery, receiving and sending for this device. Create one with [`Way2GoNode::start`]
/// when the app opens; dropping it stops everything.
#[frb(opaque)]
pub struct Way2GoNode {
    inner: Node,
}

impl Way2GoNode {
    /// Starts discovery and the receiver.
    pub async fn start(config: NodeConfig) -> anyhow::Result<Way2GoNode> {
        Ok(Self {
            inner: Node::start(config).await?,
        })
    }

    /// This device's fingerprint as hex.
    #[frb(sync, getter)]
    pub fn fingerprint(&self) -> String {
        self.inner.fingerprint()
    }

    /// The TCP port this device receives on.
    #[frb(sync, getter)]
    pub fn port(&self) -> u16 {
        self.inner.port()
    }

    /// Applies new settings: the name others see, the folder received files go in, and the
    /// PIN senders must know (empty for none). Takes effect for the next transfer.
    pub fn update_settings(
        &self,
        device_name: String,
        save_dir: String,
        pin: Option<String>,
    ) -> anyhow::Result<()> {
        self.inner.update_settings(&device_name, &save_dir, pin)
    }

    /// Limits receiving to the devices with these fingerprints, or lifts the limit with `null`.
    /// Everyone else is refused without asking, and learns nothing about this device.
    #[frb(sync)]
    pub fn set_allowed_senders(&self, fingerprints: Option<Vec<String>>) -> anyhow::Result<()> {
        self.inner.set_allowed_senders(fingerprints)
    }

    /// Hides this device from others on the network, or shows it again.
    ///
    /// While hidden it announces nothing and answers nobody who looks for devices; it still
    /// finds those that announce themselves, and can send to them. Whoever connects to it is cut
    /// off before learning its name or fingerprint, except for the devices in `visible_to`. With
    /// `null` there, everyone who knows the address gets an answer: for while the user shows the
    /// QR code. `visible_to` has no effect while not hidden.
    #[frb(sync)]
    pub fn set_hidden(&self, hidden: bool, visible_to: Option<Vec<String>>) -> anyhow::Result<()> {
        self.inner.set_hidden(hidden, visible_to)
    }

    /// Whether this device is receiving: accepting connections and announcing itself.
    #[frb(sync, getter)]
    pub fn receiving(&self) -> bool {
        self.inner.is_receiving()
    }

    /// Turns receiving on or off. Off stops the transfer server, declines offers waiting for
    /// an answer and tells other devices this one is not receiving; finding devices and
    /// sending still work. A running incoming transfer ends with `IncomingCancelled` and its
    /// partial files are deleted; cancel it first with `cancel_incoming` so its sender is told
    /// at once.
    pub async fn set_receiving(&self, enabled: bool) -> anyhow::Result<()> {
        self.inner.set_receiving(enabled).await
    }

    /// Streams nearby-device and incoming-transfer events. Call once, right after `start`.
    pub fn events(&self, sink: StreamSink<NodeEvent>) {
        self.inner.listen(Arc::new(move |event| {
            let _ = sink.add(event);
        }));
    }

    /// Devices discovery currently lists.
    #[frb(sync)]
    pub fn nearby(&self) -> Vec<NearbyDevice> {
        self.inner.nearby()
    }

    /// Announces this device now, so others see it straight away.
    #[frb(sync)]
    pub fn refresh(&self) {
        self.inner.refresh();
    }

    /// One `way2go://` link per local network, to show as a QR code.
    #[frb(sync)]
    pub fn pairing_links(&self) -> Vec<PairingLink> {
        self.inner.pairing_links()
    }

    /// Probes the addresses of this device's local networks for Way2Go devices, for networks
    /// that drop multicast. Small hotspot networks take a moment, a /24 up to about 12 seconds.
    pub async fn scan(&self) -> Vec<NearbyDevice> {
        self.inner.scan(way2go_core::discovery::DEFAULT_PORT).await
    }

    /// Looks up a device by the address the user typed.
    pub async fn lookup(&self, address: String) -> anyhow::Result<NearbyDevice> {
        self.inner.lookup(&address).await
    }

    /// Accepts or declines an incoming offer, or declines a sender whose user is still comparing
    /// codes. Returns `false` if it is no longer waiting.
    ///
    /// `trusted` says whether the user has verified the sender's fingerprint. On Windows, files
    /// from anyone else get the Mark of the Web, so that Windows checks them before they open.
    /// Only a trusted sender is told which of its files this device has already.
    #[frb(sync)]
    pub fn respond_to_offer(&self, session: String, accept: bool, trusted: bool) -> bool {
        self.inner.respond_to_offer(&session, accept, trusted)
    }

    /// Cancels an incoming transfer and deletes its partial files.
    #[frb(sync)]
    pub fn cancel_incoming(&self, session: String) -> bool {
        self.inner.cancel_incoming(&session)
    }

    /// Sends files or folders. `id` is the app's own number for this send, for
    /// [`Way2GoNode::cancel_send`]. Updates arrive on `updates`, ending with `Done`,
    /// `Cancelled` or `Failed`.
    pub fn send(
        &self,
        id: u32,
        target: SendTarget,
        paths: Vec<String>,
        pin: Option<String>,
        updates: StreamSink<SendUpdate>,
    ) -> anyhow::Result<()> {
        let emit: Emit<SendUpdate> = Arc::new(move |update| {
            let _ = updates.add(update);
        });
        let started = self.inner.send(id, &target, paths, pin, emit.clone());
        report(started, &emit);
        Ok(())
    }

    /// Sends text, such as a link, of up to 64 KiB. Everything else is as in
    /// [`Way2GoNode::send`]; the updates are `ConfirmCode`, `Connected`, `Accepted` and the final
    /// one.
    pub fn send_text(
        &self,
        id: u32,
        target: SendTarget,
        text: String,
        pin: Option<String>,
        updates: StreamSink<SendUpdate>,
    ) -> anyhow::Result<()> {
        let emit: Emit<SendUpdate> = Arc::new(move |update| {
            let _ = updates.add(update);
        });
        let started = self.inner.send_text(id, &target, &text, pin, emit.clone());
        report(started, &emit);
        Ok(())
    }

    /// Records that the user compared the codes after `SendUpdate::ConfirmCode` and they match,
    /// which lets the file list go out. Returns `false` if the send already ended.
    #[frb(sync)]
    pub fn confirm_send(&self, id: u32) -> bool {
        self.inner.confirm_send(id)
    }

    /// Cancels a running send.
    #[frb(sync)]
    pub fn cancel_send(&self, id: u32) -> bool {
        self.inner.cancel_send(id)
    }
}

/// Tells the app when a send could not even start. The result of a function with a stream reaches
/// nobody in Dart, and its stream would end without a word.
fn report(started: anyhow::Result<()>, emit: &Emit<SendUpdate>) {
    if let Err(e) = started {
        emit(failed(SendFailure::Other, e));
    }
}

/// Reads a scanned or pasted `way2go://` link into a send target pinned to its fingerprint.
#[frb(sync)]
pub fn parse_pairing_link(link: String) -> anyhow::Result<SendTarget> {
    let parsed: PairingUri = link.parse()?;
    Ok(SendTarget {
        ip: parsed.addr.ip().to_string(),
        port: parsed.addr.port(),
        fingerprint: Some(parsed.fingerprint.to_hex()),
        verified: true,
    })
}
