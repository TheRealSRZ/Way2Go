//! TLS 1.3 configuration with a mandatory hybrid post-quantum key exchange.
//!
//! * Key exchange: X25519MLKEM768 only (RFC 10024). A peer that offers only classical groups
//!   fails the handshake; there is no fallback.
//! * Ciphers: `TLS_AES_256_GCM_SHA384` and `TLS_CHACHA20_POLY1305_SHA256` only (256-bit keys).
//! * Certificates: each session uses a throwaway self-signed Ed25519 certificate. The TLS
//!   certificate is *not* the device identity; the identity is proven afterwards by the hybrid
//!   channel-binding signatures in [`crate::channel`].

use std::sync::Arc;

use rustls::client::danger::{HandshakeSignatureValid, ServerCertVerified, ServerCertVerifier};
use rustls::crypto::aws_lc_rs::cipher_suite::{
    TLS13_AES_256_GCM_SHA384, TLS13_CHACHA20_POLY1305_SHA256,
};
use rustls::crypto::aws_lc_rs::kx_group::X25519MLKEM768;
use rustls::crypto::{CryptoProvider, verify_tls13_signature};
use rustls::pki_types::{CertificateDer, PrivateKeyDer, PrivatePkcs8KeyDer, ServerName, UnixTime};
use rustls::{
    ClientConfig, CommonState, DigitallySignedStruct, NamedGroup, ProtocolVersion, ServerConfig,
    SignatureScheme,
};

use crate::error::{Error, Result};

/// ALPN protocol id. Both sides must agree on it.
pub const ALPN: &[u8] = b"way2go/1";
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
}

/// Server side: TLS 1.3, X25519MLKEM768, no client certificate (the client proves its
/// identity through channel binding instead).
pub fn server_config(cert: &SessionCertificate) -> Result<Arc<ServerConfig>> {
    let mut config = ServerConfig::builder_with_provider(provider())
        .with_protocol_versions(&[&rustls::version::TLS13])?
        .with_no_client_auth()
        .with_single_cert(
            vec![cert.cert.clone()],
            PrivateKeyDer::Pkcs8(cert.key.clone_key()),
        )?;
    config.alpn_protocols = vec![ALPN.to_vec()];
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
    config.alpn_protocols = vec![ALPN.to_vec()];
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
/// (the TLS 1.3 `CertificateVerify` signature). Trust in *who* the server is comes later, from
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
        verify_tls13_signature(
            message,
            cert,
            dss,
            &self.provider.signature_verification_algorithms,
        )
    }

    fn supported_verify_schemes(&self) -> Vec<SignatureScheme> {
        self.provider
            .signature_verification_algorithms
            .supported_schemes()
    }
}
