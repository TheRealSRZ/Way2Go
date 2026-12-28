//! Sharing with a browser: who gets in, what they can reach, and that the bytes are right.

use std::collections::HashSet;
use std::fs;
use std::net::{Ipv4Addr, SocketAddr};
use std::path::Path;
use std::sync::Arc;
use std::time::Duration;

use rustls::client::danger::{HandshakeSignatureValid, ServerCertVerified, ServerCertVerifier};
use rustls::crypto::aws_lc_rs::kx_group::{X25519, X25519MLKEM768};
use rustls::crypto::{CryptoProvider, SupportedKxGroup, verify_tls13_signature};
use rustls::pki_types::{CertificateDer, ServerName, UnixTime};
use rustls::{ClientConfig, DigitallySignedStruct, SignatureScheme};
use tokio::io::{AsyncReadExt, AsyncWriteExt};
use tokio::net::TcpStream;
use tokio::sync::mpsc::UnboundedReceiver;
use tokio::time::timeout;
use tokio_rustls::TlsConnector;
use tokio_rustls::client::TlsStream;
use way2go_core::transfer::{OutgoingFile, collect_files};
use way2go_core::webshare::{ShareConfig, ShareEvent, WebShare};

const SOON: Duration = Duration::from_secs(10);

struct Share {
    server: WebShare,
    events: UnboundedReceiver<ShareEvent>,
    addr: SocketAddr,
    dir: tempfile::TempDir,
}

fn quiet(config: &mut ShareConfig) {
    config.address = Ipv4Addr::LOCALHOST;
    config.port = 0;
}

async fn share_files(
    dir: tempfile::TempDir,
    files: Vec<OutgoingFile>,
    adjust: impl FnOnce(&mut ShareConfig),
) -> Share {
    let mut config = ShareConfig::new("Sarvez's <PC>");
    quiet(&mut config);
    adjust(&mut config);
    let (server, events) = WebShare::start(files, config).await.unwrap();
    Share {
        addr: server.local_addr(),
        server,
        events,
        dir,
    }
}

/// Shares every file and folder made by `fill` in a new folder.
async fn share_with(fill: impl FnOnce(&Path), adjust: impl FnOnce(&mut ShareConfig)) -> Share {
    let dir = tempfile::tempdir().unwrap();
    fill(dir.path());
    let mut paths: Vec<_> = fs::read_dir(dir.path())
        .unwrap()
        .map(|e| e.unwrap().path())
        .collect();
    paths.sort();
    let files = collect_files(&paths).unwrap();
    share_files(dir, files, adjust).await
}

async fn share_two() -> Share {
    share_with(
        |dir| {
            fs::write(dir.join("a.txt"), b"hello there").unwrap();
            fs::write(dir.join("b.bin"), pattern(700_000)).unwrap();
        },
        |_| {},
    )
    .await
}

fn pattern(len: usize) -> Vec<u8> {
    (0..len)
        .map(|i| u8::try_from((i * 31 + i / 251) % 256).unwrap())
        .collect()
}

#[derive(Debug)]
struct AnyCertificate(Arc<CryptoProvider>);

impl ServerCertVerifier for AnyCertificate {
    fn verify_server_cert(
        &self,
        _: &CertificateDer<'_>,
        _: &[CertificateDer<'_>],
        _: &ServerName<'_>,
        _: &[u8],
        _: UnixTime,
    ) -> Result<ServerCertVerified, rustls::Error> {
        Ok(ServerCertVerified::assertion())
    }

    fn verify_tls12_signature(
        &self,
        _: &[u8],
        _: &CertificateDer<'_>,
        _: &DigitallySignedStruct,
    ) -> Result<HandshakeSignatureValid, rustls::Error> {
        Err(rustls::Error::General("TLS 1.2".into()))
    }

    fn verify_tls13_signature(
        &self,
        message: &[u8],
        cert: &CertificateDer<'_>,
        dss: &DigitallySignedStruct,
    ) -> Result<HandshakeSignatureValid, rustls::Error> {
        verify_tls13_signature(
            message,
            cert,
            dss,
            &self.0.signature_verification_algorithms,
        )
    }

    fn supported_verify_schemes(&self) -> Vec<SignatureScheme> {
        // What Safari and the others have in common, and no Ed25519.
        vec![SignatureScheme::ECDSA_NISTP256_SHA256]
    }
}

async fn open_with(
    addr: SocketAddr,
    groups: Vec<&'static dyn SupportedKxGroup>,
) -> std::io::Result<TlsStream<TcpStream>> {
    let provider = Arc::new(CryptoProvider {
        kx_groups: groups,
        ..rustls::crypto::aws_lc_rs::default_provider()
    });
    let config = ClientConfig::builder_with_provider(provider.clone())
        .with_protocol_versions(&[&rustls::version::TLS13])
        .unwrap()
        .dangerous()
        .with_custom_certificate_verifier(Arc::new(AnyCertificate(provider)))
        .with_no_client_auth();
    let tcp = TcpStream::connect(addr).await?;
    TlsConnector::from(Arc::new(config))
        .connect(ServerName::from(addr.ip()), tcp)
        .await
}

async fn open(addr: SocketAddr) -> std::io::Result<TlsStream<TcpStream>> {
    open_with(addr, vec![X25519MLKEM768, X25519]).await
}

#[derive(Debug, Default)]
struct Answer {
    status: u16,
    head: String,
    body: Vec<u8>,
}

impl Answer {
    fn header(&self, name: &str) -> Option<&str> {
        self.head.lines().find_map(|l| {
            let (n, v) = l.split_once(':')?;
            n.eq_ignore_ascii_case(name).then(|| v.trim())
        })
    }

    fn text(&self) -> &str {
        std::str::from_utf8(&self.body).unwrap()
    }

    /// The cookie it sets, as a request header.
    fn cookie(&self) -> String {
        let value = self.header("set-cookie").expect("a cookie");
        format!("Cookie: {}\r\n", value.split(';').next().unwrap())
    }
}

/// Sends a request as it is and reads the answer to the end of the connection.
async fn raw(addr: SocketAddr, request: &[u8]) -> Answer {
    timeout(SOON, async {
        let mut tls = open(addr).await.unwrap();
        tls.write_all(request).await.unwrap();
        let mut all = Vec::new();
        let _ = tls.read_to_end(&mut all).await;
        parse(&all)
    })
    .await
    .expect("no answer in time")
}

fn parse(all: &[u8]) -> Answer {
    let Some(end) = all.windows(4).position(|w| w == b"\r\n\r\n") else {
        return Answer::default();
    };
    let head = String::from_utf8(all[..end].to_vec()).unwrap();
    Answer {
        status: head[9..12].parse().unwrap(),
        head,
        body: all[end + 4..].to_vec(),
    }
}

async fn ask(addr: SocketAddr, method: &str, path: &str, headers: &str) -> Answer {
    let request =
        format!("{method} {path} HTTP/1.1\r\nHost: {addr}\r\nConnection: close\r\n{headers}\r\n");
    raw(addr, request.as_bytes()).await
}

async fn enter(addr: SocketAddr, typed: &str, headers: &str) -> Answer {
    let body = format!("code={typed}");
    let request = format!(
        "POST / HTTP/1.1\r\nHost: {addr}\r\nConnection: close\r\n\
         Content-Type: application/x-www-form-urlencoded\r\nContent-Length: {}\r\n{headers}\r\n{body}",
        body.len()
    );
    raw(addr, request.as_bytes()).await
}

impl Share {
    fn link_path(&self) -> String {
        let link = self.server.links().remove(0).link;
        link.strip_prefix(&format!("https://{}", self.addr))
            .unwrap()
            .to_owned()
    }

    /// Opens the link and returns the cookie header.
    async fn cookie(&self) -> String {
        let answer = ask(self.addr, "GET", &self.link_path(), "").await;
        assert_eq!(answer.status, 303);
        answer.cookie()
    }

    async fn next(&mut self) -> ShareEvent {
        timeout(SOON, self.events.recv())
            .await
            .expect("no event in time")
            .expect("events ended")
    }

    /// The next event that is not about progress.
    async fn next_step(&mut self) -> ShareEvent {
        loop {
            let event = self.next().await;
            if !matches!(event, ShareEvent::DownloadProgress { .. }) {
                return event;
            }
        }
    }
}

#[tokio::test]
async fn without_the_code_nothing_is_said() {
    let s = share_two().await;
    let mut pages = HashSet::new();
    for path in ["/", "/f/0", "/f/1", "/f/99", "/all.zip"] {
        for cookie in [
            String::new(),
            format!("Cookie: __Host-way2go={}\r\n", "0".repeat(64)),
            "Cookie: __Host-way2go=xyz\r\n".to_owned(),
        ] {
            let answer = ask(s.addr, "GET", path, &cookie).await;
            assert_eq!(answer.status, if path == "/" { 200 } else { 403 }, "{path}");
            for secret in ["a.txt", "b.bin", "Sarvez", "11 B", "2 files", "684"] {
                assert!(!answer.text().contains(secret), "{path} tells {secret}");
            }
            assert!(!answer.head.contains("a.txt") && !answer.head.contains("etag"));
            pages.insert(answer.body);

            let head = ask(s.addr, "HEAD", path, &cookie).await;
            assert_eq!((head.status, head.body.len()), (answer.status, 0));
        }
    }
    assert_eq!(pages.len(), 1, "every page is the same, whatever exists");
    // What is there for everyone says nothing about this share.
    for (path, status) in [
        ("/style.css", 200),
        ("/icon.svg", 200),
        ("/f/", 403),
        ("/x", 404),
    ] {
        assert_eq!(ask(s.addr, "GET", path, "").await.status, status, "{path}");
    }
    assert_eq!(ask(s.addr, "HEAD", &s.link_path(), "").await.status, 405);
}

#[tokio::test]
async fn the_link_lets_a_browser_in_and_leaves_the_address_bar() {
    let mut s = share_two().await;
    let agent = "User-Agent: Mozilla/5.0 (iPhone; CPU iPhone OS 18_5 like Mac OS X) \
                 AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.5 Safari/604.1\r\n";
    let answer = ask(s.addr, "GET", &s.link_path(), agent).await;
    assert_eq!(answer.status, 303);
    assert_eq!(answer.header("location"), Some("/"));
    let set = answer.header("set-cookie").unwrap();
    let (cookie, rules) = set.split_once("; ").unwrap();
    assert_eq!(cookie.len(), "__Host-way2go=".len() + 64);
    assert_eq!(rules, "Path=/; Secure; HttpOnly; SameSite=Strict");
    let ShareEvent::Opened(visitor) = s.next().await else {
        panic!("no visitor");
    };
    assert_eq!(
        (visitor.browser, visitor.system),
        (Some("Safari"), Some("iPhone"))
    );
    assert!(visitor.quantum_safe);

    let cookie = answer.cookie();
    let page = ask(s.addr, "GET", "/", &cookie).await;
    assert_eq!(page.status, 200);
    for part in ["a.txt", "b.bin", "11 B", "684 KB", "2 files", "/all.zip"] {
        assert!(page.text().contains(part), "{part}");
    }
    assert!(page.text().contains("Files from Sarvez&#39;s &lt;PC&gt;"));
    assert!(page.header("set-cookie").is_none());
    let malay = ask(
        s.addr,
        "GET",
        "/",
        &format!("{cookie}Accept-Language: ms\r\n"),
    )
    .await;
    assert!(malay.text().contains("Fail daripada"));

    // Scanning it again keeps the same visitor, also with an old code.
    let again = ask(s.addr, "GET", "/s/000000000000", &cookie).await;
    assert_eq!(again.status, 303);
    assert!(again.header("set-cookie").is_none());
    assert!(s.events.try_recv().is_err());

    // A second browser gets a session of its own.
    assert_ne!(s.cookie().await, cookie);
}

#[tokio::test]
async fn a_link_on_another_website_still_works() {
    let s = share_two().await;
    let other = "Sec-Fetch-Site: cross-site\r\nSec-Fetch-Mode: navigate\r\n";
    let answer = ask(s.addr, "GET", &s.link_path(), other).await;
    assert_eq!(answer.status, 200);
    assert!(answer.text().contains(r#"http-equiv="refresh""#));
    assert!(!answer.text().contains("a.txt"));
    assert_eq!(
        ask(s.addr, "GET", "/f/0", &answer.cookie()).await.status,
        200
    );

    // But not from inside one, for example as the address of a picture.
    for mode in ["no-cors", "cors", "websocket"] {
        let header = format!("Sec-Fetch-Mode: {mode}\r\n");
        let answer = ask(s.addr, "GET", &s.link_path(), &header).await;
        assert_eq!(answer.status, 403);
        assert!(answer.header("set-cookie").is_none());
    }
    for dest in ["iframe", "frame", "object", "embed"] {
        let header = format!("{other}Sec-Fetch-Dest: {dest}\r\n");
        let answer = ask(s.addr, "GET", &s.link_path(), &header).await;
        assert_eq!(answer.status, 403, "{dest}");
        assert!(answer.header("set-cookie").is_none());
    }
}

#[tokio::test]
async fn a_typed_code_works_however_it_is_written() {
    let s = share_two().await;
    let code = s.server.code().to_owned();
    assert_eq!(code.len(), 14);
    for typed in [
        code.clone(),
        code.to_lowercase().replace('-', "+"),
        code.replace('-', "").replace('0', "O").replace('1', "l"),
        code.replace('-', "%E2%80%93"),
    ] {
        let answer = enter(
            s.addr,
            &typed,
            "Sec-Fetch-Site: same-origin\r\nOrigin: null\r\n",
        )
        .await;
        assert_eq!(answer.status, 303, "{typed}");
        assert_eq!(
            ask(s.addr, "GET", "/f/0", &answer.cookie()).await.status,
            200
        );
    }
    // From somewhere else, or not a form at all.
    let answer = enter(s.addr, &code, "Sec-Fetch-Site: cross-site\r\n").await;
    assert_eq!(answer.status, 403);
    assert!(answer.header("set-cookie").is_none());
    let origin = "Origin: https://example.com\r\n";
    assert_eq!(enter(s.addr, &code, origin).await.status, 403);
    let json = format!(
        "POST / HTTP/1.1\r\nHost: {}\r\nConnection: close\r\nContent-Type: application/json\r\n\
         Content-Length: 2\r\n\r\n{{}}",
        s.addr
    );
    assert_eq!(raw(s.addr, json.as_bytes()).await.status, 415);
    assert_eq!(enter(s.addr, &"0".repeat(5000), "").await.status, 413);
}

#[tokio::test]
async fn guessing_the_code_is_stopped() {
    let mut s = share_two().await;
    // Not a possible code: refused, but not held against anyone.
    for _ in 0..10 {
        let answer = enter(s.addr, "1234", "").await;
        assert_eq!(answer.status, 403);
        assert!(answer.text().contains("role=\"alert\""));
    }
    // Both ways in count together.
    for i in 0..5 {
        let wrong = format!("00000000000{i}");
        let answer = if i % 2 == 0 {
            enter(s.addr, &wrong, "").await
        } else {
            ask(s.addr, "GET", &format!("/s/{wrong}"), "").await
        };
        assert_eq!(answer.status, 403);
        assert!(answer.header("set-cookie").is_none());
    }
    let right = s.server.code().to_owned();
    let locked = enter(s.addr, &right, "").await;
    assert_eq!(
        (locked.status, locked.header("retry-after")),
        (429, Some("60"))
    );
    assert_eq!(ask(s.addr, "GET", &s.link_path(), "").await.status, 429);
    assert!(s.events.try_recv().is_err(), "nobody got in");
}

#[tokio::test]
async fn only_requests_to_our_own_address_are_answered() {
    let s = share_two().await;
    let cookie = s.cookie().await;
    let port = s.addr.port();
    for host in [
        String::new(),
        "Host: evil.example\r\n".into(),
        format!("Host: evil.example:{port}\r\n"),
        format!("Host: localhost:{port}\r\n"),
        "Host: 127.0.0.1\r\n".into(),
        format!("Host: 192.168.1.1:{port}\r\n"),
        format!("Host: 127.0.0.1:{port}\r\nHost: evil.example\r\n"),
    ] {
        let request = format!("GET / HTTP/1.1\r\n{host}Connection: close\r\n{cookie}\r\n");
        let answer = raw(s.addr, request.as_bytes()).await;
        assert!(
            matches!(answer.status, 400 | 421),
            "{host:?}: {}",
            answer.status
        );
        assert!(!answer.text().contains("a.txt"));
    }
    let proxy = format!(
        "GET https://{0}/ HTTP/1.1\r\nHost: {0}\r\nConnection: close\r\n{cookie}\r\n",
        s.addr
    );
    assert_eq!(raw(s.addr, proxy.as_bytes()).await.status, 421);
}

#[tokio::test]
async fn odd_requests_are_refused() {
    let s = share_two().await;
    let cookie = s.cookie().await;
    for method in [
        "PUT", "DELETE", "OPTIONS", "PATCH", "TRACE", "CONNECT", "BREW",
    ] {
        let status = ask(s.addr, method, "/f/0", &cookie).await.status;
        assert!(matches!(status, 400 | 405 | 421), "{method}: {status}");
    }
    assert_eq!(ask(s.addr, "POST", "/f/0", &cookie).await.status, 405);
    assert_eq!(ask(s.addr, "POST", "/all.zip", &cookie).await.status, 405);
    for body in ["Content-Length: 5\r\n", "Transfer-Encoding: chunked\r\n"] {
        let headers = format!("{cookie}{body}");
        assert_eq!(ask(s.addr, "GET", "/f/0", &headers).await.status, 400);
    }
    let long = format!("{cookie}X: {}\r\n", "x".repeat(20_000));
    assert_eq!(ask(s.addr, "GET", "/", &long).await.status, 431);
    let many = cookie.clone() + &"X: y\r\n".repeat(100);
    assert_eq!(ask(s.addr, "GET", "/", &many).await.status, 431);
    for path in [
        "/f/2",
        "/f/00",
        "/f/-1",
        "/f/+1",
        "/f/1/",
        "/f/0x0",
        "/f/%30",
        "/f/../../etc/passwd",
        "/f/18446744073709551616",
        "/etc/passwd",
        "/../a.txt",
        "//f/0",
    ] {
        assert_eq!(
            ask(s.addr, "GET", path, &cookie).await.status,
            404,
            "{path}"
        );
    }
}

#[tokio::test]
async fn every_answer_is_locked_down() {
    let s = share_two().await;
    let cookie = s.cookie().await;
    let answers = [
        ask(s.addr, "GET", "/", "").await,
        ask(s.addr, "GET", "/", &cookie).await,
        ask(s.addr, "GET", "/f/0", &cookie).await,
        ask(s.addr, "GET", "/all.zip", &cookie).await,
        ask(s.addr, "GET", "/nothing", &cookie).await,
        ask(s.addr, "GET", "/style.css", "").await,
        ask(s.addr, "PUT", "/", "").await,
        ask(s.addr, "GET", &s.link_path(), "").await,
        ask(s.addr, "GET", "/s/000000000000", "").await,
        raw(
            s.addr,
            b"GET / HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n",
        )
        .await,
    ];
    for answer in answers {
        for (name, value) in [
            ("x-content-type-options", "nosniff"),
            ("referrer-policy", "no-referrer"),
            ("x-frame-options", "DENY"),
            ("cache-control", "no-store"),
            ("cross-origin-resource-policy", "same-origin"),
            ("cross-origin-opener-policy", "same-origin"),
        ] {
            assert_eq!(answer.header(name), Some(value), "{}", answer.head);
        }
        let policy = answer.header("content-security-policy").unwrap();
        assert!(policy.starts_with("default-src 'none'; "));
        assert!(policy.contains("frame-ancestors 'none'"));
        assert!(!policy.contains("unsafe") && !policy.contains("script-src"));
        assert!(answer.header("server").is_none());
        assert!(answer.header("access-control-allow-origin").is_none());
        // Neither the code nor the address with it comes back.
        assert!(!answer.head.contains("/s/"));
    }
}

#[tokio::test]
async fn files_arrive_whole_and_in_parts() {
    let mut s = share_two().await;
    let cookie = s.cookie().await;
    let want = pattern(700_000);
    let whole = ask(s.addr, "GET", "/f/1", &cookie).await;
    assert_eq!(whole.status, 200);
    assert!(whole.body == want);
    assert_eq!(whole.header("content-length"), Some("700000"));
    assert_eq!(whole.header("accept-ranges"), Some("bytes"));
    assert_eq!(
        whole.header("content-type"),
        Some("application/octet-stream")
    );
    let name = whole.header("content-disposition");
    assert_eq!(name, Some("attachment; filename=\"b.bin\""));
    let tag = whole.header("etag").unwrap().to_owned();
    assert!(tag.starts_with('"'), "a strong one");

    let part = |range: &str, more: &str| {
        let headers = format!("{cookie}Range: {range}\r\n{more}");
        let addr = s.addr;
        async move { ask(addr, "GET", "/f/1", &headers).await }
    };
    let rest = part("bytes=300000-", &format!("If-Range: {tag}\r\n")).await;
    assert_eq!(rest.status, 206);
    assert!(rest.body == want[300_000..]);
    assert_eq!(
        rest.header("content-range"),
        Some("bytes 300000-699999/700000")
    );
    assert_eq!(rest.header("content-length"), Some("400000"));
    let middle = part("bytes=5-9", "").await;
    assert_eq!(middle.body, want[5..10]);
    assert_eq!(part("bytes=-3", "").await.body, want[699_997..]);
    let other = part("bytes=5-9", "If-Range: \"other-1\"\r\n").await;
    assert_eq!((other.status, other.body.len()), (200, 700_000));
    let beyond = part("bytes=700000-", "").await;
    assert_eq!(
        (beyond.status, beyond.header("content-range")),
        (416, Some("bytes */700000"))
    );

    let head = ask(s.addr, "HEAD", "/f/1", &cookie).await;
    assert_eq!((head.status, head.body.len()), (200, 0));
    assert_eq!(head.header("content-length"), Some("700000"));
    assert_eq!(head.header("etag"), Some(tag.as_str()));

    // The app hears of whole downloads, and of the ones that reached the end.
    assert!(matches!(s.next_step().await, ShareEvent::Opened(_)));
    let mut steps = Vec::new();
    for _ in 0..10 {
        steps.push(s.next_step().await);
    }
    assert_eq!(
        steps[..4],
        [
            ShareEvent::DownloadStarted {
                visitor: 0,
                file: Some(1),
                sent: 0,
                size: 700_000
            },
            ShareEvent::DownloadFinished {
                visitor: 0,
                file: Some(1)
            },
            ShareEvent::DownloadStarted {
                visitor: 0,
                file: Some(1),
                sent: 300_000,
                size: 700_000
            },
            ShareEvent::DownloadFinished {
                visitor: 0,
                file: Some(1)
            },
        ]
    );
    assert_eq!(
        steps[5],
        ShareEvent::DownloadStopped {
            visitor: 0,
            file: Some(1)
        }
    );
}

#[tokio::test]
async fn an_empty_file_and_a_single_file_work() {
    let s = share_with(|dir| fs::write(dir.join("empty"), b"").unwrap(), |_| {}).await;
    let cookie = s.cookie().await;
    let answer = ask(s.addr, "GET", "/f/0", &cookie).await;
    assert_eq!((answer.status, answer.body.len()), (200, 0));
    assert_eq!(answer.header("content-length"), Some("0"));
    let part = ask(
        s.addr,
        "GET",
        "/f/0",
        &format!("{cookie}Range: bytes=0-\r\n"),
    )
    .await;
    assert_eq!(part.status, 416);
    // One file needs no ZIP.
    assert_eq!(ask(s.addr, "GET", "/all.zip", &cookie).await.status, 404);
    assert!(
        !ask(s.addr, "GET", "/", &cookie)
            .await
            .text()
            .contains("all.zip")
    );
}

/// One file of a ZIP: its path, its bytes, and whether its checksum follows it.
type ZipEntry = (String, Vec<u8>, bool);

/// Reads a ZIP the way a careful program does, checking that both sets of headers agree.
fn unzip(zip: &[u8]) -> Vec<ZipEntry> {
    let u16_at = |at: usize| usize::from(u16::from_le_bytes([zip[at], zip[at + 1]]));
    let u32_at = |at: usize| u32::from_le_bytes(zip[at..at + 4].try_into().unwrap());
    let size_at = |at: usize| usize::try_from(u32_at(at)).unwrap();
    let end = zip.len() - 22;
    assert_eq!(u32_at(end), 0x0605_4b50);
    let mut at = size_at(end + 16);
    assert_eq!(at + size_at(end + 12), end);
    let mut out = Vec::new();
    for _ in 0..u16_at(end + 10) {
        assert_eq!(u32_at(at), 0x0201_4b50);
        let (flags, method) = (u16_at(at + 8), u16_at(at + 10));
        assert_eq!((flags & (1 << 11), method), (1 << 11, 0));
        let (crc, size) = (u32_at(at + 16), size_at(at + 24));
        assert_eq!(size_at(at + 20), size);
        let name = &zip[at + 46..at + 46 + u16_at(at + 28)];
        let local = size_at(at + 42);
        assert_eq!(u32_at(local), 0x0403_4b50);
        assert_eq!(&zip[local + 30..local + 30 + u16_at(local + 26)], name);
        let data = local + 30 + u16_at(local + 26) + u16_at(local + 28);
        let after = data + size;
        let descriptor = flags & (1 << 3) != 0;
        let crc_at = if descriptor { after + 4 } else { local + 14 };
        if descriptor {
            assert_eq!(u32_at(after), 0x0807_4b50);
            assert_eq!(size_at(after + 12), size);
        } else {
            assert_eq!(size_at(local + 22), size);
        }
        assert_eq!(u32_at(crc_at), crc);
        assert_eq!(crc32fast::hash(&zip[data..after]), crc);
        let name = String::from_utf8(name.to_vec()).unwrap();
        out.push((name, zip[data..after].to_vec(), descriptor));
        at += 46 + u16_at(at + 28) + u16_at(at + 30) + u16_at(at + 32);
    }
    assert_eq!(at, end);
    out
}

fn trip(dir: &Path) {
    let trip = dir.join("Trip");
    fs::create_dir_all(trip.join("Day 1")).unwrap();
    fs::write(trip.join("照片 1.jpg"), pattern(1_400_000)).unwrap();
    fs::write(trip.join("Day 1/notes.txt"), b"sunny").unwrap();
    fs::write(trip.join("Day 1/empty"), b"").unwrap();
    // Large enough for its checksum to come after it.
    fs::write(trip.join("video.mp4"), pattern((64 << 20) + 5)).unwrap();
}

#[tokio::test]
async fn everything_at_once_as_a_zip() {
    let s = share_with(trip, |_| {}).await;
    let cookie = s.cookie().await;
    let zip = ask(s.addr, "GET", "/all.zip", &cookie).await;
    assert_eq!(zip.status, 200);
    let name = zip.header("content-disposition");
    assert_eq!(name, Some("attachment; filename=\"Trip.zip\""));
    let length = zip.header("content-length").unwrap();
    assert_eq!(length.parse::<usize>().unwrap(), zip.body.len());
    let entries = unzip(&zip.body);
    let names: Vec<_> = entries
        .iter()
        .map(|(n, _, last)| (n.as_str(), *last))
        .collect();
    assert_eq!(
        names,
        [
            ("Trip/Day 1/empty", false),
            ("Trip/Day 1/notes.txt", false),
            ("Trip/video.mp4", true),
            ("Trip/照片 1.jpg", false),
        ]
    );
    assert_eq!(entries[1].1, b"sunny");
    assert!(entries[2].1 == pattern((64 << 20) + 5));
    assert!(entries[3].1 == pattern(1_400_000));

    // Carrying on from any place gives the same bytes, also when nothing was read before: a
    // share of the same files that has not worked out any checksum yet.
    let paths = [s.dir.path().join("Trip")];
    let len = zip.body.len();
    let first_header = 30 + "Trip/Day 1/empty".len() + 9;
    for start in [
        1,
        first_header - 1,
        first_header,
        1000,
        40 << 20,
        len - 1_200_000,
        len - 1_450_000,
        len - 100,
        len - 1,
    ] {
        let mut config = ShareConfig::new("PC");
        quiet(&mut config);
        let files = collect_files(&paths).unwrap();
        let (share, _events) = WebShare::start(files, config).await.unwrap();
        let addr = share.local_addr();
        let link = format!("/s/{}", share.code().replace('-', ""));
        let cookie = ask(addr, "GET", &link, "").await.cookie();
        let headers = format!("{cookie}Range: bytes={start}-\r\n");
        let rest = ask(addr, "GET", "/all.zip", &headers).await;
        assert_eq!(rest.status, 206);
        assert!(rest.body == zip.body[start..], "from {start}");
    }
    let headers = format!("{cookie}Range: bytes=10-99\r\n");
    let middle = ask(s.addr, "GET", "/all.zip", &headers).await;
    assert_eq!(middle.body, zip.body[10..100]);
}

#[tokio::test]
async fn nasty_names_stay_harmless() {
    let dir = tempfile::tempdir().unwrap();
    let source = dir.path().join("x");
    fs::write(&source, b"data").unwrap();
    // As they could come from a system with looser rules, or after a mistake elsewhere.
    let names = [
        (None, "\"><img src=x onerror=alert(1)>.html"),
        (None, "line\r\nSet-Cookie: a=b"),
        (None, "photo\u{202E}gpj.exe"),
        (Some("../../etc/"), "passwd"),
        (Some("C:\\Windows/"), "..\\evil.dll"),
        (None, "same"),
        (None, "SAME"),
        (None, "café & <b>.txt"),
    ];
    let files = names
        .iter()
        .map(|(folder, name)| OutgoingFile {
            source: source.clone(),
            name: (*name).into(),
            folder: folder.map(Into::into),
            size: 4,
            modified: None,
        })
        .collect();
    let s = share_files(dir, files, |_| {}).await;
    let cookie = s.cookie().await;
    let page = ask(s.addr, "GET", "/", &cookie).await;
    assert!(!page.text().contains("<img") && !page.text().contains("<b>"));
    assert!(!page.text().contains('\u{202E}'));
    assert!(page.text().contains("photogpj.exe"));
    for (i, want) in [
        (
            0,
            "attachment; filename=\"___img src=x onerror=alert(1)_.html\"",
        ),
        (1, "attachment; filename=\"lineSet-Cookie_ a=b\""),
        (6, "attachment; filename=\"SAME (1)\""),
        (
            7,
            "attachment; filename=\"caf_ & _b_.txt\"; filename*=UTF-8''caf%C3%A9%20&%20_b_.txt",
        ),
    ] {
        let answer = ask(s.addr, "GET", &format!("/f/{i}"), &cookie).await;
        assert_eq!(answer.header("content-disposition"), Some(want));
        assert!(answer.header("set-cookie").is_none());
        assert_eq!(answer.body, b"data");
    }
    let zip = ask(s.addr, "GET", "/all.zip", &cookie).await;
    let paths: Vec<_> = unzip(&zip.body).into_iter().map(|e| e.0).collect();
    assert_eq!(paths[3], "_/_/etc/passwd");
    assert_eq!(paths[4], "C__Windows/.._evil.dll");
    for path in &paths {
        assert!(
            !path.starts_with('/') && !path.contains(['\\', ':', '\n']),
            "{path}"
        );
        assert!(
            path.split('/').all(|p| p != ".." && !p.is_empty()),
            "{path}"
        );
    }
}

#[tokio::test]
async fn a_file_that_changed_is_not_sent() {
    let s = share_two().await;
    let cookie = s.cookie().await;
    fs::write(s.dir.path().join("a.txt"), b"something else").unwrap();
    for path in ["/f/0", "/all.zip"] {
        let answer = ask(s.addr, "GET", path, &cookie).await;
        assert_eq!(answer.status, 410, "{path}");
        assert!(answer.header("content-disposition").is_none());
        assert!(!answer.text().contains(&*s.dir.path().to_string_lossy()));
    }
    // The others are still fine.
    assert_eq!(ask(s.addr, "GET", "/f/1", &cookie).await.status, 200);
}

/// Shares one sparse file of `size` bytes.
async fn share_large(size: u64, adjust: impl FnOnce(&mut ShareConfig)) -> Share {
    let fill = |dir: &Path| {
        let file = fs::File::create(dir.join("large.bin")).unwrap();
        file.set_len(size).unwrap();
    };
    share_with(fill, adjust).await
}

/// Starts a download and reads only its first bytes.
async fn begin(s: &Share, cookie: &str) -> TlsStream<TcpStream> {
    let mut tls = open(s.addr).await.unwrap();
    let request = format!("GET /f/0 HTTP/1.1\r\nHost: {}\r\n{cookie}\r\n", s.addr);
    tls.write_all(request.as_bytes()).await.unwrap();
    let mut first = [0u8; 1000];
    tls.read_exact(&mut first).await.unwrap();
    assert!(first.starts_with(b"HTTP/1.1 200"));
    tls
}

/// Reads to the end and returns how much came.
async fn drain(mut tls: TlsStream<TcpStream>) -> u64 {
    let mut buf = vec![0u8; 1 << 16];
    let mut total = 0;
    while let Ok(n @ 1..) = timeout(SOON, tls.read(&mut buf)).await.unwrap() {
        total += n as u64;
    }
    total
}

#[tokio::test]
async fn a_file_that_shrinks_on_the_way_breaks_off() {
    let size = 200 << 20;
    let mut s = share_large(size, |_| {}).await;
    let cookie = s.cookie().await;
    let tls = begin(&s, &cookie).await;
    fs::File::options()
        .write(true)
        .open(s.dir.path().join("large.bin"))
        .unwrap()
        .set_len(size / 2)
        .unwrap();
    assert!(drain(tls).await < size - 1000);
    s.next_step().await;
    s.next_step().await;
    let stopped = ShareEvent::DownloadStopped {
        visitor: 0,
        file: Some(0),
    };
    assert_eq!(s.next_step().await, stopped);
}

#[tokio::test]
async fn stopping_ends_downloads_and_closes_the_port() {
    let size = 500 << 20;
    let mut s = share_large(size, |_| {}).await;
    let cookie = s.cookie().await;
    let tls = begin(&s, &cookie).await;
    let waiting = open(s.addr).await.unwrap();
    s.next_step().await;
    s.next_step().await;
    s.server.stop();
    assert!(drain(tls).await < size - 1000);
    assert_eq!(drain(waiting).await, 0);
    let last = [s.next_step().await, s.next_step().await];
    assert!(last.contains(&ShareEvent::Ended { idle: false }));
    assert!(last.contains(&ShareEvent::DownloadStopped {
        visitor: 0,
        file: Some(0)
    }));
    assert!(TcpStream::connect(s.addr).await.is_err());
}

#[tokio::test]
async fn an_unused_share_ends_by_itself() {
    let limit = Duration::from_secs(3);
    let mut s = share_large(1000, |c| c.idle_limit = limit).await;
    // Someone who is in keeps it going. Strangers do not.
    let started = tokio::time::Instant::now();
    let cookie = s.cookie().await;
    tokio::time::sleep(limit / 2).await;
    assert_eq!(ask(s.addr, "GET", "/", &cookie).await.status, 200);
    let used = started.elapsed();
    let addr = s.addr;
    let knocking = tokio::spawn(async move {
        while open(addr).await.is_ok() {
            tokio::time::sleep(Duration::from_millis(200)).await;
        }
    });
    s.next_step().await;
    assert_eq!(s.next_step().await, ShareEvent::Ended { idle: true });
    assert!(started.elapsed() >= used + limit * 9 / 10);
    assert!(started.elapsed() < used + limit * 3);
    timeout(SOON, knocking).await.unwrap().unwrap();
}

#[tokio::test]
async fn a_browser_that_stops_reading_is_let_go() {
    let config = |c: &mut ShareConfig| c.stall_timeout = Duration::from_millis(500);
    let mut s = share_large(500 << 20, config).await;
    let cookie = s.cookie().await;
    let _tls = begin(&s, &cookie).await;
    s.next_step().await;
    s.next_step().await;
    let stopped = ShareEvent::DownloadStopped {
        visitor: 0,
        file: Some(0),
    };
    assert_eq!(s.next_step().await, stopped);
}

#[tokio::test]
async fn silent_and_idle_connections_are_closed() {
    let short = Duration::from_millis(500);
    let s = share_large(10, |c| {
        c.handshake_timeout = short;
        c.idle_timeout = short;
    })
    .await;
    let mut buf = [0u8; 16];
    let mut silent = TcpStream::connect(s.addr).await.unwrap();
    assert!(!matches!(
        timeout(SOON, silent.read(&mut buf)).await.unwrap(),
        Ok(1..)
    ));
    // After the handshake, and in the middle of the headers.
    for start in [&b""[..], b"GET / HTTP/1.1\r\nHost: "] {
        let mut tls = open(s.addr).await.unwrap();
        tls.write_all(start).await.unwrap();
        drain(tls).await;
    }
}

#[tokio::test]
async fn strangers_cannot_take_every_place() {
    let s = share_large(10, |c| {
        c.max_connections = 4;
        c.max_connections_per_ip = 3;
        c.handshake_timeout = Duration::from_secs(60);
    })
    .await;
    let mut held = Vec::new();
    for _ in 0..3 {
        held.push(open(s.addr).await.unwrap());
    }
    assert!(open(s.addr).await.is_err(), "one address has a limit");
    drop(held.pop());
    let cookie = loop {
        // The place is free once the server notices.
        if let Ok(tls) = open(s.addr).await {
            drop(tls);
            tokio::time::sleep(Duration::from_millis(100)).await;
            break s.cookie().await;
        }
        tokio::time::sleep(Duration::from_millis(50)).await;
    };
    // Whoever has the code no longer competes with those who do not.
    for _ in 0..3 {
        held.push(open(s.addr).await.unwrap());
    }
    drop(held.pop());
    tokio::time::sleep(Duration::from_millis(200)).await;
    assert_eq!(ask(s.addr, "GET", "/f/0", &cookie).await.status, 200);
}

#[tokio::test]
async fn older_browsers_get_in_without_the_hybrid() {
    let mut s = share_large(10, |_| {}).await;
    let mut tls = open_with(s.addr, vec![X25519]).await.unwrap();
    let request = format!(
        "GET {} HTTP/1.1\r\nHost: {}\r\nConnection: close\r\n\r\n",
        s.link_path(),
        s.addr
    );
    tls.write_all(request.as_bytes()).await.unwrap();
    drain(tls).await;
    let ShareEvent::Opened(visitor) = s.next().await else {
        panic!("no visitor");
    };
    assert!(!visitor.quantum_safe);
    // A browser that has the hybrid but guesses X25519 first is asked again.
    let tls = open_with(s.addr, vec![X25519, X25519MLKEM768])
        .await
        .unwrap();
    let group = tls.get_ref().1.negotiated_key_exchange_group().unwrap();
    assert_eq!(group.name(), rustls::NamedGroup::X25519MLKEM768);
}

#[tokio::test]
async fn an_address_typed_without_https_leads_to_it() {
    let s = share_large(10, |_| {}).await;
    let mut tcp = TcpStream::connect(s.addr).await.unwrap();
    let request = format!(
        "GET {} HTTP/1.1\r\nHost: evil.example\r\n\r\n",
        s.link_path()
    );
    tcp.write_all(request.as_bytes()).await.unwrap();
    let mut all = Vec::new();
    timeout(SOON, tcp.read_to_end(&mut all))
        .await
        .unwrap()
        .unwrap();
    let answer = parse(&all);
    assert_eq!((answer.status, answer.body.len()), (307, 0));
    let location = format!("https://{}/", s.addr);
    assert_eq!(answer.header("location"), Some(location.as_str()));
}

#[tokio::test]
async fn nothing_to_share_is_an_error() {
    let config = ShareConfig::new("PC");
    assert!(WebShare::start(Vec::new(), config).await.is_err());
}
