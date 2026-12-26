//! JSON messages of the transfer API (`docs/protocol.md`, section 3).

use std::collections::HashMap;

use serde::{Deserialize, Serialize};

use crate::device::DeviceInfo;
use crate::error::{Error, Result};
use crate::identity::Fingerprint;
use crate::plain_text;

/// Most files one offer may list.
pub const MAX_FILES_PER_OFFER: usize = 10_000;
/// Longest file id, in bytes.
pub const MAX_FILE_ID_LEN: usize = 64;
/// Feature name for resuming interrupted uploads (`docs/protocol.md`, "Resume").
pub const FEATURE_RESUME: &str = "resume";
/// Feature name for showing the verification code on the receiver before an offer
/// (`docs/protocol.md`, "Comparing codes first"). Not in v0.2.0 and older.
pub const FEATURE_VERIFY: &str = "verify";
/// Feature name for offers of text instead of files (`docs/protocol.md`, "Text"). Always listed by
/// receivers that know it; a sender offers text only to those.
pub const FEATURE_TEXT: &str = "text";
/// Longest text one offer may carry, in bytes of UTF-8.
pub const MAX_TEXT_BYTES: usize = 64 << 10;
/// Header that carries the bytes a receiver holds (`HEAD`) and where an upload starts (`PUT`).
/// The name follows the IETF resumable uploads draft.
pub const UPLOAD_OFFSET: &str = "upload-offset";
/// Header in a resume check's answer: `?1` if the receiver holds every byte of the file and only
/// waits for its hash, `?0` otherwise (a structured-field boolean, as in the same draft).
pub const UPLOAD_COMPLETE: &str = "upload-complete";

/// Whether a peer's `features` list names `feature`. Devices before v0.2 send no list.
#[must_use]
pub fn has_feature(features: &[String], feature: &str) -> bool {
    features.iter().any(|f| f == feature)
}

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
    /// Optional protocol features the device supports, such as `"resume"`. Empty before v0.2.
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub features: Vec<String>,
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

/// `POST /api/v1/verify` body: who is asking, and nothing about the files.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct VerifyRequest {
    /// Who wants to send, for the receiver's prompt.
    pub sender: DeviceInfo,
}

/// The text of an offer. It has passed the checks of [`plain_text::problem`]: there is no other way
/// to make or receive one. `Debug` shows only its length, because it can be a password.
#[derive(Clone, PartialEq, Eq, Deserialize)]
#[serde(try_from = "String")]
pub struct OfferText(String);

impl OfferText {
    /// The text itself, exactly as the sender's user wrote it. Not safe to show as it is, see
    /// [`plain_text::readable`].
    #[must_use]
    pub fn as_str(&self) -> &str {
        &self.0
    }

    /// Its length in characters, line breaks and spaces included.
    #[must_use]
    pub fn chars(&self) -> usize {
        self.0.chars().count()
    }
}

impl TryFrom<String> for OfferText {
    type Error = Error;

    fn try_from(text: String) -> Result<Self> {
        match plain_text::problem(&text, MAX_TEXT_BYTES) {
            None => Ok(Self(text)),
            Some(problem) => Err(Error::InvalidText(problem)),
        }
    }
}

impl Serialize for OfferText {
    fn serialize<S: serde::Serializer>(&self, s: S) -> std::result::Result<S::Ok, S::Error> {
        s.serialize_str(&self.0)
    }
}

impl std::fmt::Debug for OfferText {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(f, "OfferText({} bytes)", self.0.len())
    }
}

/// `POST /api/v1/transfers` body. It offers either files or one text, never both.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct OfferRequest {
    /// Who is sending, for the receiver's prompt.
    pub sender: DeviceInfo,
    /// The files on offer. Empty if this offers text.
    pub files: Vec<FileOffer>,
    /// The text on offer, only for receivers with the `"text"` feature.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub text: Option<OfferText>,
    /// The receiver's PIN, if it asked for one.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub pin: Option<String>,
    /// Optional features the sender supports, such as `"resume"`. Empty before v0.2, and
    /// ignored by v0.1 receivers.
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub features: Vec<String>,
}

/// `200` answer to an offer the receiver accepted.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct OfferResponse {
    /// Session id for the following requests.
    pub session: String,
    /// Upload token for each file id.
    pub tokens: HashMap<String, String>,
    /// Optional features the receiver will use for this session, such as `"resume"`: those the
    /// sender offered and the receiver supports. Empty before v0.2.
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub features: Vec<String>,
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
