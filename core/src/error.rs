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
    /// The receiver declined the transfer, or did not answer in time.
    #[error("the receiver declined the transfer")]
    Declined,
    /// The receiver requires a PIN and none, or a wrong one, was given.
    #[error("the receiver needs the correct PIN")]
    PinRequired,
    /// Too many wrong PINs, or offers nobody accepted; the receiver is refusing offers for a
    /// while.
    #[error("too many tries, try again later")]
    RateLimited,
    /// The receiver is already busy with another transfer.
    #[error("the receiver is busy with another transfer")]
    Busy,
    /// The transfer was cancelled by this device or the peer.
    #[error("the transfer was cancelled")]
    Cancelled,
    /// A received file did not match the hash the sender reported.
    #[error("file was corrupted in transit")]
    HashMismatch,
    /// A file name or folder path in an offer is unsafe or invalid.
    #[error("unsafe or invalid file path: {0}")]
    InvalidPath(String),
    /// The peer broke the protocol (unexpected status, malformed message, ...).
    #[error("protocol error: {0}")]
    Protocol(String),
    /// The peer did not answer in time.
    #[error("timed out")]
    Timeout,
    /// A network is too large to scan address by address.
    #[error("network /{prefix_len} is too large to scan")]
    SubnetTooLarge {
        /// The network's prefix length, such as 8 for 255.0.0.0.
        prefix_len: u8,
    },
    /// Socket or file I/O failed.
    #[error(transparent)]
    Io(#[from] std::io::Error),
    /// The TLS layer failed.
    #[error(transparent)]
    Tls(#[from] rustls::Error),
    /// A protocol message was not valid JSON.
    #[error(transparent)]
    Json(#[from] serde_json::Error),
    /// The HTTP layer failed.
    #[error(transparent)]
    Http(#[from] hyper::Error),
    /// The per-session TLS certificate could not be made.
    #[error(transparent)]
    Cert(#[from] rcgen::Error),
    /// The other device runs Way2Go 0.1, whose first-contact verification code is too weak to
    /// trust. Both devices need Way2Go 0.2 or later.
    #[error("the other device runs an older Way2Go; update both devices to 0.2 or later")]
    PeerOutdated,
    /// The receiver cannot show the verification code before it gets an offer (Way2Go 0.2.0),
    /// so its identity cannot be checked before the file list goes out.
    #[error(
        "the other device's Way2Go cannot compare codes before a transfer; update it, or use its \
         QR code or link"
    )]
    CannotVerify,
    /// The receiver runs a Way2Go that takes files only, so the text was not sent.
    #[error("the other device needs a newer Way2Go to receive text")]
    TextNotSupported,
    /// A text is empty, too long or has control characters. Says which, never the text.
    #[error("the text cannot be sent: {0}")]
    InvalidText(&'static str),
    /// The receiver does not have room for the offered files.
    #[error("the receiver does not have enough free space")]
    InsufficientStorage,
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

impl From<tokio::time::error::Elapsed> for Error {
    fn from(_: tokio::time::error::Elapsed) -> Self {
        Self::Timeout
    }
}

/// Result alias used across the crate.
pub type Result<T> = std::result::Result<T, Error>;
