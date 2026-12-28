//! TLS 1.3 configuration with a mandatory hybrid post-quantum key exchange.
//!
//! * Key exchange: X25519MLKEM768 only (RFC 10024). A peer that offers only classical groups
//!   fails the handshake; there is no fallback.
//! * Ciphers: `TLS_AES_256_GCM_SHA384` and `TLS_CHACHA20_POLY1305_SHA256` only (256-bit keys).
//! * Certificates: the receiver makes a throwaway self-signed Ed25519 certificate for each
//!   connection, so nobody can recognise a hidden device by one it showed before. The TLS
//!   certificate is *not* the device identity; the identity is proven afterwards by the hybrid
//!   channel-binding signatures in [`crate::channel`]. Only Ed25519 `CertificateVerify`
//!   signatures are accepted, so no RSA or ECDSA code is reachable from the network.
//! * No session resumption, no tickets and no 0-RTT: every connection runs a full handshake with
//!   a fresh X25519MLKEM768 exchange, and the receiver keeps no per-client TLS state.
//! * ALPN: `way2go/2`. `way2go/1` (Way2Go 0.1) is also offered and accepted, only so that
//!   [`crate::channel`] can recognise an old peer and fail with a clear error.

use std::sync::Arc;

use rustls::client::Resumption;
use rustls::client::danger::{HandshakeSignatureValid, ServerCertVerified, ServerCertVerifier};
use rustls::crypto::aws_lc_rs::cipher_suite::{
    TLS13_AES_256_GCM_SHA384, TLS13_CHACHA20_POLY1305_SHA256,
};
use rustls::crypto::aws_lc_rs::kx_group::X25519MLKEM768;
use rustls::crypto::{CryptoProvider, verify_tls13_signature};
use rustls::pki_types::{CertificateDer, PrivateKeyDer, PrivatePkcs8KeyDer, ServerName, UnixTime};
use rustls::server::{ClientHello, NoServerSessionStorage, ResolvesServerCert};
use rustls::sign::{CertifiedKey, SingleCertAndKey};
use rustls::{
    ClientConfig, CommonState, DigitallySignedStruct, NamedGroup, ProtocolVersion, ServerConfig,
    SignatureScheme,
};

use zeroize::Zeroize;

use crate::error::{Error, Result};

/// ALPN protocol id of this build's channel binding (commit-then-reveal verification code).
pub const ALPN: &[u8] = b"way2go/2";
/// ALPN protocol id of Way2Go 0.1. Negotiated only to refuse the peer with a clear error.
pub const LEGACY_ALPN: &[u8] = b"way2go/1";
/// Host name placed in session certificates and sent as SNI. Never resolved.
pub const SERVER_NAME: &str = "way2go.local";

/// The only primitives Way2Go's TLS layer will negotiate.
#[must_use]
pub fn provider() -> Arc<CryptoProvider> {
    Arc::new(CryptoProvider {
        cipher_suites: vec![TLS13_AES_256_GCM_SHA384, TLS13_CHACHA20_POLY1305_SHA256],
        kx_groups: vec![X25519MLKEM768],
        ..rustls::crypto::aws_lc_rs::default_provider()
    })
}

/// A throwaway TLS certificate and its key.
pub struct SessionCertificate {
    cert: CertificateDer<'static>,
    key: PrivatePkcs8KeyDer<'static>,
}

impl std::fmt::Debug for SessionCertificate {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str("SessionCertificate(..)")
    }
}

impl Drop for SessionCertificate {
    fn drop(&mut self) {
        // rustls keeps its own copy; this wipes ours.
        self.key.zeroize();
    }
}

impl SessionCertificate {
    /// Generates a fresh self-signed Ed25519 certificate.
    pub fn generate() -> Result<Self> {
        let key = rcgen::KeyPair::generate_for(&rcgen::PKCS_ED25519)?;
        let params = rcgen::CertificateParams::new(vec![SERVER_NAME.to_owned()])?;
        let cert = params.self_signed(&key)?;
        Ok(Self {
            cert: cert.der().clone(),
            key: PrivatePkcs8KeyDer::from(key.serialize_der()),
        })
    }

    /// The certificate and key as rustls uses them.
    fn certified(&self, provider: &CryptoProvider) -> Result<CertifiedKey> {
        Ok(CertifiedKey::from_der(
            vec![self.cert.clone()],
            PrivateKeyDer::Pkcs8(self.key.clone_key()),
            provider,
        )?)
    }
}

/// ALPN ids in order of preference. The server picks the first of its own list that the client
/// offers, so two 0.2 devices always agree on `way2go/2`.
fn alpn_protocols() -> Vec<Vec<u8>> {
    vec![ALPN.to_vec(), LEGACY_ALPN.to_vec()]
}

/// Makes a new [`SessionCertificate`] for every handshake.
#[derive(Debug)]
struct FreshCertificates {
    provider: Arc<CryptoProvider>,
}

impl ResolvesServerCert for FreshCertificates {
    fn resolve(&self, _: ClientHello<'_>) -> Option<Arc<CertifiedKey>> {
        // Without one the handshake fails.
        let cert = SessionCertificate::generate().ok()?;
        cert.certified(&self.provider).ok().map(Arc::new)
    }
}

/// Server side with a new throwaway certificate for every connection, which is what receivers use:
/// nothing a stranger sees in one handshake turns up in the next one. Otherwise like
/// [`server_config`].
pub fn receiver_config() -> Result<Arc<ServerConfig>> {
    let provider = provider();
    server_config_with(provider.clone(), Arc::new(FreshCertificates { provider }))
}

/// Server side: TLS 1.3, X25519MLKEM768, no client certificate (the client proves its
/// identity through channel binding instead), no resumption. Always shows `cert`.
pub fn server_config(cert: &SessionCertificate) -> Result<Arc<ServerConfig>> {
    let provider = provider();
    let cert = cert.certified(&provider)?;
    server_config_with(provider, Arc::new(SingleCertAndKey::from(cert)))
}

fn server_config_with(
    provider: Arc<CryptoProvider>,
    certificates: Arc<dyn ResolvesServerCert>,
) -> Result<Arc<ServerConfig>> {
    let mut config = ServerConfig::builder_with_provider(provider)
        .with_protocol_versions(&[&rustls::version::TLS13])?
        .with_no_client_auth()
        .with_cert_resolver(certificates);
    config.alpn_protocols = alpn_protocols();
    // No stateful resumption cache and no tickets: nothing per client is kept in memory, and
    // every connection gets a fresh post-quantum key exchange.
    config.session_storage = Arc::new(NoServerSessionStorage {});
    config.send_tls13_tickets = 0;
    config.max_early_data_size = 0;
    Ok(Arc::new(config))
}

/// Client side: TLS 1.3, X25519MLKEM768, session certificate accepted after its handshake
/// signature is checked. The server's identity is verified by channel binding.
pub fn client_config() -> Result<Arc<ClientConfig>> {
    let provider = provider();
    let mut config = ClientConfig::builder_with_provider(provider.clone())
        .with_protocol_versions(&[&rustls::version::TLS13])?
        .dangerous()
        .with_custom_certificate_verifier(Arc::new(ChannelBoundVerifier { provider }))
        .with_no_client_auth();
    config.alpn_protocols = alpn_protocols();
    config.resumption = Resumption::disabled();
    config.enable_early_data = false;
    Ok(Arc::new(config))
}

/// The SNI value clients send.
///
/// # Panics
/// Never: [`SERVER_NAME`] is a valid DNS name.
#[must_use]
pub fn server_name() -> ServerName<'static> {
    ServerName::try_from(SERVER_NAME).expect("static name is valid")
}

/// Fails unless the finished handshake used TLS 1.3 with X25519MLKEM768.
pub fn ensure_post_quantum(state: &CommonState) -> Result<()> {
    let pq = state
        .negotiated_key_exchange_group()
        .is_some_and(|g| g.name() == NamedGroup::X25519MLKEM768);
    let tls13 = state.protocol_version() == Some(ProtocolVersion::TLSv1_3);
    if pq && tls13 {
        Ok(())
    } else {
        Err(Error::NotPostQuantum)
    }
}

/// Accepts the server's throwaway certificate but still checks that the server holds its key
/// (the TLS 1.3 `CertificateVerify` signature, Ed25519 only, as [`SessionCertificate`] makes). Trust in *who* the server is comes later, from
/// the hybrid signatures over the TLS exporter.
#[derive(Debug)]
struct ChannelBoundVerifier {
    provider: Arc<CryptoProvider>,
}

impl ServerCertVerifier for ChannelBoundVerifier {
    fn verify_server_cert(
        &self,
        _end_entity: &CertificateDer<'_>,
        _intermediates: &[CertificateDer<'_>],
        _server_name: &ServerName<'_>,
        _ocsp_response: &[u8],
        _now: UnixTime,
    ) -> std::result::Result<ServerCertVerified, rustls::Error> {
        Ok(ServerCertVerified::assertion())
    }

    fn verify_tls12_signature(
        &self,
        _message: &[u8],
        _cert: &CertificateDer<'_>,
        _dss: &DigitallySignedStruct,
    ) -> std::result::Result<HandshakeSignatureValid, rustls::Error> {
        Err(rustls::Error::General("TLS 1.2 is not supported".into()))
    }

    fn verify_tls13_signature(
        &self,
        message: &[u8],
        cert: &CertificateDer<'_>,
        dss: &DigitallySignedStruct,
    ) -> std::result::Result<HandshakeSignatureValid, rustls::Error> {
        if dss.scheme != SignatureScheme::ED25519 {
            return Err(rustls::Error::PeerMisbehaved(
                rustls::PeerMisbehaved::SignedHandshakeWithUnadvertisedSigScheme,
            ));
        }
        verify_tls13_signature(
            message,
            cert,
            dss,
            &self.provider.signature_verification_algorithms,
        )
    }

    fn supported_verify_schemes(&self) -> Vec<SignatureScheme> {
        // Way2Go certificates are Ed25519. Advertising nothing else keeps RSA and ECDSA
        // verification code out of reach of whoever answers the connection.
        vec![SignatureScheme::ED25519]
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn configs_are_pq_only_without_resumption() {
        let server = server_config(&SessionCertificate::generate().unwrap()).unwrap();
        assert_eq!(server.alpn_protocols[0], ALPN);
        assert_eq!(server.send_tls13_tickets, 0);
        assert_eq!(server.max_early_data_size, 0);
        assert_eq!(server.crypto_provider().kx_groups.len(), 1);
        assert_eq!(
            server.crypto_provider().kx_groups[0].name(),
            NamedGroup::X25519MLKEM768
        );
        let client = client_config().unwrap();
        assert_eq!(client.alpn_protocols[0], ALPN);
        assert!(!client.enable_early_data);
    }

    #[test]
    fn verifier_only_offers_ed25519() {
        let v = ChannelBoundVerifier {
            provider: provider(),
        };
        assert_eq!(v.supported_verify_schemes(), vec![SignatureScheme::ED25519]);
    }
}
