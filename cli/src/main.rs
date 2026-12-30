//! `way2go-cli`: a small command-line Way2Go for testing discovery and transfers between PCs
//! before the apps have screens. It speaks exactly the same protocol as the apps.
//!
//! ```text
//! way2go-cli receive --dir ./inbox        # on PC A
//! way2go-cli discover                     # on PC B: lists PC A
//! way2go-cli send "PC A" photo.jpg Trip/  # on PC B
//! way2go-cli share photo.jpg Trip/        # for a browser on any other device
//! ```

mod share;

use std::collections::HashSet;
use std::io::Write as _;
use std::net::{IpAddr, Ipv4Addr, SocketAddr, SocketAddrV4};
use std::path::{Path, PathBuf};
use std::sync::Arc;
use std::time::{Duration, Instant};

use anyhow::{Context, Result, anyhow, bail};
use clap::{Parser, Subcommand};
use tokio::sync::mpsc;
use tokio_util::sync::CancellationToken;
use way2go_core::discovery::DEFAULT_PORT;
use way2go_core::plain_text::readable;
use way2go_core::transfer::{IncomingOffer, OutgoingFile, collect_files};
use way2go_core::uri::PairingUri;
use way2go_core::{
    CodeConfirmation, DeviceInfo, DeviceType, Discovery, DiscoveryConfig, DiscoveryEvent,
    Fingerprint, Identity, Receiver, ReceiverConfig, ReceiverEvent, Recipient, SendEvent,
    SendOptions, net, send_files,
};

#[derive(Parser)]
#[command(
    version,
    about = "Way2Go from the command line: post-quantum file transfer on your LAN"
)]
struct Cli {
    /// Folder that holds this device's identity. Defaults to a per-user config folder.
    #[arg(long, global = true, env = "WAY2GO_HOME")]
    home: Option<PathBuf>,
    /// Device name others see. Defaults to the computer name.
    #[arg(long, global = true)]
    name: Option<String>,
    #[command(subcommand)]
    command: Command,
}

#[derive(Subcommand)]
enum Command {
    /// Shows this device's fingerprint.
    Id,
    /// Waits for files and asks before accepting each transfer.
    Receive {
        /// Folder to save files in.
        #[arg(long, default_value = "Way2Go")]
        dir: PathBuf,
        /// Port for discovery (UDP) and transfers (TCP).
        #[arg(long, default_value_t = DEFAULT_PORT)]
        port: u16,
        /// Require senders to know this PIN.
        #[arg(long)]
        pin: Option<String>,
        /// Accept every transfer without asking (for scripted tests only).
        #[arg(long)]
        yes: bool,
        /// Stay hidden: announce nothing, and answer only the device with this fingerprint (64 hex
        /// characters, as its own `way2go-cli id` shows). Can be given more than once. That
        /// device needs this one's address or link, because it will not find it by itself.
        #[arg(long, value_name = "FINGERPRINT")]
        visible_to: Vec<String>,
    },
    /// Lists Way2Go devices on the network.
    Discover {
        /// How long to listen.
        #[arg(long, default_value_t = 6)]
        seconds: u64,
        /// Discovery port.
        #[arg(long, default_value_t = DEFAULT_PORT)]
        port: u16,
    },
    /// Probes every address in your /24 subnets, for networks that block discovery.
    Scan {
        /// Transfer port to probe.
        #[arg(long, default_value_t = DEFAULT_PORT)]
        port: u16,
    },
    /// Sends files or folders to a device. Asks you to compare the verification code first, unless
    /// a `way2go://` link or `--expect` says which device it must be.
    Send {
        /// A device name from `discover`, an IP address (`192.168.1.20` or `192.168.1.20:52020`)
        /// or a `way2go://` pairing link.
        target: String,
        /// Files and folders to send.
        #[arg(required = true)]
        paths: Vec<PathBuf>,
        /// The receiver's PIN, if it set one.
        #[arg(long)]
        pin: Option<String>,
        /// Refuse to send unless the receiver proves this fingerprint (64 hex characters, as its
        /// own `way2go-cli id` shows). Replaces comparing the verification code.
        #[arg(long)]
        expect: Option<String>,
    },
    /// Shares files or folders with someone who has no Way2Go: they open the link in a browser on
    /// the same network. Weaker than `send`, because a browser cannot check who it talks to.
    Share {
        /// Files and folders to share.
        #[arg(required = true)]
        paths: Vec<PathBuf>,
        /// Port to try first.
        #[arg(long, default_value_t = way2go_core::webshare::DEFAULT_PORT)]
        port: u16,
        /// Listen only on this address, such as 127.0.0.1 for tests.
        #[arg(long)]
        address: Option<Ipv4Addr>,
    },
}

#[tokio::main]
async fn main() -> Result<()> {
    let cli = Cli::parse();
    if let Command::Share {
        paths,
        port,
        address,
    } = cli.command
    {
        // Browsers cannot check this device's identity, so it is not even loaded.
        let name = cli.name.unwrap_or_else(computer_name);
        return share::run(&name, paths, port, address).await;
    }
    let home = cli.home.clone().unwrap_or_else(default_home);
    let identity = Arc::new(load_or_create_identity(&home)?);
    let device = DeviceInfo::new(
        &cli.name.clone().unwrap_or_else(computer_name),
        DeviceType::Desktop,
    );
    match cli.command {
        Command::Id => {
            println!("Name:        {}", device.name);
            println!("Fingerprint: {}", identity.fingerprint().to_hex());
            println!("Identity:    {}", identity_path(&home).display());
            Ok(())
        }
        Command::Receive {
            dir,
            port,
            pin,
            yes,
            visible_to,
        } => {
            let visible_to = visible_to
                .iter()
                .map(|hex| Fingerprint::from_hex(hex))
                .collect::<Result<HashSet<_>, _>>()
                .context("--visible-to needs a fingerprint of 64 hex characters")?;
            let mut config = ReceiverConfig::new(device, dir);
            config.pin = pin;
            config.visible_to = (!visible_to.is_empty()).then_some(visible_to);
            receive(identity, config, port, yes).await
        }
        Command::Discover { seconds, port } => {
            let peers = discover(&identity, &device, port, Duration::from_secs(seconds)).await?;
            if peers.is_empty() {
                println!("No devices found. Try `way2go-cli scan`, or check the firewall.");
            }
            for peer in peers {
                println!(
                    "{:<24} {:<21} {}",
                    peer.name,
                    peer.addr,
                    short(&peer.fingerprint)
                );
            }
            Ok(())
        }
        Command::Scan { port } => {
            for iface in net::lan_ipv4_interfaces() {
                match net::scan_hosts(iface.ip, iface.prefix_len) {
                    Ok(hosts) => println!(
                        "Scanning {} addresses near {} on {}...",
                        hosts.len(),
                        iface.ip,
                        iface.name
                    ),
                    Err(e) => println!("Skipping {}: {e}", iface.name),
                }
            }
            let targets = way2go_core::scan::lan_scan_targets(port);
            let hits = way2go_core::scan::scan(
                &identity,
                targets,
                way2go_core::scan::DEFAULT_PER_HOST,
                way2go_core::scan::MAX_CONCURRENCY,
            )
            .await;
            if hits.is_empty() {
                println!("No devices found.");
            }
            for hit in hits {
                println!(
                    "{:<24} {:<21} {}",
                    hit.info.device.name,
                    hit.addr,
                    short(&hit.fingerprint)
                );
            }
            Ok(())
        }
        Command::Send {
            target,
            paths,
            pin,
            expect,
        } => send(identity, device, &target, &paths, pin, expect.as_deref()).await,
        Command::Share { .. } => unreachable!("handled above"),
    }
}

async fn receive(
    identity: Arc<Identity>,
    config: ReceiverConfig,
    port: u16,
    yes: bool,
) -> Result<()> {
    let (device, dir) = (config.device.clone(), config.save_dir.clone());
    let hidden = config.visible_to.is_some();
    let (receiver, mut events) = Receiver::bind(
        identity.clone(),
        config,
        SocketAddr::from((Ipv4Addr::UNSPECIFIED, port)),
    )
    .await
    .with_context(|| format!("could not listen on TCP port {port}"))?;
    let (_discovery, _found) = Discovery::start(
        &identity,
        &device,
        receiver.local_addr().port(),
        DiscoveryConfig {
            port,
            hidden,
            ..DiscoveryConfig::default()
        },
    )
    .with_context(|| format!("could not listen on UDP port {port}"))?;

    print_receiving(identity.fingerprint(), &device, &dir, port, hidden);

    let mut progress = Progress::default();
    loop {
        let event = tokio::select! {
            _ = tokio::signal::ctrl_c() => return Ok(()),
            event = events.recv() => event.ok_or_else(|| anyhow!("receiver stopped"))?,
        };
        match event {
            ReceiverEvent::Verifying {
                peer,
                verification_code,
                sender,
                ..
            } => {
                println!(
                    "\n\"{}\" ({}) wants to send you something.",
                    sender.name,
                    short(&peer)
                );
                println!("Verification code: {verification_code}");
                println!(
                    "Waiting for the sender to confirm that its screen shows the same code..."
                );
            }
            ReceiverEvent::Offer(offer) => {
                print_offer(&offer);
                progress = Progress::new(offer.total_size());
                // Nobody is ever verified here, so every sender counts as a stranger: `accept`, not
                // `accept_trusted`.
                if !offer.enough_space {
                    offer.decline();
                    println!("Declined: there is not enough free space for these files.");
                } else if yes || ask("Accept? [y/N] ").await {
                    offer.accept();
                } else {
                    offer.decline();
                    println!("Declined.");
                }
            }
            ReceiverEvent::TextReceived { text, .. } => print_text(text.as_str()),
            ReceiverEvent::Progress {
                file_id, received, ..
            } => progress.update(&file_id, received),
            ReceiverEvent::FileReceived {
                path,
                already_there,
                ..
            } => {
                progress.clear_line();
                print_saved(&path, already_there);
            }
            ReceiverEvent::Interrupted { file_id, .. } => {
                progress.clear_line();
                println!("Connection lost during file {file_id}; waiting for the sender.");
            }
            ReceiverEvent::Resumed { file_id, .. } => {
                progress.clear_line();
                println!("The sender is back; resuming file {file_id}.");
            }
            ReceiverEvent::FileFailed { file_id, error, .. } => {
                progress.clear_line();
                println!("File {file_id} failed: {error}");
            }
            ReceiverEvent::Finished { .. } => {
                progress.clear_line();
                println!("Transfer finished: {}\n", progress.summary());
            }
            ReceiverEvent::Cancelled { by_peer, .. } => {
                progress.clear_line();
                let who = if by_peer { "the sender" } else { "this device" };
                println!("Transfer cancelled by {who}.\n");
            }
        }
    }
}

fn print_saved(path: &Path, already_there: bool) {
    let what = if already_there {
        "Already there:"
    } else {
        "Saved"
    };
    println!("{what} {}", path.display());
}

/// Says who is receiving, where to, and how to reach this device.
fn print_receiving(
    fingerprint: Fingerprint,
    device: &DeviceInfo,
    dir: &Path,
    port: u16,
    hidden: bool,
) {
    println!("Receiving as \"{}\" into {}", device.name, dir.display());
    println!("Fingerprint: {}", fingerprint.to_hex());
    for iface in net::lan_ipv4_interfaces() {
        let link = PairingUri {
            addr: SocketAddrV4::new(iface.ip, port),
            fingerprint,
        };
        println!("  {:<12} {link}", iface.name);
    }
    if hidden {
        println!("Hidden from every device but those given with --visible-to.");
    }
    println!("Press Ctrl+C to stop.\n");
}

/// Prints received text without what could disguise it or steer the terminal.
fn print_text(text: &str) {
    let shown = readable(text);
    println!("\n{}\n", shown.text);
    if shown.hidden > 0 {
        println!("({} hidden character(s) left out)\n", shown.hidden);
    }
}

fn print_offer(offer: &IncomingOffer) {
    if let Some(chars) = offer.text_chars {
        println!(
            "\n\"{}\" ({}) wants to send text, {chars} character(s).",
            offer.sender.name,
            short(&offer.peer)
        );
        println!(
            "Verification code: {}  (must match the sender's screen)",
            offer.verification_code
        );
        return;
    }
    println!(
        "\n\"{}\" ({}) wants to send {} file(s), {}:",
        offer.sender.name,
        short(&offer.peer),
        offer.files.len(),
        bytes(offer.total_size())
    );
    for file in offer.files.iter().take(20) {
        let folder = file.path.as_deref().unwrap_or("");
        println!("  {folder}{}  ({})", file.name, bytes(file.size));
    }
    if offer.files.len() > 20 {
        println!("  ... and {} more", offer.files.len() - 20);
    }
    println!(
        "Verification code: {}  (must match the sender's screen)",
        offer.verification_code
    );
}

async fn discover(
    identity: &Arc<Identity>,
    device: &DeviceInfo,
    port: u16,
    wait: Duration,
) -> Result<Vec<way2go_core::Peer>> {
    // Port 0 for the advertised transfer port: this device is only looking.
    let (discovery, mut events) = Discovery::start(
        identity,
        device,
        0,
        DiscoveryConfig {
            port,
            announce_interval: Duration::from_secs(2),
            ..DiscoveryConfig::default()
        },
    )
    .with_context(|| format!("could not listen on UDP port {port}"))?;
    let deadline = tokio::time::sleep(wait);
    tokio::pin!(deadline);
    loop {
        tokio::select! {
            () = &mut deadline => break,
            event = events.recv() => {
                if let Some(DiscoveryEvent::Incompatible { addr, name, version }) = event {
                    println!("{name} at {addr} speaks protocol v{version}; update Way2Go to reach it.");
                }
            }
        }
    }
    Ok(discovery.peers())
}

/// Who to send to.
struct Target {
    addr: SocketAddr,
    /// What a link or the user says the receiver must prove.
    verified: Option<Fingerprint>,
    /// What discovery says, which proves nothing.
    listed: Option<Fingerprint>,
}

async fn find(
    identity: &Arc<Identity>,
    device: &DeviceInfo,
    target: &str,
    expect: Option<&str>,
) -> Result<Target> {
    let mut verified = expect.map(Fingerprint::from_hex).transpose()?;
    let mut listed = None;
    let addr = if let Ok(link) = target.parse::<PairingUri>() {
        if verified.is_some_and(|expected| expected != link.fingerprint) {
            bail!("the link is for another device than --expect says");
        }
        verified = Some(link.fingerprint);
        link.socket_addr()
    } else if let Ok(addr) = target.parse::<SocketAddr>() {
        addr
    } else if let Ok(ip) = target.parse::<IpAddr>() {
        SocketAddr::new(ip, DEFAULT_PORT)
    } else {
        println!("Looking for \"{target}\"...");
        let peers = discover(identity, device, DEFAULT_PORT, Duration::from_secs(4)).await?;
        let wanted = target.to_lowercase();
        let peer = peers
            .into_iter()
            .find(|p| {
                p.name.to_lowercase() == wanted || p.fingerprint.to_hex().starts_with(&wanted)
            })
            .ok_or_else(|| anyhow!("no device called \"{target}\" found; try its IP address"))?;
        listed = Some(peer.fingerprint);
        peer.addr
    };
    Ok(Target {
        addr,
        verified,
        listed,
    })
}

async fn send(
    identity: Arc<Identity>,
    device: DeviceInfo,
    target: &str,
    paths: &[PathBuf],
    pin: Option<String>,
    expect: Option<&str>,
) -> Result<()> {
    let Target {
        addr,
        verified,
        listed,
    } = find(&identity, &device, target, expect).await?;
    let confirmation = CodeConfirmation::new();
    let compares_code = verified.is_none();
    let recipient = match verified {
        Some(fingerprint) => Recipient::Verified(fingerprint),
        None => Recipient::Unverified {
            listed,
            confirmation: confirmation.clone(),
        },
    };

    let files = collect_files(paths)?;
    if files.is_empty() {
        bail!("nothing to send");
    }
    let total: u64 = files.iter().map(|f| f.size).sum();
    let listed = files.clone();
    let mut options = SendOptions::new(device);
    options.pin = pin;

    let cancel = CancellationToken::new();
    let (tx, mut events) = mpsc::unbounded_channel();
    let task = tokio::spawn(send_files(
        identity,
        addr,
        recipient,
        files,
        options,
        tx,
        cancel.clone(),
    ));
    println!("Connecting to {addr}...");
    let mut progress = Progress::new(total);
    let mut sent_files = 0;
    let mut there_files = 0;
    loop {
        tokio::select! {
            _ = tokio::signal::ctrl_c() => cancel.cancel(),
            event = events.recv() => match event {
                Some(SendEvent::ConfirmCode(peer)) => {
                    println!("Verification code: {}", peer.verification_code);
                    // On the side, so that Ctrl+C and the receiver declining still work.
                    let (confirmation, cancel) = (confirmation.clone(), cancel.clone());
                    tokio::spawn(async move {
                        if ask("Does the receiver's screen show exactly this code? [y/N] ").await {
                            confirmation.confirm();
                        } else {
                            cancel.cancel();
                        }
                    });
                }
                Some(SendEvent::Connected(peer)) => {
                    println!("Secure connection (TLS 1.3, X25519MLKEM768, ML-DSA-65) to {}", short(&peer.peer_fingerprint));
                    if !compares_code {
                        println!("Verification code: {}  (must match the receiver's screen)", peer.verification_code);
                    }
                    println!("Waiting for the receiver to accept...");
                }
                Some(SendEvent::Accepted { .. }) => println!("Accepted, sending {} in {} file(s).", bytes(total), listed.len()),
                Some(SendEvent::Progress { file_id, sent, .. }) => progress.update(&file_id, sent),
                Some(SendEvent::FileSent { file_id, already_there: true }) => {
                    there_files += 1;
                    progress.leave_out(&listed, &file_id);
                }
                Some(SendEvent::FileSent { .. }) => sent_files += 1,
                Some(SendEvent::Reconnecting { file_id, attempt }) => {
                    progress.clear_line();
                    println!("Connection lost during file {file_id}; reconnecting to resume (attempt {attempt})...");
                }
                None => break,
            },
        }
    }
    progress.clear_line();
    match task.await? {
        Ok(_) => {
            println!(
                "Sent {sent_files} file(s), {there_files} already there: {}",
                progress.summary()
            );
            Ok(())
        }
        Err(e) => Err(e.into()),
    }
}

/// Combined progress line for all files of a transfer.
#[derive(Default)]
struct Progress {
    total: u64,
    per_file: std::collections::HashMap<String, u64>,
    started: Option<Instant>,
    last_print: Option<Instant>,
}

impl Progress {
    fn new(total: u64) -> Self {
        Self {
            total,
            ..Self::default()
        }
    }

    fn done(&self) -> u64 {
        self.per_file.values().sum()
    }

    fn update(&mut self, file_id: &str, bytes_so_far: u64) {
        let now = Instant::now();
        let started = *self.started.get_or_insert(now);
        self.per_file.insert(file_id.to_owned(), bytes_so_far);
        if self
            .last_print
            .is_some_and(|t| now.duration_since(t) < Duration::from_millis(250))
        {
            return;
        }
        self.last_print = Some(now);
        let done = self.done();
        let secs = now.duration_since(started).as_secs_f64().max(0.001);
        let pct = if self.total == 0 {
            100.0
        } else {
            ratio(done, self.total) * 100.0
        };
        print!(
            "\r  {pct:5.1}%  {} of {}  {}/s   ",
            bytes(done),
            bytes(self.total),
            bytes(per_second(done, secs))
        );
        let _ = std::io::stdout().flush();
    }

    /// Names a file that the receiver has already, and takes it off the total, so that it counts
    /// neither as progress nor as speed. File ids are the places in `files`, from 1.
    fn leave_out(&mut self, files: &[OutgoingFile], file_id: &str) {
        let place = file_id.parse().ok().and_then(|id: usize| id.checked_sub(1));
        if let Some(file) = place.and_then(|place| files.get(place)) {
            self.total = self.total.saturating_sub(file.size);
            self.clear_line();
            let folder = file.folder.as_deref().unwrap_or("");
            println!("Already there: {folder}{}", file.name);
        }
    }

    fn clear_line(&mut self) {
        if self.last_print.take().is_some() {
            print!("\r{:60}\r", "");
        }
    }

    fn summary(&self) -> String {
        let secs = self
            .started
            .map_or(0.0, |s| s.elapsed().as_secs_f64())
            .max(0.001);
        format!(
            "{} in {secs:.1} s ({}/s)",
            bytes(self.done()),
            bytes(per_second(self.done(), secs))
        )
    }
}

#[allow(clippy::cast_precision_loss)] // Display only.
fn ratio(a: u64, b: u64) -> f64 {
    a as f64 / b as f64
}

#[allow(
    clippy::cast_precision_loss,
    clippy::cast_possible_truncation,
    clippy::cast_sign_loss
)]
fn per_second(bytes: u64, secs: f64) -> u64 {
    (bytes as f64 / secs) as u64
}

#[allow(clippy::cast_precision_loss)] // Display only.
fn bytes(n: u64) -> String {
    const UNITS: [&str; 5] = ["B", "KB", "MB", "GB", "TB"];
    let mut value = n as f64;
    let mut unit = 0;
    while value >= 1000.0 && unit < UNITS.len() - 1 {
        value /= 1000.0;
        unit += 1;
    }
    if unit == 0 {
        format!("{n} B")
    } else {
        format!("{value:.1} {}", UNITS[unit])
    }
}

fn short(fp: &Fingerprint) -> String {
    let hex = fp.to_hex();
    format!("{}…{}", &hex[..8], &hex[56..])
}

async fn ask(question: &str) -> bool {
    print!("{question}");
    let _ = std::io::stdout().flush();
    let (answer, answered) = tokio::sync::oneshot::channel();
    // A plain thread: unlike a Tokio blocking task, it does not keep the program from ending
    // while it still waits for a line.
    std::thread::spawn(move || {
        let mut line = String::new();
        let yes = std::io::stdin().read_line(&mut line).is_ok()
            && matches!(line.trim().to_lowercase().as_str(), "y" | "yes");
        let _ = answer.send(yes);
    });
    answered.await.unwrap_or(false)
}

fn computer_name() -> String {
    std::env::var("COMPUTERNAME")
        .or_else(|_| std::env::var("HOSTNAME"))
        .ok()
        .or_else(|| std::fs::read_to_string("/etc/hostname").ok())
        .map(|n| n.trim().to_owned())
        .filter(|n| !n.is_empty())
        .unwrap_or_else(|| "Way2Go CLI".to_owned())
}

fn default_home() -> PathBuf {
    if let Some(appdata) = std::env::var_os("APPDATA") {
        return PathBuf::from(appdata).join("Way2Go-cli");
    }
    if let Some(config) = std::env::var_os("XDG_CONFIG_HOME") {
        return PathBuf::from(config).join("way2go-cli");
    }
    std::env::var_os("HOME").map_or_else(
        || PathBuf::from(".way2go-cli"),
        |home| PathBuf::from(home).join(".config").join("way2go-cli"),
    )
}

fn identity_path(home: &Path) -> PathBuf {
    home.join("identity.key")
}

/// Loads the identity, creating one on first run. The CLI is a test tool and stores the key
/// unencrypted (owner-only on Unix); the apps keep it in Android Keystore or Windows DPAPI.
fn load_or_create_identity(home: &Path) -> Result<Identity> {
    let path = identity_path(home);
    if let Ok(bytes) = std::fs::read(&path) {
        return Identity::from_secret_bytes(&bytes)
            .with_context(|| format!("{} is damaged", path.display()));
    }
    std::fs::create_dir_all(home)?;
    let identity = Identity::generate()?;
    let mut options = std::fs::OpenOptions::new();
    options.write(true).create_new(true);
    #[cfg(unix)]
    std::os::unix::fs::OpenOptionsExt::mode(&mut options, 0o600);
    let secret = identity.to_secret_bytes()?;
    options
        .open(&path)
        .and_then(|mut f| f.write_all(&secret))
        .with_context(|| format!("could not save {}", path.display()))?;
    Ok(identity)
}
