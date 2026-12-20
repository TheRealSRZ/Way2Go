//! Device identity and verification codes, exposed to Dart.

use flutter_rust_bridge::frb;
use way2go_core::{Fingerprint, Identity};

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
    Ok(DeviceIdentity {
        secret: identity.to_secret_bytes()?.to_vec(),
        fingerprint: identity.fingerprint().to_hex(),
    })
}

/// Loads a stored identity and returns its fingerprint, proving the stored keys are intact.
pub fn identity_fingerprint(secret: Vec<u8>) -> anyhow::Result<String> {
    Ok(Identity::from_secret_bytes(&secret)?.fingerprint().to_hex())
}

/// The 12-character code two people compare the first time their devices meet.
#[frb(sync)]
pub fn verification_code_for(mine: String, theirs: String) -> anyhow::Result<String> {
    let a = Fingerprint::from_hex(&mine)?;
    let b = Fingerprint::from_hex(&theirs)?;
    Ok(way2go_core::verification_code(&a, &b))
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
    flutter_rust_bridge::setup_default_user_utils();
}
