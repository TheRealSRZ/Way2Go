//! Sending text instead of files.

use std::net::SocketAddr;
use std::sync::Arc;

use tokio::sync::mpsc;
use tokio_util::sync::CancellationToken;

use super::client::{
    OFFER_TIMEOUT, Recipient, SendEvent, SendOptions, VERIFY_TIMEOUT, check_recipient, connect,
};
use super::protocol::{FEATURE_TEXT, OfferRequest, OfferText, has_feature};
use crate::channel::Authenticated;
use crate::error::{Error, Result};
use crate::identity::Identity;

/// Sends `text` to the receiver at `addr`: connect, check who it is, offer, wait for Accept. As
/// with [`super::send_files`], a receiver nobody has verified learns nothing before the user has
/// confirmed the code. Only one that says it cannot show text can tell that this was some, because
/// the connection ends there.
///
/// The text is part of the offer, so it reaches the receiver before its user answers. That saves a
/// step that could fail, and gives nothing away: the receiver's program would get it anyway, and
/// Way2Go shows only its length until then.
///
/// Emits [`SendEvent::ConfirmCode`] if needed, [`SendEvent::Connected`] and
/// [`SendEvent::Accepted`]; returning `Ok` means that the text arrived.
pub async fn send_text(
    identity: Arc<Identity>,
    addr: SocketAddr,
    recipient: Recipient,
    text: OfferText,
    options: SendOptions,
    events: mpsc::UnboundedSender<SendEvent>,
    cancel: CancellationToken,
) -> Result<Authenticated> {
    let mut conn = tokio::select! {
        () = cancel.cancelled() => return Err(Error::Cancelled),
        conn = connect(&identity, addr, recipient.fingerprint()) => conn?,
    };
    // An older receiver would answer an offer it cannot show with a puzzling error, after it has
    // seen the text. Asked before the codes, so that nobody compares them for nothing.
    let info = tokio::select! {
        () = cancel.cancelled() => return Err(Error::Cancelled),
        info = tokio::time::timeout(VERIFY_TIMEOUT, conn.info()) => info??,
    };
    if !has_feature(&info.features, FEATURE_TEXT) {
        return Err(Error::TextNotSupported);
    }
    check_recipient(
        &mut conn,
        &recipient,
        &options.sender,
        Some(info),
        &events,
        &cancel,
    )
    .await?;

    let offer = OfferRequest {
        sender: options.sender,
        files: Vec::new(),
        text: Some(text),
        pin: options.pin,
        features: Vec::new(),
    };
    let accepted = tokio::select! {
        () = cancel.cancelled() => return Err(Error::Cancelled),
        accepted = tokio::time::timeout(OFFER_TIMEOUT, conn.offer(&offer)) => accepted??,
    };
    let _ = events.send(SendEvent::Accepted {
        session: accepted.session,
    });
    Ok(conn.peer().clone())
}
