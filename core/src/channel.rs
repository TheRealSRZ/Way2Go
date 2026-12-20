//! Channel binding: proves each device's hybrid identity over a finished TLS session.
//!
//! Both sides derive the same 32-byte value from the TLS session with the RFC 8446 exporter.
//! Each side signs that value with its Ed25519 + ML-DSA-65 identity. Because the exporter is
//! unique to one TLS session, a machine-in-the-middle that terminates TLS separately with each
//! device sees two different exporters and cannot forward a valid signature from one to the
//! other.

use serde::{Deserialize, Serialize};
use tokio::io::{AsyncRead, AsyncReadExt, AsyncWrite, AsyncWriteExt};
use tokio_rustls::{client, server};

use crate::error::{Error, Result};
use crate::identity::{Fingerprint, HybridSignature, Identity, PublicIdentity};
use crate::sas::verification_code;
use crate::tls::ensure_post_quantum;

/// The crypto suite this build speaks. Peers announcing any other suite are refused.
pub const SUITE: &str = "w2g-pq1";
/// RFC 8446 section 7.5 exporter label.
const EXPORTER_LABEL: &[u8] = b"EXPORTER-way2go-channel-binding-v1";
const CLIENT_DOMAIN: &str = "way2go/channel-binding/v1/client";
const SERVER_DOMAIN: &str = "way2go/channel-binding/v1/server";
/// Upper bound for one auth message; a real one is about 11 KiB.
const MAX_FRAME: usize = 64 * 1024;

#[derive(Serialize, Deserialize)]
struct AuthMessage {
    suite: String,
    identity: PublicIdentity,
    signature: HybridSignature,
}

/// The outcome of a successful channel binding.
#[derive(Debug, Clone)]
pub struct Authenticated {
    /// The peer's public identity, proven over this TLS session.
    pub peer: PublicIdentity,
    /// The peer's fingerprint, to pin for later sessions.
    pub peer_fingerprint: Fingerprint,
    /// The code both users compare on first contact.
    pub verification_code: String,
}

/// Runs channel binding as the TLS client. Pass `expected` to require a pinned peer.
pub async fn authenticate_client<IO>(
    stream: &mut client::TlsStream<IO>,
    me: &Identity,
    expected: Option<Fingerprint>,
) -> Result<Authenticated>
where
    IO: AsyncRead + AsyncWrite + Unpin,
{
    let exporter = {
        let conn = stream.get_ref().1;
        ensure_post_quantum(conn)?;
        conn.export_keying_material([0u8; 32], EXPORTER_LABEL, None)?
    };
    write_frame(stream, &own_message(me, CLIENT_DOMAIN, &exporter)?).await?;
    let peer: AuthMessage = read_frame(stream).await?;
    finish(me, &peer, SERVER_DOMAIN, &exporter, expected)
}

/// Runs channel binding as the TLS server. Pass `expected` to require a pinned peer.
pub async fn authenticate_server<IO>(
    stream: &mut server::TlsStream<IO>,
    me: &Identity,
    expected: Option<Fingerprint>,
) -> Result<Authenticated>
where
    IO: AsyncRead + AsyncWrite + Unpin,
{
    let exporter = {
        let conn = stream.get_ref().1;
        ensure_post_quantum(conn)?;
        conn.export_keying_material([0u8; 32], EXPORTER_LABEL, None)?
    };
    let peer: AuthMessage = read_frame(stream).await?;
    // Check the client before revealing anything about ourselves beyond the TLS handshake.
    let result = finish(me, &peer, CLIENT_DOMAIN, &exporter, expected)?;
    write_frame(stream, &own_message(me, SERVER_DOMAIN, &exporter)?).await?;
    Ok(result)
}

fn own_message(me: &Identity, domain: &str, exporter: &[u8; 32]) -> Result<AuthMessage> {
    Ok(AuthMessage {
        suite: SUITE.to_owned(),
        identity: me.public(),
        signature: me.sign(domain, exporter)?,
    })
}

fn finish(
    me: &Identity,
    peer: &AuthMessage,
    domain: &str,
    exporter: &[u8; 32],
    expected: Option<Fingerprint>,
) -> Result<Authenticated> {
    if peer.suite != SUITE {
        return Err(Error::UnsupportedSuite(peer.suite.clone()));
    }
    peer.identity.verify(domain, exporter, &peer.signature)?;
    let peer_fingerprint = peer.identity.fingerprint();
    if expected.is_some_and(|fp| fp != peer_fingerprint) {
        return Err(Error::FingerprintMismatch);
    }
    Ok(Authenticated {
        peer: peer.identity.clone(),
        peer_fingerprint,
        verification_code: verification_code(&me.fingerprint(), &peer_fingerprint),
    })
}

async fn write_frame<W: AsyncWrite + Unpin>(w: &mut W, msg: &AuthMessage) -> Result<()> {
    let body = serde_json::to_vec(msg)?;
    let len = u32::try_from(body.len()).map_err(|_| Error::MessageTooLarge)?;
    w.write_all(&len.to_be_bytes()).await?;
    w.write_all(&body).await?;
    w.flush().await?;
    Ok(())
}

async fn read_frame<R: AsyncRead + Unpin>(r: &mut R) -> Result<AuthMessage> {
    let mut len = [0u8; 4];
    r.read_exact(&mut len).await?;
    let len = u32::from_be_bytes(len) as usize;
    if len > MAX_FRAME {
        return Err(Error::MessageTooLarge);
    }
    let mut body = vec![0u8; len];
    r.read_exact(&mut body).await?;
    Ok(serde_json::from_slice(&body)?)
}
