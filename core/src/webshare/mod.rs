//! Sending files to someone who does not have Way2Go: they open a page of this device in their
//! browser and download the files. Nothing can be sent the other way.
//!
//! This is a server of its own, on a port of its own, that exists only while the user shares
//! something. It has nothing in common with the app-to-app channel, and protects less: a browser
//! cannot check who it is talking to, so someone who controls the network could stand in between
//! (see `docs/crypto.md`). What it does do:
//!
//! - TLS 1.3 with the post-quantum hybrid wherever the browser has it ([`tls`]).
//! - A code of 60 random bits, new for every share. It is in the link behind the QR code or typed
//!   by hand, and is swapped for a session cookie. Without one, nothing about the files, their
//!   number or this device is said.
//! - Wrong codes are limited per address and in total, connections come only from nearby
//!   addresses and only so many at once, and every wait has an end.
//! - Requests must be made to this device's own address, which stops websites that point their
//!   name at it (DNS rebinding).
//! - Files are asked for by number. Only what the user picked is ever opened, and only if it is
//!   still the same as when they picked it.

mod files;
mod http;
mod page;
mod send;
mod stall;
mod tls;
mod visitor;
mod zip;

use std::collections::HashMap;
use std::convert::Infallible;
use std::net::{IpAddr, Ipv4Addr, SocketAddr, SocketAddrV4};
use std::sync::{Arc, Mutex, MutexGuard, OnceLock, PoisonError};
use std::time::{Duration, Instant};

use bytes::Bytes;
use hyper::server::conn::http1;
use hyper::service::service_fn;
use hyper_util::rt::{TokioIo, TokioTimer};
use tokio::io::{AsyncReadExt, AsyncWriteExt};
use tokio::net::{TcpListener, TcpStream};
use tokio::sync::{Semaphore, mpsc};
use tokio_rustls::TlsAcceptor;
use tokio_util::sync::CancellationToken;

use self::files::SharedFile;
use self::http::TOKEN_BYTES;
use self::page::{FileList, Language};
use self::stall::StallGuard;
use self::zip::Archive;
use crate::error::{Error, Result};
use crate::net;
use crate::transfer::OutgoingFile;
use crate::transfer::server::{AttemptGuard, HANDSHAKE_TIMEOUT, IDLE_TIMEOUT, Limits};

/// The TCP port a share tries first, next to the one for transfers. Any free port will do, but a
/// fixed one can be named in a firewall rule.
pub const DEFAULT_PORT: u16 = 52021;
/// Default for [`ShareConfig::idle_limit`].
pub const IDLE_LIMIT: Duration = Duration::from_secs(30 * 60);
/// Default for [`ShareConfig::stall_timeout`]. A download the user paused in the browser ends
/// after this too, and carries on where it was once they resume it.
pub const STALL_TIMEOUT: Duration = Duration::from_secs(120);
/// Default for [`ShareConfig::max_connections_per_ip`]. Browsers open up to 6.
pub const MAX_CONNECTIONS_PER_IP: usize = 10;

/// Characters in a code: 12 of 5 bits each.
const CODE_CHARS: usize = 12;
/// Wrong codes from one address before none from there are looked at for a minute.
const MAX_WRONG_CODES: u32 = 5;
/// The same for all addresses together. A device can give itself many addresses, so this is high:
/// otherwise anyone on the network could keep everybody out. Guessing 1,000 of 2^60 codes a minute
/// gets nowhere.
const MAX_GLOBAL_WRONG_CODES: u32 = 1000;
/// Browsers let in at once. The one that was quiet for longest makes room.
const MAX_SESSIONS: usize = 64;
/// Largest request line and headers together.
const MAX_HEADER_BYTES: usize = 16 << 10;
const MAX_HEADERS: usize = 64;
/// How often the share looks whether it has been idle for too long.
const IDLE_CHECK: Duration = Duration::from_secs(1);

/// Settings of a share.
#[derive(Debug, Clone)]
pub struct ShareConfig {
    /// This device's name, shown above the files once someone has the code.
    pub device_name: String,
    /// Address to listen on: all of them, unless testing.
    pub address: Ipv4Addr,
    /// Port to try first. If it is taken, any free one is used.
    pub port: u16,
    /// This device's time zone, in seconds east of UTC, for the times of files in a ZIP.
    pub utc_offset: i32,
    /// The share ends after this long without a download or a page opened by someone who is in.
    pub idle_limit: Duration,
    /// Most connections at once from addresses nobody has entered the code from. Those who have
    /// get as many again, so that strangers cannot take their place.
    pub max_connections: usize,
    /// Most connections at once for one address.
    pub max_connections_per_ip: usize,
    /// Time a new connection has for the TLS handshake.
    pub handshake_timeout: Duration,
    /// A connection that sends no new request for this long after its last answer is closed.
    pub idle_timeout: Duration,
    /// A connection that takes no data for this long is closed.
    pub stall_timeout: Duration,
}

impl ShareConfig {
    /// Default settings for a device called `device_name`.
    #[must_use]
    pub fn new(device_name: impl Into<String>) -> Self {
        Self {
            device_name: device_name.into(),
            address: Ipv4Addr::UNSPECIFIED,
            port: DEFAULT_PORT,
            utc_offset: 0,
            idle_limit: IDLE_LIMIT,
            max_connections: 32,
            max_connections_per_ip: MAX_CONNECTIONS_PER_IP,
            handshake_timeout: HANDSHAKE_TIMEOUT,
            idle_timeout: IDLE_TIMEOUT,
            stall_timeout: STALL_TIMEOUT,
        }
    }
}

/// Something to show the user while they share. Only people who had the code cause any of these,
/// except [`ShareEvent::Ended`].
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum ShareEvent {
    /// Someone entered the code.
    Opened(Visitor),
    /// A download started, or carries on after an interruption.
    DownloadStarted {
        /// [`Visitor::id`].
        visitor: u32,
        /// Which file, by its place in [`WebShare::files`], or `None` for all as a ZIP.
        file: Option<u32>,
        /// Bytes the browser had already.
        sent: u64,
        /// Size of the file or ZIP.
        size: u64,
    },
    /// More of it is on its way. At most a few times a second.
    DownloadProgress {
        /// [`Visitor::id`].
        visitor: u32,
        /// Which file, or `None` for all.
        file: Option<u32>,
        /// Bytes sent, counted from the start of the file.
        sent: u64,
    },
    /// The end of the file was sent. A browser has all of it then, unless it asked for the last
    /// part alone.
    DownloadFinished {
        /// [`Visitor::id`].
        visitor: u32,
        /// Which file, or `None` for all.
        file: Option<u32>,
    },
    /// The browser stopped, paused or lost the connection, or a file changed on this device. It
    /// may come back for the rest.
    DownloadStopped {
        /// [`Visitor::id`].
        visitor: u32,
        /// Which file, or `None` for all.
        file: Option<u32>,
    },
    /// The share is over, and its address no longer answers. Always the last event but for
    /// downloads it cut off.
    Ended {
        /// It had not been used for [`ShareConfig::idle_limit`]. Otherwise this device stopped it.
        idle: bool,
    },
}

/// A browser that was let in.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Visitor {
    /// A number for later events.
    pub id: u32,
    /// Its address.
    pub ip: IpAddr,
    /// What browser it says it is, such as "Safari", if that is a known one.
    pub browser: Option<&'static str>,
    /// What it says it runs on, such as "iPhone", if that is known.
    pub system: Option<&'static str>,
    /// Whether its connection is safe from someone who records it today and has a quantum
    /// computer later.
    pub quantum_safe: bool,
}

/// One address a share can be opened at.
#[derive(Clone, PartialEq, Eq)]
pub struct ShareLink {
    /// Network interface name, such as `wlan0` or `Wi-Fi`.
    pub interface: String,
    /// This device's address on it.
    pub ip: Ipv4Addr,
    /// The address to type, such as `https://192.168.1.20:52021`.
    pub address: String,
    /// The address with the code in it, for a QR code. Whoever has it can download the files.
    pub link: String,
}

impl std::fmt::Debug for ShareLink {
    /// Leaves out the link, which holds the code.
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("ShareLink")
            .field("interface", &self.interface)
            .field("address", &self.address)
            .finish_non_exhaustive()
    }
}

/// A running share. Dropping it stops it.
pub struct WebShare {
    local_addr: SocketAddr,
    state: Arc<State>,
    shutdown: CancellationToken,
}

impl std::fmt::Debug for WebShare {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("WebShare")
            .field("local_addr", &self.local_addr)
            .finish_non_exhaustive()
    }
}

impl Drop for WebShare {
    fn drop(&mut self) {
        self.stop();
    }
}

impl WebShare {
    /// Starts sharing `files` (see [`crate::transfer::collect_files`]). Must be called inside a
    /// Tokio runtime.
    pub async fn start(
        files: Vec<OutgoingFile>,
        config: ShareConfig,
    ) -> Result<(Self, mpsc::UnboundedReceiver<ShareEvent>)> {
        let (events, event_rx) = mpsc::unbounded_channel();
        let device = crate::device::clean_name(&config.device_name);
        let utc_offset = config.utc_offset;
        let state = tokio::task::spawn_blocking(move || {
            State::new(files::prepare(files)?, &device, utc_offset, events)
        })
        .await
        .map_err(|e| Error::Io(e.into()))??;
        let state = Arc::new(state);

        let listener = match TcpListener::bind((config.address, config.port)).await {
            Ok(listener) => listener,
            Err(_) if config.port != 0 => TcpListener::bind((config.address, 0)).await?,
            Err(e) => return Err(e.into()),
        };
        let local_addr = listener.local_addr()?;
        let addresses: Vec<_> = addresses(local_addr)
            .into_iter()
            .map(|(_, ip)| ip)
            .collect();
        let acceptor = TlsAcceptor::from(tls::server_config(&addresses)?);
        let shutdown = CancellationToken::new();
        tokio::spawn(accept_loop(
            listener,
            acceptor,
            state.clone(),
            config,
            shutdown.clone(),
        ));
        Ok((
            Self {
                local_addr,
                state,
                shutdown,
            },
            event_rx,
        ))
    }

    /// The address actually bound.
    #[must_use]
    pub fn local_addr(&self) -> SocketAddr {
        self.local_addr
    }

    /// The code, as `XXXX-XXXX-XXXX`.
    #[must_use]
    #[allow(clippy::misnamed_getters)] // The other one is without dashes, for comparing.
    pub fn code(&self) -> &str {
        &self.state.shown_code
    }

    /// Where the share can be opened right now, one for each network this device is on.
    #[must_use]
    pub fn links(&self) -> Vec<ShareLink> {
        addresses(self.local_addr)
            .into_iter()
            .map(|(interface, ip)| {
                let address = format!("https://{}", SocketAddrV4::new(ip, self.local_addr.port()));
                ShareLink {
                    interface,
                    ip,
                    link: format!("{address}/s/{}", self.state.code),
                    address,
                }
            })
            .collect()
    }

    /// Folder (empty or ending with `/`), name and size of each file, as the browser sees them.
    pub fn files(&self) -> impl Iterator<Item = (&str, &str, u64)> {
        self.state
            .files
            .iter()
            .map(|f| (f.folder.as_str(), f.name.as_str(), f.size))
    }

    /// Ends the share now, along with downloads that are running.
    pub fn stop(&self) {
        self.shutdown.cancel();
    }
}

/// This device's addresses that a share listening on `bound` can be reached at.
fn addresses(bound: SocketAddr) -> Vec<(String, Ipv4Addr)> {
    match bound.ip() {
        IpAddr::V4(ip) if !ip.is_unspecified() => vec![(String::new(), ip)],
        _ => net::lan_ipv4_interfaces()
            .into_iter()
            .map(|i| (i.name, i.ip))
            .collect(),
    }
}

/// What someone who tried a code gets.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Attempt {
    Right,
    Wrong,
    /// Not even looked at, after too many wrong ones.
    Locked,
}

struct State {
    /// Without dashes, as it is compared.
    code: String,
    shown_code: String,
    /// Random, and part of every `ETag`, so that a browser never glues parts of two shares
    /// together.
    tag: String,
    files: Arc<Vec<SharedFile>>,
    /// Everything as one ZIP, if there is more than one file.
    archive: Option<Archive>,
    archive_name: String,
    list: FileList,
    /// The page with the list, once for each language it was asked for in.
    list_pages: [OnceLock<Bytes>; 3],
    guard: Mutex<AttemptGuard>,
    sessions: Mutex<Sessions>,
    events: mpsc::UnboundedSender<ShareEvent>,
    last_used: Mutex<Instant>,
}

#[derive(Default)]
struct Sessions {
    list: Vec<Session>,
    next_visitor: u32,
}

struct Session {
    token: [u8; TOKEN_BYTES],
    visitor: u32,
    ip: IpAddr,
    last_used: Instant,
}

fn lock<T>(mutex: &Mutex<T>) -> MutexGuard<'_, T> {
    mutex.lock().unwrap_or_else(PoisonError::into_inner)
}

fn random<const N: usize>() -> Result<[u8; N]> {
    let mut bytes = [0u8; N];
    aws_lc_rs::rand::fill(&mut bytes)?;
    Ok(bytes)
}

impl State {
    fn new(
        files: Vec<SharedFile>,
        device: &str,
        utc_offset: i32,
        events: mpsc::UnboundedSender<ShareEvent>,
    ) -> Result<Self> {
        let shown_code = crate::sas::format_code(&random::<8>()?);
        Ok(Self {
            code: shown_code.replace('-', ""),
            shown_code,
            tag: crate::identity::hex_encode(&random::<8>()?),
            archive: (files.len() > 1).then(|| Archive::new(&files, utc_offset)),
            archive_name: archive_name(&files),
            list: FileList::new(device, &files),
            list_pages: Default::default(),
            files: Arc::new(files),
            guard: Mutex::new(AttemptGuard::new(MAX_WRONG_CODES, MAX_GLOBAL_WRONG_CODES)),
            sessions: Mutex::default(),
            events,
            last_used: Mutex::new(Instant::now()),
        })
    }

    /// The page with the list of files.
    fn list_page(&self, language: Language) -> Bytes {
        self.list_pages[language as usize]
            .get_or_init(|| page::file_list(language, &self.list).into())
            .clone()
    }

    fn emit(&self, event: ShareEvent) {
        let _ = self.events.send(event);
    }

    /// Notes that someone who is in did something.
    fn touch(&self) {
        *lock(&self.last_used) = Instant::now();
    }

    /// Checks a code from `ip`. `None` is something that cannot be a code: refused, but not held
    /// against anyone.
    fn try_code(&self, ip: IpAddr, code: Option<&str>) -> Attempt {
        let mut guard = lock(&self.guard);
        let now = Instant::now();
        if guard.locked(ip, now) {
            return Attempt::Locked;
        }
        match code {
            Some(code) if crate::transfer::server::equal_secret(code, &self.code) => {
                guard.succeeded(ip);
                Attempt::Right
            }
            Some(_) => {
                guard.count(ip, now);
                Attempt::Wrong
            }
            None => Attempt::Wrong,
        }
    }

    /// Lets a browser in and returns the token for its cookie.
    fn add_session(
        &self,
        client: &Client,
        browser: Option<&'static str>,
        system: Option<&'static str>,
    ) -> [u8; TOKEN_BYTES] {
        // Only fails if the system has no randomness, and then TLS would not have worked either.
        let token = random().expect("system random generator failed");
        let id = {
            let mut sessions = lock(&self.sessions);
            if sessions.list.len() >= MAX_SESSIONS
                && let Some(oldest) =
                    (0..sessions.list.len()).min_by_key(|&i| sessions.list[i].last_used)
            {
                sessions.list.swap_remove(oldest);
            }
            let visitor = sessions.next_visitor;
            sessions.next_visitor = visitor.wrapping_add(1);
            sessions.list.push(Session {
                token,
                visitor,
                ip: client.ip,
                last_used: Instant::now(),
            });
            visitor
        };
        self.touch();
        self.emit(ShareEvent::Opened(Visitor {
            id,
            ip: client.ip,
            browser,
            system,
            quantum_safe: client.quantum_safe,
        }));
        token
    }

    /// The visitor a session token belongs to. Looks at every session, whether or not one fits,
    /// and compares in constant time.
    fn find_session(&self, token: &[u8; TOKEN_BYTES]) -> Option<u32> {
        let mut found = None;
        for session in &mut lock(&self.sessions).list {
            if aws_lc_rs::constant_time::verify_slices_are_equal(&session.token, token).is_ok() {
                session.last_used = Instant::now();
                found = Some(session.visitor);
            }
        }
        if found.is_some() {
            self.touch();
        }
        found
    }

    /// Whether someone at `ip` has entered the code.
    fn knows(&self, ip: IpAddr) -> bool {
        lock(&self.sessions).list.iter().any(|s| s.ip == ip)
    }
}

/// `Trip.zip` if everything is in the folder `Trip`, otherwise `Way2Go.zip`.
fn archive_name(files: &[SharedFile]) -> String {
    let top = |f: &SharedFile| f.folder.split_once('/').map(|(top, _)| top.to_owned());
    let first = files.first().and_then(top);
    match first {
        Some(name) if files.iter().all(|f| top(f).as_deref() == Some(&name)) => {
            format!("{name}.zip")
        }
        _ => "Way2Go.zip".to_owned(),
    }
}

/// One connection from a browser.
struct Client {
    ip: IpAddr,
    /// This device's address on it, which is the only `Host` that requests may name.
    host: String,
    quantum_safe: bool,
}

fn limits(config: &ShareConfig) -> Limits {
    Limits {
        total: Arc::new(Semaphore::new(config.max_connections.max(1))),
        per_ip: Arc::new(Mutex::new(HashMap::new())),
        max_per_ip: config.max_connections_per_ip.max(1),
        handshake: config.handshake_timeout,
        idle: config.idle_timeout,
    }
}

async fn accept_loop(
    listener: TcpListener,
    acceptor: TlsAcceptor,
    state: Arc<State>,
    config: ShareConfig,
    shutdown: CancellationToken,
) {
    let strangers = limits(&config);
    let guests = limits(&config);
    let config = Arc::new(config);
    let mut check = tokio::time::interval(IDLE_CHECK);
    let idle = loop {
        let accepted = tokio::select! {
            () = shutdown.cancelled() => break false,
            _ = check.tick() => {
                if lock(&state.last_used).elapsed() >= config.idle_limit {
                    break true;
                }
                continue;
            }
            accepted = listener.accept() => accepted,
        };
        let Ok((tcp, remote)) = accepted else {
            // Usually "too many open files"; back off briefly instead of spinning.
            tokio::time::sleep(Duration::from_millis(50)).await;
            continue;
        };
        let ip = remote.ip();
        // Nobody on the internet learns that there is anything here.
        if !net::is_nearby(ip) {
            continue;
        }
        let pool = if state.knows(ip) { &guests } else { &strangers };
        let Some(slot) = pool.take(ip) else {
            continue;
        };
        let Ok(permit) = pool.total.clone().try_acquire_owned() else {
            continue;
        };
        let (acceptor, state) = (acceptor.clone(), state.clone());
        let (config, shutdown) = (config.clone(), shutdown.clone());
        tokio::spawn(async move {
            tokio::select! {
                () = shutdown.cancelled() => {}
                _ = serve_connection(tcp, ip, acceptor, state, &config) => {}
            }
            drop(permit);
            drop(slot);
        });
    };
    // Also ends connections and downloads when the time is up.
    shutdown.cancel();
    drop(listener);
    state.emit(ShareEvent::Ended { idle });
}

async fn serve_connection(
    tcp: TcpStream,
    ip: IpAddr,
    acceptor: TlsAcceptor,
    state: Arc<State>,
    config: &ShareConfig,
) -> Result<()> {
    tcp.set_nodelay(true)?;
    let host = tcp.local_addr()?.to_string();
    let accept = async {
        // The first byte of every TLS connection.
        const HANDSHAKE: u8 = 22;
        let mut first = [0u8; 1];
        if tcp.peek(&mut first).await? == 0 {
            return Ok(None);
        }
        if first[0] != HANDSHAKE {
            point_to_https(tcp, &host).await?;
            return Ok(None);
        }
        let tls = acceptor
            .accept(StallGuard::new(tcp, config.stall_timeout))
            .await?;
        Ok::<_, std::io::Error>(Some(tls))
    };
    let Some(tls) = tokio::time::timeout(config.handshake_timeout, accept).await?? else {
        return Ok(());
    };
    let client = Arc::new(Client {
        ip,
        host,
        quantum_safe: tls::is_quantum_safe(tls.get_ref().1),
    });
    let service = service_fn(move |req| {
        let (state, client) = (state.clone(), client.clone());
        async move { Ok::<_, Infallible>(http::answer(&state, &client, req).await) }
    });
    // This timer runs whenever hyper waits for a request, so it bounds both slow headers and the
    // quiet between two requests.
    http1::Builder::new()
        .timer(TokioTimer::new())
        .header_read_timeout(config.idle_timeout)
        .max_header_size(MAX_HEADER_BYTES)
        .max_headers(MAX_HEADERS)
        .serve_connection(TokioIo::new(tls), service)
        .await?;
    Ok(())
}

/// Answers a browser that came without TLS, because someone typed the address without `https://`,
/// by sending it to the right address. What it asked for is not looked at.
async fn point_to_https(mut tcp: TcpStream, host: &str) -> std::io::Result<()> {
    // Read what is there: closing with unread data would reset the connection before the browser
    // has seen the answer.
    let mut seen = [0u8; 4096];
    let _ = tcp.read(&mut seen).await?;
    let answer = format!(
        "HTTP/1.1 307 Temporary Redirect\r\nLocation: https://{host}/\r\n\
         Cache-Control: no-store\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
    );
    tcp.write_all(answer.as_bytes()).await?;
    tcp.shutdown().await
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_folder_names_its_zip() {
        let dir = tempfile::tempdir().unwrap();
        let source = dir.path().join("a.txt");
        std::fs::write(&source, b"x").unwrap();
        let name = |folders: &[&str]| {
            let files = folders
                .iter()
                .map(|folder| OutgoingFile {
                    source: source.clone(),
                    name: "a.txt".into(),
                    folder: Some((*folder).to_owned()),
                    size: 1,
                    modified: None,
                })
                .collect();
            archive_name(&files::prepare(files).unwrap())
        };
        assert_eq!(name(&["Trip/", "Trip/Day 1/"]), "Trip.zip");
        assert_eq!(name(&["Trip/", "Other/"]), "Way2Go.zip");
        assert_eq!(name(&["Trip/", ""]), "Way2Go.zip");
        assert_eq!(name(&["", ""]), "Way2Go.zip");
    }
}
