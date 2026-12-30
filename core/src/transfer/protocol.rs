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
/// Feature name for sending many small files in one request (`docs/protocol.md`, "Batches of
/// small files"). Not in v0.3.3 and older.
pub const FEATURE_BATCH: &str = "batch";
/// Largest file that may travel in a batch. Bounds what the receiver holds in memory per file; a
/// larger file spends so long under way that its own two round trips hardly matter.
pub const MAX_BATCH_FILE: u64 = 1 << 20;
/// Most files in one batch. Their answer comes only once all of them are on disk, so this keeps
/// that wait short on a slow disk too.
pub const MAX_BATCH_FILES: usize = 128;
/// Most file bytes in one batch, so that a dropped connection costs little.
pub const MAX_BATCH_BYTES: u64 = 8 << 20;
/// Longest token in a batch, in bytes.
pub const MAX_TOKEN_LEN: usize = 64;
/// Longest body of a batch: the bytes of its files, and around each a header and a hash.
pub const MAX_BATCH_BODY: u64 =
    MAX_BATCH_BYTES + (MAX_BATCH_FILES * (2 + MAX_FILE_ID_LEN + MAX_TOKEN_LEN + 32)) as u64;
/// Feature name for offers of text instead of files (`docs/protocol.md`, "Text"). Always listed by
/// receivers that know it; a sender offers text only to those.
pub const FEATURE_TEXT: &str = "text";
/// Longest text one offer may carry, in bytes of UTF-8.
pub const MAX_TEXT_BYTES: usize = 64 << 10;
/// Feature name for not sending files that the receiver has already (`docs/protocol.md`, "Files
/// that are already there"). Not in v0.5.0 and older.
pub const FEATURE_SKIP: &str = "skip";
/// Most files in one [`SameRequest`].
pub const MAX_SAME_FILES: usize = 128;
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
    /// When the file was last changed on the sending device, in Unix milliseconds, if known. The
    /// sender can put anything here.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub modified: Option<i64>,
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
#[derive(Clone, PartialEq, Eq, Serialize, Deserialize)]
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

/// Leaves the PIN out, so that no log can hold it.
impl std::fmt::Debug for OfferRequest {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("OfferRequest")
            .field("sender", &self.sender)
            .field("files", &self.files)
            .field("text", &self.text)
            .field("pin_set", &self.pin.is_some())
            .field("features", &self.features)
            .finish()
    }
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
    /// Ids of files the receiver may have already, going by names and sizes alone. Only for a
    /// sender its user has verified, in a session with the `"skip"` feature.
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub have: Vec<String>,
}

/// `POST .../same` body: what the sender's files are, for those the receiver may have already.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct SameRequest {
    /// 1 to [`MAX_SAME_FILES`] different files of the offer.
    pub files: Vec<SameFile>,
}

/// One file of a [`SameRequest`].
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct SameFile {
    /// File id from the offer.
    pub id: String,
    /// SHA-256 of the file's bytes, as the sender read them.
    #[serde(with = "crate::hexser::array")]
    pub sha256: [u8; 32],
}

/// `200` answer to a [`SameRequest`].
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct SameResponse {
    /// Ids of the files that the receiver has. They are done; every other file is still wanted.
    #[serde(default)]
    pub same: Vec<String>,
}

/// `POST .../complete` body.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub struct CompleteRequest {
    /// SHA-256 of the file's bytes, as the sender read them.
    #[serde(with = "crate::hexser::array")]
    pub sha256: [u8; 32],
}

/// `200` answer to a batch: what became of each file, in the order they were sent.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct BatchResponse {
    /// One entry for each file.
    pub files: Vec<BatchResult>,
}

/// What became of one file of a batch.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct BatchResult {
    /// File id from the offer.
    pub id: String,
    /// `204` if the file was checked and saved, otherwise the HTTP status that uploading it alone
    /// would have ended with, such as `422` for a hash mismatch.
    pub status: u16,
    /// Short English description of a failure, for logs.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub error: Option<String>,
}

/// Appends what goes before a file's bytes in a batch: its id and its token, each after one byte
/// with its length. The bytes follow, exactly as many as the offer says, and then their SHA-256.
///
/// Fails if either is empty or longer than a receiver accepts.
pub fn push_batch_header(out: &mut Vec<u8>, id: &str, token: &str) -> Result<()> {
    for (text, max) in [(id, MAX_FILE_ID_LEN), (token, MAX_TOKEN_LEN)] {
        let len = u8::try_from(text.len())
            .ok()
            .filter(|&len| len > 0 && usize::from(len) <= max)
            .ok_or_else(|| Error::Protocol("file id or token does not fit a batch".into()))?;
        out.push(len);
        out.extend_from_slice(text.as_bytes());
    }
    Ok(())
}

/// Body of every error response.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ErrorBody {
    /// Short English description, for logs.
    pub error: String,
}
