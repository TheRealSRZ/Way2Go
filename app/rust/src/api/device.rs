//! Device identity, exposed to Dart. Verification codes come only from a live connection
//! (`SendUpdate::Connected`, `NodeEvent::IncomingOffer`), never from fingerprints alone.

use flutter_rust_bridge::frb;
use way2go_core::Identity;
use zeroize::Zeroizing;

/// A freshly created identity. `secret` must go straight into secure storage.
pub struct DeviceIdentity {
    /// Serialized secret keys (Ed25519 PKCS #8 + ML-DSA-65 seed).
    pub secret: Vec<u8>,
    /// 64-character hex fingerprint over both public keys.
    pub fingerprint: String,
}

/// Generates a new hybrid Ed25519 + ML-DSA-65 identity.
pub fn create_identity() -> anyhow::Result<DeviceIdentity> {
    let identity = Identity::generate()?;
    // Moved, not copied, out of its wiping wrapper: the bytes go to Dart (and on into secure
    // storage) and Rust keeps no copy.
    let mut secret = identity.to_secret_bytes()?;
    Ok(DeviceIdentity {
        secret: std::mem::take(&mut *secret),
        fingerprint: identity.fingerprint().to_hex(),
    })
}

/// Loads a stored identity and returns its fingerprint, proving the stored keys are intact.
pub fn identity_fingerprint(secret: Vec<u8>) -> anyhow::Result<String> {
    let secret = Zeroizing::new(secret);
    Ok(Identity::from_secret_bytes(&secret)?.fingerprint().to_hex())
}

/// Human-readable summary of the crypto suite, for the About screen.
#[frb(sync)]
#[must_use]
pub fn crypto_suite_summary() -> String {
    format!(
        "{}: TLS 1.3 with X25519MLKEM768, Ed25519 + ML-DSA-65 identities",
        way2go_core::SUITE
    )
}

#[frb(init)]
pub fn init_app() {
    // The default logs everything, also in released apps. The TLS library then writes every
    // handshake to Android's system log, certificates included.
    if cfg!(debug_assertions) {
        flutter_rust_bridge::setup_default_user_utils();
    } else {
        flutter_rust_bridge::setup_backtrace();
    }
}
