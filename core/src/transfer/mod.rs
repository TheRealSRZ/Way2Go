//! Moving files between two devices over the post-quantum secure channel.
//!
//! Every connection is TLS 1.3 with X25519MLKEM768, then hybrid channel binding
//! ([`crate::channel`]), then HTTP/1.1 as described in `docs/protocol.md`:
//!
//! 1. Unless the sender already knows the receiver's fingerprint (a trusted device, or a scanned
//!    QR code), both screens show the verification code first (`POST /api/v1/verify`) and the
//!    sender's user confirms that they match. Nothing about the files is sent before that.
//! 2. The sender offers a file list (`POST /api/v1/transfers`).
//! 3. The receiver's user accepts or declines; on accept the sender gets a session id and one
//!    token per file. The session is bound to the sender's proven fingerprint.
//! 4. The sender uploads each file (`PUT .../files/{id}`), up to 3 at once on separate
//!    connections pinned to the same receiver. The receiver writes to a `.part` file and hashes
//!    it with SHA-256 while writing.
//! 5. The sender reports the SHA-256 (`POST .../complete`); the receiver renames the file into
//!    place only if it matches.
//!
//! Between v0.2 devices, an upload whose connection drops resumes on a new connection from the
//! last byte the receiver holds (`HEAD` then `PUT` with `Upload-Offset`); the receiver rebuilds
//! the hash from disk and the final SHA-256 check still decides.
//!
//! Files of up to 1 MiB travel many at a time in one request between devices that both support it
//! (`POST .../batch`), so a folder of small files does not wait for the network once or twice per
//! file. Each is still checked, saved and reported on its own.
//!
//! A file keeps its date. One that is there already is not saved twice, and a sender the
//! receiver's user has verified need not even send it (`POST .../same`).
//!
//! Text goes along with the offer itself, once it is known who gets it ([`send_text`]). The user is
//! asked as for files; after Accept nothing more follows.
//!
//! [`Receiver`] is the server side, [`send_files`] and [`send_text`] the client side.

mod client;
pub mod paths;
mod place;
pub mod protocol;
pub mod risk;
pub(crate) mod server;
mod text;

pub use client::{
    CodeConfirmation, Connection, DEFAULT_RETRIES, OutgoingFile, Recipient, SendEvent, SendOptions,
    UploadStatus, collect_files, connect, send_files,
};
pub use protocol::{
    FileOffer, InfoResponse, MAX_TEXT_BYTES, OfferRequest, OfferResponse, OfferText, VerifyRequest,
};
pub use server::{
    BODY_TIMEOUT, HANDSHAKE_TIMEOUT, IDLE_TIMEOUT, IncomingOffer, MAX_CONNECTIONS_PER_IP,
    RESUME_WINDOW, Receiver, ReceiverConfig, ReceiverEvent,
};
pub use text::send_text;

/// Up to this many files upload at the same time.
pub const MAX_PARALLEL_UPLOADS: usize = 3;
