//! JSON messages of the transfer API (`docs/protocol.md`, section 3).

use std::collections::HashMap;

use serde::{Deserialize, Serialize};

use crate::device::DeviceInfo;
use crate::identity::Fingerprint;

/// Most files one offer may list.
pub const MAX_FILES_PER_OFFER: usize = 10_000;
/// Longest file id, in bytes.
pub const MAX_FILE_ID_LEN: usize = 64;

/// `GET /api/v1/info`.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct InfoResponse {
    /// Protocol major version.
    pub v: u32,
    /// Crypto suite.
    pub suite: String,
    /// Name and kind of device.
    #[serde(flatten)]
    pub device: DeviceInfo,
    /// Fingerprint of the device's hybrid identity. The channel already proved it; this lets a
    /// caller show it without keeping the connection.
    pub fingerprint: Fingerprint,
    /// App version, such as `0.1.0`.
    pub version: String,
}

/// One file in an offer.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct FileOffer {
    /// Sender-chosen id, unique within the offer.
    pub id: String,
    /// File name without any folder.
    pub name: String,
    /// Exact size in bytes.
    pub size: u64,
    /// MIME type, if the sender knows it.
    #[serde(rename = "type", default, skip_serializing_if = "Option::is_none")]
    pub mime: Option<String>,
    /// Relative folder for folder transfers, such as `Trip/Day 1/`.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub path: Option<String>,
}

/// `POST /api/v1/transfers` body.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct OfferRequest {
    /// Who is sending, for the receiver's prompt.
    pub sender: DeviceInfo,
    /// The files on offer.
    pub files: Vec<FileOffer>,
    /// The receiver's PIN, if it asked for one.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub pin: Option<String>,
}

/// `200` answer to an offer the receiver accepted.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct OfferResponse {
    /// Session id for the following requests.
    pub session: String,
    /// Upload token for each file id.
    pub tokens: HashMap<String, String>,
}

/// `POST .../complete` body.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub struct CompleteRequest {
    /// SHA-256 of the file's bytes, as the sender read them.
    #[serde(with = "crate::hexser::array")]
    pub sha256: [u8; 32],
}

/// Body of every error response.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ErrorBody {
    /// Short English description, for logs.
    pub error: String,
}
