//! `way2go-cli share`: files for someone who has only a browser.

use std::net::Ipv4Addr;
use std::path::PathBuf;

use anyhow::{Context, Result};
use way2go_core::transfer::collect_files;
use way2go_core::webshare::{ShareConfig, ShareEvent, Visitor, WebShare};

use crate::bytes;

/// Shares `paths` until Ctrl+C, or until nobody has used the share for a while.
pub(crate) async fn run(
    name: &str,
    paths: Vec<PathBuf>,
    port: u16,
    address: Option<Ipv4Addr>,
) -> Result<()> {
    let mut config = ShareConfig::new(name);
    config.port = port;
    if let Some(address) = address {
        config.address = address;
    }
    let files = tokio::task::spawn_blocking(move || collect_files(&paths))
        .await?
        .context("could not read the files")?;
    let (share, mut events) = WebShare::start(files, config)
        .await
        .context("could not start sharing")?;
    let names: Vec<String> = share.files().map(|(_, name, _)| name.to_owned()).collect();
    let total = share.files().map(|(_, _, size)| size).sum();
    println!("Sharing {} file(s), {}", names.len(), bytes(total));
    for link in share.links() {
        println!("  {:<12} {}", link.interface, link.address);
        println!("  {:<12} {}", "with code", link.link);
    }
    println!("Code: {}", share.code());
    println!(
        "The browser will warn that it cannot check who runs this page. Anyone with the code can \
         download these files.\nPress Ctrl+C to stop.\n"
    );
    loop {
        let event = tokio::select! {
            _ = tokio::signal::ctrl_c() => return Ok(()),
            event = events.recv() => event,
        };
        let what = |file: Option<u32>| {
            file.and_then(|i| names.get(usize::try_from(i).ok()?))
                .map_or("everything", String::as_str)
        };
        match event {
            None | Some(ShareEvent::Ended { .. }) => {
                println!("Sharing ended.");
                return Ok(());
            }
            Some(ShareEvent::Opened(visitor)) => println!("{}", describe(&visitor)),
            Some(ShareEvent::DownloadStarted {
                visitor,
                file,
                sent,
                size,
            }) => println!(
                "#{visitor} downloads {} from {} of {}",
                what(file),
                bytes(sent),
                bytes(size)
            ),
            Some(ShareEvent::DownloadProgress { .. }) => {}
            Some(ShareEvent::DownloadFinished { visitor, file }) => {
                println!("#{visitor} finished {}", what(file));
            }
            Some(ShareEvent::DownloadStopped { visitor, file }) => {
                println!("#{visitor} stopped {}", what(file));
            }
        }
    }
}

fn describe(visitor: &Visitor) -> String {
    format!(
        "#{} opened the page: {} on {} at {}, {}",
        visitor.id,
        visitor.browser.unwrap_or("unknown browser"),
        visitor.system.unwrap_or("unknown system"),
        visitor.ip,
        if visitor.quantum_safe {
            "with post-quantum key exchange"
        } else {
            "without post-quantum key exchange"
        }
    )
}
