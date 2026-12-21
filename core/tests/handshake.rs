//! End-to-end checks of the secure channel over a real TCP socket on 127.0.0.1.

use std::sync::Arc;

use rustls::crypto::CryptoProvider;
use rustls::{ClientConfig, NamedGroup};
use tokio::io::{AsyncReadExt, AsyncWriteExt};
use tokio::net::{TcpListener, TcpStream};
use tokio_rustls::{TlsAcceptor, TlsConnector};
use way2go_core::tls::{self, SessionCertificate};
use way2go_core::{Error, Fingerprint, Identity, authenticate_client, authenticate_server};

struct Outcome {
    client: way2go_core::Result<way2go_core::Authenticated>,
    server: way2go_core::Result<way2go_core::Authenticated>,
}

/// Runs one connection: server on an ephemeral port, client connecting to it.
async fn run(
    server_id: Arc<Identity>,
    client_id: Arc<Identity>,
    client_expects: Option<Fingerprint>,
    client_config: Arc<ClientConfig>,
) -> Outcome {
    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    let acceptor =
        TlsAcceptor::from(tls::server_config(&SessionCertificate::generate().unwrap()).unwrap());

    let server = tokio::spawn(async move {
        let (tcp, _) = listener.accept().await.unwrap();
        let mut tls = acceptor.accept(tcp).await.map_err(Error::Io)?;
        let auth = authenticate_server(&mut tls, &server_id, None).await?;
        // Echo one message back to prove the channel carries data.
        let mut buf = [0u8; 5];
        tls.read_exact(&mut buf).await?;
        tls.write_all(&buf).await?;
        tls.flush().await?;
        Ok(auth)
    });

    let client = async move {
        let tcp = TcpStream::connect(addr).await?;
        let mut tls = TlsConnector::from(client_config)
            .connect(tls::server_name(), tcp)
            .await?;
        let group = tls
            .get_ref()
            .1
            .negotiated_key_exchange_group()
            .map(rustls::crypto::SupportedKxGroup::name);
        assert_eq!(group, Some(NamedGroup::X25519MLKEM768));
        let auth = authenticate_client(&mut tls, &client_id, client_expects).await?;
        tls.write_all(b"hello").await?;
        let mut buf = [0u8; 5];
        tls.read_exact(&mut buf).await?;
        assert_eq!(&buf, b"hello");
        Ok(auth)
    }
    .await;

    Outcome {
        client,
        server: server.await.unwrap(),
    }
}

#[tokio::test]
async fn devices_authenticate_over_post_quantum_tls() {
    let server_id = Arc::new(Identity::generate().unwrap());
    let client_id = Arc::new(Identity::generate().unwrap());
    let server_fp = server_id.fingerprint();
    let client_fp = client_id.fingerprint();

    let out = run(
        server_id,
        client_id,
        Some(server_fp),
        tls::client_config().unwrap(),
    )
    .await;
    let client = out.client.unwrap();
    let server = out.server.unwrap();

    assert_eq!(client.peer_fingerprint, server_fp);
    assert_eq!(server.peer_fingerprint, client_fp);
    assert_eq!(client.verification_code, server.verification_code);
}

#[tokio::test]
async fn pinned_fingerprint_mismatch_is_refused() {
    let server_id = Arc::new(Identity::generate().unwrap());
    let client_id = Arc::new(Identity::generate().unwrap());
    let someone_else = Identity::generate().unwrap().fingerprint();

    let out = run(
        server_id,
        client_id,
        Some(someone_else),
        tls::client_config().unwrap(),
    )
    .await;
    assert!(matches!(out.client, Err(Error::FingerprintMismatch)));
}

#[tokio::test]
async fn classical_only_client_cannot_connect() {
    // A client that offers only X25519 (no ML-KEM) must not get a session at all.
    let classical = Arc::new(CryptoProvider {
        kx_groups: vec![rustls::crypto::aws_lc_rs::kx_group::X25519],
        ..rustls::crypto::aws_lc_rs::default_provider()
    });
    let config = ClientConfig::builder_with_provider(classical)
        .with_protocol_versions(&[&rustls::version::TLS13])
        .unwrap()
        .with_root_certificates(rustls::RootCertStore::empty())
        .with_no_client_auth();

    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    let acceptor =
        TlsAcceptor::from(tls::server_config(&SessionCertificate::generate().unwrap()).unwrap());
    let server = tokio::spawn(async move {
        let (tcp, _) = listener.accept().await.unwrap();
        acceptor.accept(tcp).await.is_ok()
    });

    let tcp = TcpStream::connect(addr).await.unwrap();
    let client_ok = TlsConnector::from(Arc::new(config))
        .connect(tls::server_name(), tcp)
        .await
        .is_ok();

    assert!(
        !server.await.unwrap(),
        "server accepted a classical-only handshake"
    );
    assert!(!client_ok, "client completed a classical-only handshake");
}

/// Way2Go 0.1 spoke ALPN `way2go/1` with a verification code made from the two fingerprints
/// alone. A 0.2 receiver must refuse such a sender with a message 0.1 understands, not hang.
#[tokio::test]
async fn v0_1_sender_gets_a_clear_refusal() {
    let mut legacy = (*tls::client_config().unwrap()).clone();
    legacy.alpn_protocols = vec![b"way2go/1".to_vec()];

    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    let acceptor =
        TlsAcceptor::from(tls::server_config(&SessionCertificate::generate().unwrap()).unwrap());
    let server_id = Identity::generate().unwrap();
    let server = tokio::spawn(async move {
        let (tcp, _) = listener.accept().await.unwrap();
        let mut tls = acceptor.accept(tcp).await.unwrap();
        authenticate_server(&mut tls, &server_id, None).await
    });

    let tcp = TcpStream::connect(addr).await.unwrap();
    let mut tls = TlsConnector::from(Arc::new(legacy))
        .connect(tls::server_name(), tcp)
        .await
        .unwrap();
    // A 0.1 client sends its auth message first: {suite, identity, signature}.
    let me = Identity::generate().unwrap();
    let hello = serde_json::json!({
        "suite": "w2g-pq1",
        "identity": me.public(),
        "signature": me.sign("way2go/channel-binding/v1/client", &[0u8; 32]).unwrap(),
    });
    let body = serde_json::to_vec(&hello).unwrap();
    tls.write_all(&u32::try_from(body.len()).unwrap().to_be_bytes())
        .await
        .unwrap();
    tls.write_all(&body).await.unwrap();
    tls.flush().await.unwrap();

    // 0.1 then reads the server's message and checks its suite before anything else.
    let mut len = [0u8; 4];
    tls.read_exact(&mut len).await.unwrap();
    let mut body = vec![0u8; u32::from_be_bytes(len) as usize];
    tls.read_exact(&mut body).await.unwrap();
    let reply: serde_json::Value = serde_json::from_slice(&body).unwrap();
    let suite = reply["suite"].as_str().unwrap();
    assert_ne!(suite, "w2g-pq1");
    assert!(suite.contains("update"), "{suite}");
    // The fields 0.1 parses before checking the suite are present, so it reports
    // "unsupported suite" (shown as "incompatible device") rather than a parse error.
    assert!(reply["identity"]["ed25519"].is_string());
    assert!(reply["signature"]["ml_dsa_65"].is_string());

    assert!(matches!(server.await.unwrap(), Err(Error::PeerOutdated)));
}

/// A 0.2 sender that reaches a 0.1 receiver must stop with `PeerOutdated` before sending
/// anything, rather than falling back to the weak 0.1 code.
#[tokio::test]
async fn v0_1_receiver_is_refused_without_fallback() {
    let mut legacy =
        (*tls::server_config(&SessionCertificate::generate().unwrap()).unwrap()).clone();
    legacy.alpn_protocols = vec![b"way2go/1".to_vec()];

    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    let acceptor = TlsAcceptor::from(Arc::new(legacy));
    let server = tokio::spawn(async move {
        let (tcp, _) = listener.accept().await.unwrap();
        let mut tls = acceptor.accept(tcp).await.unwrap();
        // The 0.1 server waits for the client's message; it must see the connection close.
        let mut buf = Vec::new();
        tls.read_to_end(&mut buf).await.ok();
        buf.len()
    });

    let me = Identity::generate().unwrap();
    let result = {
        let tcp = TcpStream::connect(addr).await.unwrap();
        let mut tls = TlsConnector::from(tls::client_config().unwrap())
            .connect(tls::server_name(), tcp)
            .await
            .unwrap();
        authenticate_client(&mut tls, &me, None).await
        // `tls` is dropped here, closing the connection.
    };
    assert!(matches!(result, Err(Error::PeerOutdated)), "{result:?}");
    assert_eq!(
        server.await.unwrap(),
        0,
        "client sent data to a 0.1 receiver"
    );
}

/// Two codes from separate sessions between the same two devices differ: the code is not a
/// function of the (public) fingerprints, so it cannot be precomputed.
#[tokio::test]
async fn verification_code_is_fresh_per_session() {
    let server_id = Arc::new(Identity::generate().unwrap());
    let client_id = Arc::new(Identity::generate().unwrap());
    let mut codes = Vec::new();
    for _ in 0..2 {
        let out = run(
            server_id.clone(),
            client_id.clone(),
            None,
            tls::client_config().unwrap(),
        )
        .await;
        let (client, server) = (out.client.unwrap(), out.server.unwrap());
        assert_eq!(client.verification_code, server.verification_code);
        codes.push(client.verification_code);
    }
    assert_ne!(codes[0], codes[1]);
    assert_ne!(
        codes[0],
        way2go_core::verification_code(&server_id.fingerprint(), &client_id.fingerprint())
    );
}
