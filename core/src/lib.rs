//! `way2go_core`: discovery, transfer and post-quantum cryptography for Way2Go.
//!
//! The Flutter app calls into this crate through `flutter_rust_bridge`. Everything that touches
//! the network or a key lives here, so it can be tested with `cargo test` on any machine.
//!
//! Security design, in short (see `docs/crypto.md` for the full version):
//! 1. TLS 1.3 with the hybrid X25519MLKEM768 key exchange only ([`tls`]).
//! 2. Hybrid Ed25519 + ML-DSA-65 device identities ([`identity`]).
//! 3. Channel binding that signs the TLS exporter with both keys ([`channel`]), negotiated as
//!    ALPN `way2go/2`.
//! 4. A 12-character verification code for first contact, fresh for every connection: derived
//!    from the TLS exporter, both fingerprints and a commit-then-reveal of one random nonce per
//!    side, so it cannot be matched by an offline search ([`channel`], [`sas`]).
//!
//! On top of that:
//! - [`discovery`] finds nearby devices with signed UDP hellos; [`scan`] and [`uri`] are the
//!   fallbacks for networks that drop multicast.
//! - [`transfer`] moves files: offer, accept, upload and a SHA-256 check before anything is saved.
//! - [`webshare`] lets someone without Way2Go download files with a browser, over ordinary HTTPS.

pub mod channel;
pub mod device;
pub mod discovery;
pub mod error;
pub mod firewall;
mod hexser;
pub mod identity;
pub mod link;
pub mod net;
pub mod plain_text;
pub mod sas;
pub mod scan;
pub mod tls;
pub mod transfer;
pub mod uri;
pub mod webshare;

pub use channel::{Authenticated, SUITE, authenticate_client, authenticate_server};
pub use device::{DeviceInfo, DeviceType};
pub use discovery::{Discovery, DiscoveryConfig, DiscoveryEvent, Peer};
pub use error::{Error, Result};
pub use identity::{Fingerprint, HybridSignature, Identity, PublicIdentity};
pub use transfer::{
    CodeConfirmation, Receiver, ReceiverConfig, ReceiverEvent, Recipient, SendEvent, SendOptions,
    send_files, send_text,
};

/// Version of the discovery and HTTP API messages spoken by this build. The channel-binding
/// exchange is versioned separately, by ALPN ([`tls::ALPN`]), so 0.1 and 0.2 devices still see
/// each other and can explain why they cannot connect.
pub const PROTOCOL_VERSION: u32 = 1;
