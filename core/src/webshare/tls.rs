//! TLS for browsers, kept apart from [`crate::tls`], which the app-to-app channel uses and which
//! has no classical fallback.
//!
//! * TLS 1.3 only, the same two 256-bit ciphers, no resumption, tickets or early data.
//! * Key exchange: X25519MLKEM768 whenever the browser can, even if that costs an extra round
//!   trip. X25519 alone is accepted only here, because older phones and browsers have nothing
//!   better.
//! * A self-signed ECDSA P-256 certificate, new for every share. Browsers do not take Ed25519.
//!   Nothing vouches for it, so every browser warns before it opens the page.

use std::net::Ipv4Addr;
use std::sync::Arc;
use std::time::{Duration, SystemTime, UNIX_EPOCH};

use rcgen::{
    CertificateParams, DnType, ExtendedKeyUsagePurpose, KeyPair, KeyUsagePurpose, SanType,
};
use rustls::crypto::CryptoProvider;
use rustls::crypto::aws_lc_rs::kx_group::{X25519, X25519MLKEM768};
use rustls::pki_types::{PrivateKeyDer, PrivatePkcs8KeyDer};
use rustls::server::NoServerSessionStorage;
use rustls::{CommonState, NamedGroup, ServerConfig};
use zeroize::Zeroizing;

use crate::error::Result;

/// The certificate is valid from this long before now, for devices whose clock is behind.
const BACKDATED: Duration = Duration::from_secs(24 * 60 * 60);
/// And until this long after now. A share is a matter of minutes; this only has to outlast it.
const VALID_FOR: Duration = Duration::from_secs(3 * 24 * 60 * 60);

/// The app-to-app ciphers, plus the classical key exchange as a fallback.
fn provider() -> CryptoProvider {
    CryptoProvider {
        kx_groups: vec![X25519MLKEM768, X25519],
        ..(*crate::tls::provider()).clone()
    }
}

/// A server configuration with a fresh certificate for `addresses`.
pub(super) fn server_config(addresses: &[Ipv4Addr]) -> Result<Arc<ServerConfig>> {
    let key = KeyPair::generate_for(&rcgen::PKCS_ECDSA_P256_SHA256)?;
    let mut params = CertificateParams::default();
    params.subject_alt_names = addresses
        .iter()
        .map(|&ip| SanType::IpAddress(ip.into()))
        .collect();
    params
        .distinguished_name
        .push(DnType::CommonName, "Way2Go browser sharing");
    params.key_usages = vec![KeyUsagePurpose::DigitalSignature];
    params.extended_key_usages = vec![ExtendedKeyUsagePurpose::ServerAuth];
    let now = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default();
    let epoch = rcgen::date_time_ymd(1970, 1, 1);
    params.not_before = epoch + now.saturating_sub(BACKDATED);
    params.not_after = epoch + now + VALID_FOR;
    let cert = params.self_signed(&key)?;
    let secret = Zeroizing::new(key.serialize_der());

    let mut config = ServerConfig::builder_with_provider(Arc::new(provider()))
        .with_protocol_versions(&[&rustls::version::TLS13])?
        .with_no_client_auth()
        .with_single_cert(
            vec![cert.der().clone()],
            PrivateKeyDer::Pkcs8(PrivatePkcs8KeyDer::from(secret.to_vec())),
        )?;
    config.alpn_protocols = vec![b"http/1.1".to_vec()];
    config.session_storage = Arc::new(NoServerSessionStorage {});
    config.send_tls13_tickets = 0;
    config.max_early_data_size = 0;
    Ok(Arc::new(config))
}

/// Whether a finished handshake is safe against someone who records it and has a quantum computer
/// later.
pub(super) fn is_quantum_safe(state: &CommonState) -> bool {
    state
        .negotiated_key_exchange_group()
        .is_some_and(|g| g.name() == NamedGroup::X25519MLKEM768)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn hybrid_comes_first_and_the_app_channel_stays_hybrid_only() {
        let config = server_config(&[Ipv4Addr::new(192, 168, 1, 5)]).unwrap();
        let groups: Vec<_> = config
            .crypto_provider()
            .kx_groups
            .iter()
            .map(|g| g.name())
            .collect();
        assert_eq!(groups, [NamedGroup::X25519MLKEM768, NamedGroup::X25519]);
        assert_eq!(config.send_tls13_tickets, 0);
        assert_eq!(config.max_early_data_size, 0);
        assert_eq!(config.alpn_protocols, [b"http/1.1".to_vec()]);
        assert_eq!(crate::tls::provider().kx_groups.len(), 1);
    }
}
