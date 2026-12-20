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
