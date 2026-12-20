//! `way2go_core`: discovery, transfer and post-quantum cryptography for Way2Go.
//!
//! The Flutter app calls into this crate through `flutter_rust_bridge`. Everything that touches
//! the network or a key lives here, so it can be tested with `cargo test` on any machine.
//!
//! Security design, in short (see `docs/crypto.md` for the full version):
//! 1. TLS 1.3 with the hybrid X25519MLKEM768 key exchange only ([`tls`]).
//! 2. Hybrid Ed25519 + ML-DSA-65 device identities ([`identity`]).
//! 3. Channel binding that signs the TLS exporter with both keys ([`channel`]).
//! 4. A 12-character verification code for first contact ([`sas`]).
//!
//! On top of that:
//! - [`discovery`] finds nearby devices with signed UDP hellos; [`scan`] and [`uri`] are the
//!   fallbacks for networks that drop multicast.
//! - [`transfer`] moves files: offer, accept, upload and a SHA-256 check before anything is saved.

pub mod channel;
pub mod device;
pub mod discovery;
pub mod error;
mod hexser;
pub mod identity;
pub mod net;
pub mod sas;
pub mod scan;
pub mod tls;
pub mod transfer;
pub mod uri;

pub use channel::{Authenticated, SUITE, authenticate_client, authenticate_server};
pub use device::{DeviceInfo, DeviceType};
pub use discovery::{Discovery, DiscoveryConfig, DiscoveryEvent, Peer};
pub use error::{Error, Result};
pub use identity::{Fingerprint, HybridSignature, Identity, PublicIdentity};
pub use sas::verification_code;
pub use transfer::{Receiver, ReceiverConfig, ReceiverEvent, SendEvent, SendOptions, send_files};

/// Way2Go protocol version spoken by this build.
pub const PROTOCOL_VERSION: u32 = 1;
