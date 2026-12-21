//! Moving files between two devices over the post-quantum secure channel.
//!
//! Every connection is TLS 1.3 with X25519MLKEM768, then hybrid channel binding
//! ([`crate::channel`]), then HTTP/1.1 as described in `docs/protocol.md`:
//!
//! 1. The sender offers a file list (`POST /api/v1/transfers`).
//! 2. The receiver's user accepts or declines; on accept the sender gets a session id and one
//!    token per file. The session is bound to the sender's proven fingerprint.
//! 3. The sender uploads each file (`PUT .../files/{id}`), up to 3 at once on separate
//!    connections pinned to the same receiver. The receiver writes to a `.part` file and hashes
//!    it with SHA-256 while writing.
//! 4. The sender reports the SHA-256 (`POST .../complete`); the receiver renames the file into
//!    place only if it matches.
//!
//! [`Receiver`] is the server side and [`send_files`] the client side.

mod client;
pub mod paths;
pub mod protocol;
mod server;

pub use client::{
    Connection, DEFAULT_RETRIES, OutgoingFile, SendEvent, SendOptions, UploadStatus, collect_files,
    connect, send_files,
};
pub use protocol::{FileOffer, InfoResponse, OfferRequest, OfferResponse};
pub use server::{IncomingOffer, RESUME_WINDOW, Receiver, ReceiverConfig, ReceiverEvent};

/// Up to this many files upload at the same time.
pub const MAX_PARALLEL_UPLOADS: usize = 3;
