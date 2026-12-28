//! Plain data the Flutter app receives from the Rust side. flutter_rust_bridge turns each of
//! these into a Dart class.

use way2go_core::DeviceType;
use way2go_core::discovery::Peer;
use way2go_core::transfer::FileOffer;
use way2go_core::transfer::risk::{self, FileRisk as CoreRisk};

/// The kind of device, used to pick an icon.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum DeviceKind {
    /// A Windows PC or laptop.
    Desktop,
    /// A phone.
    Phone,
    /// A tablet.
    Tablet,
}

impl From<DeviceType> for DeviceKind {
    fn from(t: DeviceType) -> Self {
        match t {
            DeviceType::Desktop => Self::Desktop,
            DeviceType::Phone => Self::Phone,
            DeviceType::Tablet => Self::Tablet,
        }
    }
}

impl From<DeviceKind> for DeviceType {
    fn from(k: DeviceKind) -> Self {
        match k {
            DeviceKind::Desktop => Self::Desktop,
            DeviceKind::Phone => Self::Phone,
            DeviceKind::Tablet => Self::Tablet,
        }
    }
}

/// What the app needs to start this device's Way2Go service.
#[derive(Clone)]
pub struct NodeConfig {
    /// The stored identity blob from secure storage. [`crate::node::Node::start`] wipes it
    /// once the identity is loaded.
    pub secret: Vec<u8>,
    /// Name other devices see.
    pub device_name: String,
    /// Kind of device.
    pub device_kind: DeviceKind,
    /// Folder received files are saved in.
    pub save_dir: String,
    /// Port for discovery (UDP) and transfers (TCP). 52020 unless testing.
    pub port: u16,
    /// If set, senders must know this PIN.
    pub pin: Option<String>,
    /// If set, only the devices with these fingerprints may ask to send files; others are
    /// refused without asking. See `Way2GoNode::set_allowed_senders`.
    pub allowed_senders: Option<Vec<String>>,
    /// Whether to start receiving: accept connections and announce this device. When `false`
    /// the device can still find others and send; see `Way2GoNode::set_receiving`.
    pub receiving: bool,
    /// Whether to start hidden; see `Way2GoNode::set_hidden`.
    pub hidden: bool,
    /// While hidden, the only devices that get an answer; see `Way2GoNode::set_hidden`.
    pub visible_to: Option<Vec<String>>,
}

/// Leaves out the identity secret and the PIN, so a logged config reveals neither.
impl std::fmt::Debug for NodeConfig {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("NodeConfig")
            .field("device_name", &self.device_name)
            .field("device_kind", &self.device_kind)
            .field("port", &self.port)
            .field("pin", &self.pin.as_ref().map(|_| "<set>"))
            .field("receiving", &self.receiving)
            .field("hidden", &self.hidden)
            .finish_non_exhaustive()
    }
}

/// A Way2Go device on the local network.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct NearbyDevice {
    /// 64-character hex fingerprint. Proven when connecting.
    pub fingerprint: String,
    /// Name the device gave.
    pub name: String,
    /// Kind of device.
    pub kind: DeviceKind,
    /// IPv4 address.
    pub ip: String,
    /// Transfer port.
    pub port: u16,
}

impl From<&Peer> for NearbyDevice {
    fn from(p: &Peer) -> Self {
        Self {
            fingerprint: p.fingerprint.to_hex(),
            name: p.name.clone(),
            kind: p.device_type.into(),
            ip: p.addr.ip().to_string(),
            port: p.addr.port(),
        }
    }
}

/// One file in a transfer.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct TransferFile {
    /// File id within the transfer: `"1"`, `"2"`, ...
    pub id: String,
    /// File name.
    pub name: String,
    /// Relative folder, such as `Trip/Day 1/`, for folder transfers.
    pub folder: Option<String>,
    /// Size in bytes.
    pub size: u64,
    /// Whether opening the file can run code, going by its name. `None` for everyday files.
    pub risk: Option<FileRisk>,
}

/// The kind of file that can run code when it is opened, most deceptive first.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum FileRisk {
    /// A program or Android app with a name like `invoice.pdf.exe`.
    Disguised,
    /// A program, script, library or shortcut.
    Program,
    /// An Android app.
    AndroidApp,
    /// An Office file that can hold macros.
    Macros,
    /// A disk image, which opens like a drive.
    DiskImage,
}

impl FileRisk {
    /// Looks at a file name; see [`risk::classify`].
    pub(crate) fn of(name: &str) -> Option<Self> {
        Some(match risk::classify(name)? {
            CoreRisk::Disguised => Self::Disguised,
            CoreRisk::Program => Self::Program,
            CoreRisk::AndroidApp => Self::AndroidApp,
            CoreRisk::Macros => Self::Macros,
            CoreRisk::DiskImage => Self::DiskImage,
        })
    }
}

impl From<&FileOffer> for TransferFile {
    fn from(f: &FileOffer) -> Self {
        Self {
            id: f.id.clone(),
            name: f.name.clone(),
            folder: f.path.clone(),
            size: f.size,
            risk: FileRisk::of(&f.name),
        }
    }
}

/// Something that happened on this device: nearby devices and incoming transfers.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum NodeEvent {
    /// A device appeared, or its name, kind or address changed.
    DeviceFound {
        /// The device.
        device: NearbyDevice,
    },
    /// A device has gone quiet.
    DeviceLost {
        /// Its fingerprint.
        fingerprint: String,
    },
    /// A device speaks another protocol version.
    DeviceIncompatible {
        /// Where it is.
        ip: String,
        /// The name it gave.
        name: String,
        /// Its protocol version.
        version: u32,
    },
    /// Someone wants to send files, and their user compares codes first. Show the code. The
    /// offer follows with the same session id once they confirm, or `IncomingCancelled` if they
    /// do not. `respond_to_offer` can decline already.
    IncomingVerifying {
        /// Session id.
        session: String,
        /// The sender's proven fingerprint.
        fingerprint: String,
        /// Name the sender gave.
        sender_name: String,
        /// Kind of device the sender says it is.
        sender_kind: DeviceKind,
        /// The code both screens show.
        verification_code: String,
    },
    /// Someone wants to send files, or text. Answer with `respond_to_offer`.
    IncomingOffer {
        /// Session id.
        session: String,
        /// The sender's proven fingerprint.
        fingerprint: String,
        /// Name the sender gave.
        sender_name: String,
        /// Kind of device the sender says it is.
        sender_kind: DeviceKind,
        /// The code both screens show.
        verification_code: String,
        /// The files on offer.
        files: Vec<TransferFile>,
        /// Sum of the file sizes.
        total_size: u64,
        /// Whether the save folder has room for the files. If not, the offer can only be
        /// declined, which tells the sender why.
        enough_space: bool,
        /// Whether plenty of room is left after the files. If not, only the user may accept.
        ample_space: bool,
        /// If text is on offer, how many characters it has; there are no files then. The text
        /// itself comes with `IncomingText`, once the user has accepted.
        text_chars: Option<u32>,
    },
    /// The text of an offer the user accepted. Nothing more follows for this session.
    IncomingText {
        /// Session id.
        session: String,
        /// The text, ready to show.
        text: ReceivedText,
    },
    /// Bytes arrived for a file.
    IncomingProgress {
        /// Session id.
        session: String,
        /// File id.
        file_id: String,
        /// Bytes so far.
        received: u64,
        /// File size.
        size: u64,
    },
    /// A file arrived intact and was saved.
    FileReceived {
        /// Session id.
        session: String,
        /// File id.
        file_id: String,
        /// Where it was saved.
        path: String,
        /// This device had the very same file under that name already, so there is no second
        /// copy, and its bytes may not have been sent at all.
        already_there: bool,
    },
    /// The sender's connection dropped during a file. Its data so far is kept while the
    /// sender reconnects; the transfer is still running.
    IncomingInterrupted {
        /// Session id.
        session: String,
        /// File id.
        file_id: String,
    },
    /// The sender reconnected and is continuing an interrupted file.
    IncomingResumed {
        /// Session id.
        session: String,
        /// File id.
        file_id: String,
    },
    /// A file failed and its partial data was deleted.
    FileFailed {
        /// Session id.
        session: String,
        /// File id.
        file_id: String,
        /// What went wrong.
        error: String,
    },
    /// Every file of the session arrived or failed.
    IncomingFinished {
        /// Session id.
        session: String,
    },
    /// The incoming session was cancelled.
    IncomingCancelled {
        /// Session id.
        session: String,
        /// `true` if the sender cancelled or went away.
        by_peer: bool,
    },
}

/// Text from another device, ready to show: nothing in it can disguise the rest.
#[derive(Clone, PartialEq, Eq)]
pub struct ReceivedText {
    /// The text, without control characters and hidden ones. Lines end with `\n`.
    pub text: String,
    /// How many hidden characters were left out.
    pub hidden: u32,
    /// The link, if the whole text is one that is safe to offer.
    pub link: Option<TextLink>,
}

/// Leaves out the text: it may be a password, and does not belong in a log.
impl std::fmt::Debug for ReceivedText {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("ReceivedText")
            .field("bytes", &self.text.len())
            .field("hidden", &self.hidden)
            .field("link", &self.link.is_some())
            .finish()
    }
}

/// A web link that passed every check (see `way2go_core::link`).
#[derive(Clone, PartialEq, Eq)]
pub struct TextLink {
    /// The address to open, for `open_web_link`. Plain ASCII.
    pub address: String,
    /// The site it leads to, to show before opening it: the real host name, with a port if there
    /// is one, and names in other scripts in their `xn--` form.
    pub host: String,
}

/// Leaves out the link, like [`ReceivedText`].
impl std::fmt::Debug for TextLink {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("TextLink").finish_non_exhaustive()
    }
}

/// Where to send files or text.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SendTarget {
    /// IPv4 address.
    pub ip: String,
    /// Transfer port.
    pub port: u16,
    /// The fingerprint the receiver must prove, when known (discovered or scanned device).
    pub fingerprint: Option<String>,
    /// Whether the user has checked that fingerprint: a trusted device, a scanned QR code or
    /// link, or a code they already confirmed for this transfer. Otherwise nothing is sent
    /// until `Way2GoNode::confirm_send`. Never `true` for a device that was only discovered.
    pub verified: bool,
}

/// Why a send failed, so the app can say what to do next.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum SendFailure {
    /// The receiver said no, or did not answer in time.
    Declined,
    /// The receiver is busy with another transfer.
    Busy,
    /// The receiver needs a PIN, or the PIN was wrong.
    PinRequired,
    /// Too many wrong PINs, or too many offers nobody accepted.
    RateLimited,
    /// The device at that address is not the one expected.
    WrongDevice,
    /// The device speaks another protocol or did not use post-quantum TLS.
    Incompatible,
    /// The device runs Way2Go 0.1, whose first-contact check is too weak to trust. Both
    /// devices need 0.2 or later.
    Outdated,
    /// The device runs Way2Go 0.2.0, which cannot show the code before it knows the file list.
    /// It needs an update, unless the user scans its QR code.
    CannotVerify,
    /// The device's Way2Go is too old to receive text. It got none.
    TextNotSupported,
    /// The receiver does not have enough free space for the files.
    NoSpace,
    /// Could not reach the device, or the connection dropped.
    Unreachable,
    /// A file could not be read on this device.
    FileError,
    /// The target is this device itself.
    OwnDevice,
    /// Anything else.
    Other,
}

/// Progress of one outgoing transfer.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum SendUpdate {
    /// The files that will be offered, with their ids.
    Prepared {
        /// Files in offer order.
        files: Vec<TransferFile>,
        /// Sum of the file sizes.
        total_size: u64,
    },
    /// The secure channel is up and both screens show the code. Nothing about the files has been
    /// sent: ask the user whether the codes match, then call `confirm_send` or `cancel_send`.
    /// Only for a target that is not `verified`.
    ConfirmCode {
        /// The receiver's proven fingerprint.
        fingerprint: String,
        /// The code both screens show.
        verification_code: String,
    },
    /// The offer is on its way; show the code while the receiver decides.
    Connected {
        /// The receiver's proven fingerprint.
        fingerprint: String,
        /// The code both screens show.
        verification_code: String,
    },
    /// The receiver accepted.
    Accepted,
    /// Bytes sent for one file.
    Progress {
        /// File id.
        file_id: String,
        /// Bytes sent so far.
        sent: u64,
        /// File size.
        size: u64,
    },
    /// The connection dropped during a file; reconnecting to continue it where it stopped.
    /// Progress for the file means it is moving again.
    Reconnecting {
        /// File id.
        file_id: String,
        /// 1 for the first retry, then 2, 3, ...
        attempt: u32,
    },
    /// The receiver confirmed one file.
    FileSent {
        /// File id.
        file_id: String,
        /// The receiver had the very same file already, so it was not sent.
        already_there: bool,
    },
    /// Every file arrived intact.
    Done,
    /// This device cancelled.
    Cancelled,
    /// The transfer failed.
    Failed {
        /// What kind of failure.
        reason: SendFailure,
        /// Details, for logs.
        message: String,
    },
}

/// A link another device can scan to reach this one.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct PairingLink {
    /// Network interface name, such as `wlan0` or `Wi-Fi`.
    pub interface_name: String,
    /// This device's address on it.
    pub ip: String,
    /// The `way2go://` link to show as a QR code.
    pub link: String,
}
