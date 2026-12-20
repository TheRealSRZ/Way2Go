//! Error type shared by every module of the core.

/// Everything that can go wrong in `way2go_core`.
#[derive(Debug, thiserror::Error)]
pub enum Error {
    /// AWS-LC reported a failure while generating keys or signing.
    #[error("cryptographic operation failed")]
    Crypto,
    /// Stored or received key material could not be parsed.
    #[error("key material is malformed")]
    BadKey,
    /// At least one half of a hybrid signature did not verify.
    #[error("signature check failed")]
    BadSignature,
    /// The peer asked for a protocol or crypto suite this build does not speak.
    #[error("unsupported suite: {0}")]
    UnsupportedSuite(String),
    /// The peer proved an identity other than the one we pinned.
    #[error("peer is not the device we expected")]
    FingerprintMismatch,
    /// The TLS session was not protected by the hybrid post-quantum key exchange.
    #[error("connection did not use post-quantum key exchange")]
    NotPostQuantum,
    /// A framed message was larger than the protocol allows.
    #[error("message too large")]
    MessageTooLarge,
    /// Socket or file I/O failed.
    #[error(transparent)]
    Io(#[from] std::io::Error),
    /// The TLS layer failed.
    #[error(transparent)]
    Tls(#[from] rustls::Error),
    /// A protocol message was not valid JSON.
    #[error(transparent)]
    Json(#[from] serde_json::Error),
    /// The per-session TLS certificate could not be made.
    #[error(transparent)]
    Cert(#[from] rcgen::Error),
}

impl From<aws_lc_rs::error::Unspecified> for Error {
    fn from(_: aws_lc_rs::error::Unspecified) -> Self {
        Self::Crypto
    }
}

impl From<aws_lc_rs::error::KeyRejected> for Error {
    fn from(_: aws_lc_rs::error::KeyRejected) -> Self {
        Self::BadKey
    }
}

/// Result alias used across the crate.
pub type Result<T> = std::result::Result<T, Error>;
