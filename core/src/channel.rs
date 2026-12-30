//! Channel binding: proves each device's hybrid identity over a finished TLS session, and derives
//! the verification code users compare on first contact.
//!
//! Both sides derive the same 32-byte value `E` from the TLS session with the RFC 8446 exporter.
//! Each side signs `E` (plus the protocol values below) with its Ed25519 + ML-DSA-65 identity.
//! Because `E` is unique to one TLS session, a machine-in-the-middle that terminates TLS
//! separately with each device sees two different values and cannot forward a valid signature
//! from one to the other.
//!
//! On first contact there is no pinned fingerprint, so a machine-in-the-middle can still run the
//! exchange with each device under identities of its own. The verification code catches that:
//! it is derived from `E`, both fingerprints and one fresh random nonce per side, exchanged as a
//! commit-then-reveal (as in SAS-based authenticated key agreement, ZRTP and Bluetooth numeric
//! comparison):
//!
//! ```text
//! client -> server   suite, identity_C, commit_C = H(E, fp_C, N_C), sig_C(E, commit_C)
//! server -> client   suite, identity_S, N_S,                     sig_S(E, commit_C, N_S)
//! client -> server   N_C                      (server checks it against commit_C)
//! code = Crockford-Base32(first 60 bits of H(E, fp_C, fp_S, N_C, N_S))
//! ```
//!
//! The client is bound to `N_C` before it sees `N_S`, and the server reveals `N_S` before it
//! learns `N_C`, so neither side, honest or not, can steer the code. An attacker in the middle has
//! to fix its own inputs on each leg before the honest device's nonce is known, so a forged
//! pairing shows matching codes with probability about 2^-60 per attempt, and nothing can be
//! precomputed offline. See `docs/crypto.md` for the full argument.
//!
//! The exchange is negotiated with ALPN `way2go/2`. Way2Go 0.1 spoke `way2go/1`, whose code was
//! derived from the two static fingerprints only and could be matched by an offline birthday
//! search; that exchange is refused in both directions with a clear error.

use std::time::Duration;

use aws_lc_rs::digest;
use serde::de::DeserializeOwned;
use serde::{Deserialize, Serialize};
use tokio::io::{AsyncRead, AsyncReadExt, AsyncWrite, AsyncWriteExt};
use tokio_rustls::{client, server};
use zeroize::Zeroizing;

use crate::device::{MAX_NAME_CHARS, clean_text};
use crate::error::{Error, Result};
use crate::identity::{Fingerprint, HybridSignature, Identity, PublicIdentity};
use crate::sas;
use crate::tls::{ALPN, LEGACY_ALPN, ensure_post_quantum};

/// The crypto suite this build speaks. Peers announcing any other suite are refused.
pub const SUITE: &str = "w2g-pq1";
/// RFC 8446 section 7.5 exporter label of the `way2go/2` exchange.
const EXPORTER_LABEL: &[u8] = b"EXPORTER-way2go-channel-binding-v2";
const CLIENT_DOMAIN: &str = "way2go/channel-binding/v2/client";
const SERVER_DOMAIN: &str = "way2go/channel-binding/v2/server";
const COMMIT_DOMAIN: &[u8] = b"way2go/channel-binding/v2/commit";
/// Upper bound for a hello (identity + signature); a real one is about 11 KiB.
const MAX_HELLO: usize = 16 * 1024;
/// Upper bound for the reveal message; a real one is about 80 bytes.
const MAX_REVEAL: usize = 256;
/// The whole exchange must finish within this time, so a peer that connects and then goes quiet
/// cannot hold a connection slot (callers may add a shorter overall limit of their own).
pub(crate) const AUTH_TIMEOUT: Duration = Duration::from_secs(10);
/// Sent to a Way2Go 0.1 client in place of a server hello. 0.1 checks the suite first and shows
/// "incompatible device" instead of hanging or reporting a broken connection.
const LEGACY_REFUSAL_SUITE: &str = "way2go/2 required: update Way2Go to 0.2 or later";

/// Size of the per-session nonces and of the commitment.
const NONCE_LEN: usize = 32;

/// Message 1, client to server.
#[derive(Serialize, Deserialize)]
struct ClientHello {
    suite: String,
    identity: PublicIdentity,
    #[serde(with = "crate::hexser::array")]
    commitment: [u8; NONCE_LEN],
    signature: HybridSignature,
}

/// Message 2, server to client.
#[derive(Serialize, Deserialize)]
struct ServerHello {
    suite: String,
    identity: PublicIdentity,
    #[serde(with = "crate::hexser::array")]
    nonce: [u8; NONCE_LEN],
    signature: HybridSignature,
}

/// Message 3, client to server: opens the commitment.
#[derive(Serialize, Deserialize)]
struct ClientReveal {
    #[serde(with = "crate::hexser::array")]
    nonce: [u8; NONCE_LEN],
}

/// The 0.1 (`way2go/1`) auth message, used only to tell 0.1 clients to update.
#[derive(Serialize, Deserialize)]
struct LegacyMessage {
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
    /// The code both users compare on first contact. It is fresh for every connection, so it
    /// is only meaningful while both screens show it; pinned sessions do not need it.
    pub verification_code: String,
}

/// Runs channel binding as the TLS client. Pass `expected` to require a pinned peer.
///
/// Fails with [`Error::PeerOutdated`] if the server only speaks Way2Go 0.1's exchange, and with
/// [`Error::Timeout`] if the server does not answer within a few seconds.
pub async fn authenticate_client<IO>(
    stream: &mut client::TlsStream<IO>,
    me: &Identity,
    expected: Option<Fingerprint>,
) -> Result<Authenticated>
where
    IO: AsyncRead + AsyncWrite + Unpin,
{
    tokio::time::timeout(AUTH_TIMEOUT, client_exchange(stream, me, expected)).await?
}

/// Runs channel binding as the TLS server. Pass `expected` to require a pinned peer.
///
/// A Way2Go 0.1 client is told to update and the call fails with [`Error::PeerOutdated`]. A
/// client that does not complete the exchange within a few seconds fails with
/// [`Error::Timeout`].
pub async fn authenticate_server<IO>(
    stream: &mut server::TlsStream<IO>,
    me: &Identity,
    expected: Option<Fingerprint>,
) -> Result<Authenticated>
where
    IO: AsyncRead + AsyncWrite + Unpin,
{
    let admit = |peer: Option<&Fingerprint>| match peer {
        Some(peer) => check_expected(expected, *peer),
        None => Ok(()),
    };
    authenticate_server_within(stream, me, admit, AUTH_TIMEOUT).await
}

/// [`authenticate_server`] with a rule of its own for who gets an answer, and a time limit.
///
/// `admit` is asked once the client has proven its fingerprint, before anything about this device is
/// sent. If it refuses, the client gets no answer at all, exactly like one that proved nothing: it
/// has seen a TLS handshake with a throwaway certificate, and the connection closes. So only a
/// device that holds an admitted identity's keys can tell that it is admitted, or who this is.
///
/// A Way2Go 0.1 client cannot prove anything in a way that counts, so `admit` is asked with `None`
/// whether it may be told to update.
pub(crate) async fn authenticate_server_within<IO>(
    stream: &mut server::TlsStream<IO>,
    me: &Identity,
    admit: impl FnOnce(Option<&Fingerprint>) -> Result<()>,
    limit: Duration,
) -> Result<Authenticated>
where
    IO: AsyncRead + AsyncWrite + Unpin,
{
    tokio::time::timeout(limit, server_exchange(stream, me, admit)).await?
}

async fn client_exchange<IO>(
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
        check_alpn(conn.alpn_protocol())?;
        exporter(conn.export_keying_material([0u8; 32], EXPORTER_LABEL, None)?)
    };
    let my_fp = me.fingerprint();

    // 1. Commit to our nonce before we see anything from the server.
    let nonce = Zeroizing::new(random_nonce()?);
    let commitment = commit(&exporter, &my_fp, &nonce);
    let hello = ClientHello {
        suite: SUITE.to_owned(),
        identity: me.public(),
        commitment,
        signature: me.sign(CLIENT_DOMAIN, &cat(&[&exporter[..], &commitment]))?,
    };
    write_frame(stream, &hello).await?;

    // 2. Check who the server is before opening the commitment.
    let reply: ServerHello = read_frame(stream, MAX_HELLO).await?;
    check_suite(&reply.suite)?;
    reply.identity.verify(
        SERVER_DOMAIN,
        &cat(&[&exporter[..], &commitment, &reply.nonce]),
        &reply.signature,
    )?;
    let peer_fp = reply.identity.fingerprint();
    check_expected(expected, peer_fp)?;

    // 3. Open the commitment. The server's nonce is already fixed.
    write_frame(stream, &ClientReveal { nonce: *nonce }).await?;
    Ok(Authenticated {
        verification_code: sas::session_code(&exporter, &my_fp, &peer_fp, &nonce, &reply.nonce),
        peer: reply.identity,
        peer_fingerprint: peer_fp,
    })
}

async fn server_exchange<IO>(
    stream: &mut server::TlsStream<IO>,
    me: &Identity,
    admit: impl FnOnce(Option<&Fingerprint>) -> Result<()>,
) -> Result<Authenticated>
where
    IO: AsyncRead + AsyncWrite + Unpin,
{
    let (exporter, legacy) = {
        let conn = stream.get_ref().1;
        ensure_post_quantum(conn)?;
        let legacy = match check_alpn(conn.alpn_protocol()) {
            Ok(()) => false,
            Err(Error::PeerOutdated) => true,
            Err(e) => return Err(e),
        };
        let exporter = exporter(conn.export_keying_material([0u8; 32], EXPORTER_LABEL, None)?);
        (exporter, legacy)
    };
    if legacy {
        return refuse_legacy_client(stream, admit).await;
    }

    // 1. The client's identity and commitment. Check the client before revealing anything about
    //    ourselves beyond the TLS handshake.
    let hello: ClientHello = read_frame(stream, MAX_HELLO).await?;
    check_suite(&hello.suite)?;
    hello.identity.verify(
        CLIENT_DOMAIN,
        &cat(&[&exporter[..], &hello.commitment]),
        &hello.signature,
    )?;
    let peer_fp = hello.identity.fingerprint();
    admit(Some(&peer_fp))?;

    // 2. Our identity and nonce, chosen only now; the client is already bound to its nonce.
    let nonce = random_nonce()?;
    let reply = ServerHello {
        suite: SUITE.to_owned(),
        identity: me.public(),
        nonce,
        signature: me.sign(
            SERVER_DOMAIN,
            &cat(&[&exporter[..], &hello.commitment, &nonce]),
        )?,
    };
    write_frame(stream, &reply).await?;

    // 3. The client opens its commitment; a different nonce means it tried to steer the code.
    let reveal: ClientReveal = read_frame(stream, MAX_REVEAL).await?;
    let expected_commitment = commit(&exporter, &peer_fp, &reveal.nonce);
    aws_lc_rs::constant_time::verify_slices_are_equal(&expected_commitment, &hello.commitment)
        .map_err(|_| Error::Protocol("nonce does not match its commitment".into()))?;

    let my_fp = me.fingerprint();
    Ok(Authenticated {
        verification_code: sas::session_code(&exporter, &peer_fp, &my_fp, &reveal.nonce, &nonce),
        peer: hello.identity,
        peer_fingerprint: peer_fp,
    })
}

/// Way2Go 0.1 clients send their hello first and then wait for ours. Read theirs (so closing
/// does not reset the connection before they read our answer), answer with a suite they will
/// refuse with a clear "incompatible" error, and close.
async fn refuse_legacy_client<IO>(
    stream: &mut server::TlsStream<IO>,
    admit: impl FnOnce(Option<&Fingerprint>) -> Result<()>,
) -> Result<Authenticated>
where
    IO: AsyncRead + AsyncWrite + Unpin,
{
    let _: LegacyMessage = read_frame(stream, MAX_HELLO).await?;
    admit(None)?;
    let empty = || PublicIdentity {
        ed25519: Vec::new(),
        ml_dsa_65: Vec::new(),
    };
    let refusal = LegacyMessage {
        suite: LEGACY_REFUSAL_SUITE.to_owned(),
        identity: empty(),
        signature: HybridSignature {
            ed25519: Vec::new(),
            ml_dsa_65: Vec::new(),
        },
    };
    write_frame(stream, &refusal).await?;
    let _ = stream.shutdown().await;
    Err(Error::PeerOutdated)
}

/// Accepts only the `way2go/2` exchange. `way2go/1` (Way2Go 0.1) is reported as
/// [`Error::PeerOutdated`]; anything else, including no ALPN at all, is a protocol error.
fn check_alpn(negotiated: Option<&[u8]>) -> Result<()> {
    match negotiated {
        Some(p) if p == ALPN => Ok(()),
        Some(p) if p == LEGACY_ALPN => Err(Error::PeerOutdated),
        _ => Err(Error::Protocol("no common application protocol".into())),
    }
}

fn check_suite(suite: &str) -> Result<()> {
    if suite == SUITE {
        Ok(())
    } else {
        Err(Error::UnsupportedSuite(clean_text(suite, MAX_NAME_CHARS)))
    }
}

fn check_expected(expected: Option<Fingerprint>, actual: Fingerprint) -> Result<()> {
    if expected.is_some_and(|fp| fp != actual) {
        Err(Error::FingerprintMismatch)
    } else {
        Ok(())
    }
}

fn exporter(value: [u8; 32]) -> Zeroizing<[u8; 32]> {
    Zeroizing::new(value)
}

fn random_nonce() -> Result<[u8; NONCE_LEN]> {
    let mut nonce = [0u8; NONCE_LEN];
    aws_lc_rs::rand::fill(&mut nonce)?;
    Ok(nonce)
}

/// `SHA-256(COMMIT_DOMAIN || E || fp_C || N_C)`. Every input has a fixed length, so the
/// concatenation is unambiguous. The 256-bit nonce keeps the commitment hiding; SHA-256 collision
/// resistance keeps it binding.
fn commit(exporter: &[u8; 32], client: &Fingerprint, nonce: &[u8; NONCE_LEN]) -> [u8; NONCE_LEN] {
    let mut ctx = digest::Context::new(&digest::SHA256);
    ctx.update(COMMIT_DOMAIN);
    ctx.update(exporter);
    ctx.update(&client.0);
    ctx.update(nonce);
    let mut out = [0u8; NONCE_LEN];
    out.copy_from_slice(ctx.finish().as_ref());
    out
}

/// Concatenates fixed-length protocol values for signing.
fn cat(parts: &[&[u8]]) -> Vec<u8> {
    parts.concat()
}

async fn write_frame<W, T>(w: &mut W, msg: &T) -> Result<()>
where
    W: AsyncWrite + Unpin,
    T: Serialize,
{
    let body = serde_json::to_vec(msg)?;
    let len = u32::try_from(body.len()).map_err(|_| Error::MessageTooLarge)?;
    let mut frame = Vec::with_capacity(4 + body.len());
    frame.extend_from_slice(&len.to_be_bytes());
    frame.extend_from_slice(&body);
    w.write_all(&frame).await?;
    w.flush().await?;
    Ok(())
}

async fn read_frame<R, T>(r: &mut R, max: usize) -> Result<T>
where
    R: AsyncRead + Unpin,
    T: DeserializeOwned,
{
    let mut len = [0u8; 4];
    r.read_exact(&mut len).await?;
    let len = u32::from_be_bytes(len) as usize;
    if len > max {
        return Err(Error::MessageTooLarge);
    }
    let mut body = vec![0u8; len];
    r.read_exact(&mut body).await?;
    Ok(serde_json::from_slice(&body)?)
}

#[cfg(test)]
mod tests {
    //! Protocol-level tests with scripted peers over an in-memory TLS connection.

    use std::sync::Arc;

    use tokio::io::{DuplexStream, duplex};
    use tokio_rustls::{TlsAcceptor, TlsConnector};

    use super::*;
    use crate::tls::{self, SessionCertificate};

    type Pair = (
        client::TlsStream<DuplexStream>,
        server::TlsStream<DuplexStream>,
    );

    /// Completes a real post-quantum TLS handshake over an in-memory pipe.
    async fn tls_pair() -> Pair {
        let (a, b) = duplex(1 << 16);
        let acceptor = TlsAcceptor::from(
            tls::server_config(&SessionCertificate::generate().unwrap()).unwrap(),
        );
        let connector = TlsConnector::from(tls::client_config().unwrap());
        let (client, server) =
            tokio::join!(connector.connect(tls::server_name(), a), acceptor.accept(b));
        (client.unwrap(), server.unwrap())
    }

    fn client_exporter(s: &client::TlsStream<DuplexStream>) -> Zeroizing<[u8; 32]> {
        exporter(
            s.get_ref()
                .1
                .export_keying_material([0u8; 32], EXPORTER_LABEL, None)
                .unwrap(),
        )
    }

    #[tokio::test]
    async fn honest_peers_agree_on_a_fresh_code_each_session() {
        let a = Arc::new(Identity::generate().unwrap());
        let b = Arc::new(Identity::generate().unwrap());
        let mut codes = Vec::new();
        for _ in 0..2 {
            let (mut c, mut s) = tls_pair().await;
            let (client, server) = tokio::join!(
                authenticate_client(&mut c, &a, Some(b.fingerprint())),
                authenticate_server(&mut s, &b, Some(a.fingerprint()))
            );
            let (client, server) = (client.unwrap(), server.unwrap());
            assert_eq!(client.verification_code, server.verification_code);
            assert_eq!(client.peer_fingerprint, b.fingerprint());
            assert_eq!(server.peer_fingerprint, a.fingerprint());
            codes.push(client.verification_code);
        }
        // Same two devices, new session, new nonces: a new code (equal with chance 2^-60).
        assert_ne!(codes[0], codes[1]);
    }

    /// A malicious client sees the server's nonce, then tries to open its commitment with a
    /// different nonce that would steer the code. The server must refuse.
    #[tokio::test]
    async fn client_cannot_change_its_nonce_after_seeing_the_servers() {
        let attacker = Identity::generate().unwrap();
        let server_id = Identity::generate().unwrap();
        let (mut c, mut s) = tls_pair().await;
        let e = client_exporter(&c);
        let fp = attacker.fingerprint();

        let script = async {
            let committed = [7u8; NONCE_LEN];
            let commitment = commit(&e, &fp, &committed);
            let hello = ClientHello {
                suite: SUITE.to_owned(),
                identity: attacker.public(),
                commitment,
                signature: attacker
                    .sign(CLIENT_DOMAIN, &cat(&[&e[..], &commitment]))
                    .unwrap(),
            };
            write_frame(&mut c, &hello).await.unwrap();
            let reply: ServerHello = read_frame(&mut c, MAX_HELLO).await.unwrap();
            // "Choose" a nonce depending on the server's.
            let mut steered = reply.nonce;
            steered[0] ^= 1;
            write_frame(&mut c, &ClientReveal { nonce: steered })
                .await
                .unwrap();
            c
        };
        let (_c, result) = tokio::join!(script, authenticate_server(&mut s, &server_id, None));
        assert!(
            matches!(result, Err(Error::Protocol(ref m)) if m.contains("commitment")),
            "{result:?}"
        );
    }

    /// A malicious server would like to learn the client's nonce before choosing its own. The
    /// client must not reveal anything until the server's signed nonce has arrived.
    #[tokio::test]
    async fn client_does_not_reveal_before_the_server_commits() {
        let client_id = Identity::generate().unwrap();
        let (mut c, mut s) = tls_pair().await;

        let script = async {
            let hello: ClientHello = read_frame(&mut s, MAX_HELLO).await.unwrap();
            // Wait for anything else from the client instead of answering.
            let next = tokio::time::timeout(
                Duration::from_millis(300),
                read_frame::<_, ClientReveal>(&mut s, MAX_REVEAL),
            )
            .await;
            assert!(next.is_err(), "client revealed its nonce too early");
            hello.commitment
        };
        let client = tokio::time::timeout(
            Duration::from_millis(500),
            authenticate_client(&mut c, &client_id, None),
        );
        let (commitment, client) = tokio::join!(script, client);
        assert!(client.is_err(), "client finished without the server");
        // The commitment alone says nothing about the nonce behind it.
        assert_ne!(commitment, [0u8; NONCE_LEN]);
    }

    #[tokio::test]
    async fn server_rejects_a_signature_from_another_session() {
        let attacker = Identity::generate().unwrap();
        let server_id = Identity::generate().unwrap();
        let (mut c, mut s) = tls_pair().await;
        let fp = attacker.fingerprint();
        // Signs a value that is not this session's exporter, as a relay would have to.
        let wrong = [9u8; 32];
        let commitment = commit(&wrong, &fp, &[1; NONCE_LEN]);
        let hello = ClientHello {
            suite: SUITE.to_owned(),
            identity: attacker.public(),
            commitment,
            signature: attacker
                .sign(CLIENT_DOMAIN, &cat(&[&wrong[..], &commitment]))
                .unwrap(),
        };
        let script = async { write_frame(&mut c, &hello).await.unwrap() };
        let ((), result) = tokio::join!(script, authenticate_server(&mut s, &server_id, None));
        assert!(matches!(result, Err(Error::BadSignature)), "{result:?}");
    }

    #[tokio::test]
    async fn silent_client_times_out() {
        let server_id = Identity::generate().unwrap();
        let (_c, mut s) = tls_pair().await;
        let result =
            authenticate_server_within(&mut s, &server_id, |_| Ok(()), Duration::from_millis(200))
                .await;
        assert!(matches!(result, Err(Error::Timeout)), "{result:?}");
    }

    #[tokio::test]
    async fn oversized_hello_is_refused_before_allocation() {
        let server_id = Identity::generate().unwrap();
        let (mut c, mut s) = tls_pair().await;
        let script = async {
            c.write_all(&u32::MAX.to_be_bytes()).await.unwrap();
            c.flush().await.unwrap();
            c
        };
        let (_c, result) = tokio::join!(script, authenticate_server(&mut s, &server_id, None));
        assert!(matches!(result, Err(Error::MessageTooLarge)), "{result:?}");
    }

    #[test]
    fn alpn_negotiation_outcomes() {
        assert!(check_alpn(Some(ALPN)).is_ok());
        assert!(matches!(
            check_alpn(Some(LEGACY_ALPN)),
            Err(Error::PeerOutdated)
        ));
        assert!(matches!(check_alpn(None), Err(Error::Protocol(_))));
        assert!(matches!(
            check_alpn(Some(b"http/1.1")),
            Err(Error::Protocol(_))
        ));
    }

    #[test]
    fn commitment_depends_on_every_input() {
        let fp = Fingerprint([1; 32]);
        let base = commit(&[0; 32], &fp, &[2; NONCE_LEN]);
        assert_ne!(base, commit(&[1; 32], &fp, &[2; NONCE_LEN]));
        assert_ne!(
            base,
            commit(&[0; 32], &Fingerprint([3; 32]), &[2; NONCE_LEN])
        );
        assert_ne!(base, commit(&[0; 32], &fp, &[4; NONCE_LEN]));
    }
}
