//! Sharing files with someone who has only a browser, exposed to Dart as `BrowserShare`.

use std::path::PathBuf;
use std::sync::{Arc, Mutex, PoisonError};

use flutter_rust_bridge::frb;
use tokio::runtime::Handle;
use tokio::sync::mpsc::UnboundedReceiver;
use way2go_core::transfer::collect_files;
use way2go_core::webshare::{ShareConfig, ShareEvent, WebShare};

use crate::api::types::{FileRisk, TransferFile};
use crate::frb_generated::StreamSink;

/// A page on this device where a browser can download files, from [`BrowserShare::start`] until
/// [`BrowserShare::stop`]. Dropping it stops it too.
#[frb(opaque)]
pub struct BrowserShare {
    inner: Arc<WebShare>,
    runtime: Handle,
    /// Taken by the first [`BrowserShare::events`].
    events: Mutex<Option<UnboundedReceiver<ShareEvent>>>,
}

impl Drop for BrowserShare {
    fn drop(&mut self) {
        self.inner.stop();
    }
}

/// One address the page can be opened at.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct BrowserShareLink {
    /// Network interface name, such as `wlan0` or `Wi-Fi`.
    pub interface_name: String,
    /// The address to type, such as `https://192.168.1.20:52021`.
    pub address: String,
    /// The address with the code in it, to show as a QR code.
    pub link: String,
}

/// Something that happened to a share.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum BrowserShareEvent {
    /// Someone entered the code.
    Opened {
        /// A number for later events.
        visitor: u32,
        /// Its address.
        ip: String,
        /// What browser it seems to be, such as "Safari". One of a few fixed names.
        browser: Option<String>,
        /// What it seems to run on, such as "iPhone". One of a few fixed names.
        system: Option<String>,
        /// Whether its connection also protects against a future quantum computer.
        quantum_safe: bool,
    },
    /// A download started, or carries on after an interruption.
    Started {
        /// Who is downloading.
        visitor: u32,
        /// Which file, by its place in the list, or `None` for all of them as a ZIP.
        file: Option<u32>,
        /// Bytes that were there already.
        sent: u64,
        /// Size of the file or ZIP.
        size: u64,
    },
    /// More of it was sent.
    Progress {
        /// Who is downloading.
        visitor: u32,
        /// Which file, or `None` for all.
        file: Option<u32>,
        /// Bytes sent so far.
        sent: u64,
    },
    /// All of it was sent.
    Finished {
        /// Who was downloading.
        visitor: u32,
        /// Which file, or `None` for all.
        file: Option<u32>,
    },
    /// The browser stopped or lost the connection. It may come back for the rest.
    Stopped {
        /// Who was downloading.
        visitor: u32,
        /// Which file, or `None` for all.
        file: Option<u32>,
    },
    /// The share is over.
    Ended {
        /// Nobody had used it for half an hour. Otherwise it was stopped here.
        idle: bool,
    },
}

impl BrowserShare {
    /// Starts sharing files and folders. `utc_offset` is this device's time zone in seconds, for
    /// the times of files in a ZIP.
    pub async fn start(
        paths: Vec<String>,
        device_name: String,
        utc_offset: i32,
    ) -> anyhow::Result<BrowserShare> {
        let mut config = ShareConfig::new(device_name);
        config.utc_offset = utc_offset;
        Self::start_with(paths, config).await
    }

    async fn start_with(paths: Vec<String>, config: ShareConfig) -> anyhow::Result<BrowserShare> {
        let paths: Vec<PathBuf> = paths.into_iter().map(PathBuf::from).collect();
        let files = tokio::task::spawn_blocking(move || collect_files(&paths)).await??;
        let (share, events) = WebShare::start(files, config).await?;
        Ok(Self {
            inner: Arc::new(share),
            runtime: Handle::current(),
            events: Mutex::new(Some(events)),
        })
    }

    /// The code to type in the browser, as `XXXX-XXXX-XXXX`.
    #[frb(sync, getter)]
    pub fn code(&self) -> String {
        self.inner.code().to_owned()
    }

    /// The files, in the order their numbers refer to.
    #[frb(sync)]
    pub fn files(&self) -> Vec<TransferFile> {
        self.inner
            .files()
            .enumerate()
            .map(|(i, (folder, name, size))| TransferFile {
                id: i.to_string(),
                name: name.to_owned(),
                folder: (!folder.is_empty()).then(|| folder.to_owned()),
                size,
                risk: FileRisk::of(name),
            })
            .collect()
    }

    /// One address for each network this device is on now.
    #[frb(sync)]
    pub fn links(&self) -> Vec<BrowserShareLink> {
        self.inner
            .links()
            .into_iter()
            .map(|l| BrowserShareLink {
                interface_name: l.interface,
                address: l.address,
                link: l.link,
            })
            .collect()
    }

    /// Streams what happens, ending after `Ended`. Call once.
    pub fn events(&self, sink: StreamSink<BrowserShareEvent>) {
        self.listen(move |event| sink.add(event).is_ok());
    }

    /// Ends the share and its downloads.
    #[frb(sync)]
    pub fn stop(&self) {
        self.inner.stop();
    }

    /// Hands every event to `emit`, and stops the share once that says that nobody is listening:
    /// nothing is shared without a screen that shows it.
    fn listen(&self, emit: impl Fn(BrowserShareEvent) -> bool + Send + 'static) {
        let events = self
            .events
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .take();
        let Some(mut events) = events else {
            return;
        };
        let share = self.inner.clone();
        self.runtime.spawn(async move {
            while let Some(event) = events.recv().await {
                let ended = matches!(event, ShareEvent::Ended { .. });
                if !emit(event.into()) {
                    share.stop();
                }
                if ended {
                    return;
                }
            }
        });
    }
}

impl From<ShareEvent> for BrowserShareEvent {
    fn from(event: ShareEvent) -> Self {
        match event {
            ShareEvent::Opened(v) => Self::Opened {
                visitor: v.id,
                ip: v.ip.to_string(),
                browser: v.browser.map(str::to_owned),
                system: v.system.map(str::to_owned),
                quantum_safe: v.quantum_safe,
            },
            ShareEvent::DownloadStarted {
                visitor,
                file,
                sent,
                size,
            } => Self::Started {
                visitor,
                file,
                sent,
                size,
            },
            ShareEvent::DownloadProgress {
                visitor,
                file,
                sent,
            } => Self::Progress {
                visitor,
                file,
                sent,
            },
            ShareEvent::DownloadFinished { visitor, file } => Self::Finished { visitor, file },
            ShareEvent::DownloadStopped { visitor, file } => Self::Stopped { visitor, file },
            ShareEvent::Ended { idle } => Self::Ended { idle },
        }
    }
}

#[cfg(test)]
mod tests {
    use std::net::Ipv4Addr;
    use std::sync::atomic::{AtomicBool, Ordering};
    use std::time::Duration;

    use tokio::net::TcpStream;
    use tokio::sync::mpsc::unbounded_channel;
    use tokio::time::timeout;

    use super::*;

    async fn share(dir: &std::path::Path) -> BrowserShare {
        std::fs::create_dir(dir.join("Trip")).unwrap();
        std::fs::write(dir.join("Trip/a.txt"), b"hello").unwrap();
        std::fs::write(dir.join("b.txt"), b"hi").unwrap();
        let mut config = ShareConfig::new("PC");
        config.address = Ipv4Addr::LOCALHOST;
        config.port = 0;
        let paths = ["Trip", "b.txt"].map(|p| dir.join(p).display().to_string());
        BrowserShare::start_with(paths.to_vec(), config)
            .await
            .unwrap()
    }

    #[tokio::test]
    async fn a_share_is_described_and_stops() {
        let dir = tempfile::tempdir().unwrap();
        let share = share(dir.path()).await;
        let files = share.files();
        assert_eq!(
            (files[0].id.as_str(), files[0].name.as_str()),
            ("0", "a.txt")
        );
        assert_eq!(files[0].folder.as_deref(), Some("Trip/"));
        assert_eq!((files[1].folder.as_deref(), files[1].size), (None, 2));
        let link = share.links().remove(0);
        let code = share.code().replace('-', "");
        assert_eq!(link.link, format!("{}/s/{code}", link.address));

        let (tx, mut rx) = unbounded_channel();
        share.listen(move |e| tx.send(e).is_ok());
        share.stop();
        let ended = timeout(Duration::from_secs(10), rx.recv()).await.unwrap();
        assert_eq!(ended, Some(BrowserShareEvent::Ended { idle: false }));
        assert_eq!(rx.recv().await, None, "the stream ends with it");
        assert!(TcpStream::connect(share.inner.local_addr()).await.is_err());
    }

    #[tokio::test]
    async fn a_share_nobody_listens_to_stops() {
        let dir = tempfile::tempdir().unwrap();
        let share = share(dir.path()).await;
        let heard = Arc::new(AtomicBool::new(false));
        let gone = heard.clone();
        share.listen(move |_| {
            gone.store(true, Ordering::Relaxed);
            false
        });
        // Dropping stops it as well, so the check is on the listener's side: it hears of the end.
        drop(share);
        timeout(Duration::from_secs(10), async {
            while !heard.load(Ordering::Relaxed) {
                tokio::time::sleep(Duration::from_millis(20)).await;
            }
        })
        .await
        .unwrap();
    }

    #[tokio::test]
    async fn missing_files_are_an_error() {
        let config = ShareConfig::new("PC");
        let share = BrowserShare::start_with(vec!["/no/such/file".into()], config).await;
        assert!(share.is_err());
    }
}
