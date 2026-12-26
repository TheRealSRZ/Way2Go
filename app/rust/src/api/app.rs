//! Facts about this build of the app, and the web pages it can open.

use flutter_rust_bridge::frb;
use way2go_core::link::WebLink;

/// A page of Way2Go's website that the app can open in the user's browser. The addresses are
/// fixed here, so nothing that came from the network can choose one. A link another device sent
/// goes through [`open_web_link`].
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum WebPage {
    /// What changed in each version: <https://way2go.fyi/changelog>.
    Changelog,
}

/// The version of this build, such as `0.3.0`. It comes from this crate's `Cargo.toml`; tests
/// check that it is the same as the version in `pubspec.yaml`.
#[frb(sync)]
#[must_use]
pub fn app_version() -> String {
    env!("CARGO_PKG_VERSION").to_owned()
}

/// Opens a page of Way2Go's website in the default browser on Windows. Returns whether Windows
/// opened it; always false on other systems (Android has its own way, in `WebPages.kt`).
#[must_use]
pub fn open_web_page(page: WebPage) -> bool {
    #[cfg(windows)]
    {
        crate::windows_net::open_address(match page {
            WebPage::Changelog => windows::core::w!("https://way2go.fyi/changelog"),
        })
    }
    #[cfg(not(windows))]
    {
        let _ = page;
        false
    }
}

/// Opens a link from received text in the default browser on Windows, after the user saw its host
/// and asked for it. Returns whether Windows opened it; always false on other systems (Android has
/// its own way, in `TextTools.kt`).
///
/// The address must be one that `ReceivedText::link` gave. It has been through the app since, so
/// everything is checked again here, right before the call.
#[must_use]
pub fn open_web_link(address: String) -> bool {
    let Some(link) = checked_link(&address) else {
        return false;
    };
    #[cfg(windows)]
    {
        crate::windows_net::open_link(&link)
    }
    #[cfg(not(windows))]
    {
        let _ = link;
        false
    }
}

/// The link at `address`, if it is written exactly as [`WebLink`] writes it. Anything else did not
/// come from there.
fn checked_link(address: &str) -> Option<WebLink> {
    WebLink::parse(address).filter(|link| link.address() == address)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_version_is_three_numbers() {
        // The app compares it with the newest release, so it must stay this simple.
        let version = app_version();
        let parts: Vec<_> = version.split('.').collect();
        assert_eq!(parts.len(), 3, "{version}");
        assert!(parts.iter().all(|p| p.parse::<u16>().is_ok()), "{version}");
    }

    #[test]
    #[cfg(not(windows))]
    fn only_windows_opens_pages() {
        assert!(!open_web_page(WebPage::Changelog));
        assert!(!open_web_link("https://way2go.fyi/".into()));
    }

    #[test]
    fn only_checked_links_can_be_opened() {
        for good in ["https://way2go.fyi/", "http://192.168.1.20:8080/a?b=c#d"] {
            assert!(checked_link(good).is_some(), "{good}");
        }
        for bad in [
            "",
            // Fine as text, but not as the checker writes it.
            " https://way2go.fyi/",
            "HTTPS://WAY2GO.FYI/",
            "https://b\u{fc}cher.example/",
            "https://way2go.fyi/a b",
            "https://way2go.fyi/\"-x",
            // Never a web page.
            "way2go.fyi",
            "ms-settings:network",
            "file:///C:/Windows/System32/calc.exe",
            "C:\\Windows\\System32\\calc.exe",
            "\\\\server\\share\\a.exe",
            "javascript:alert(1)",
            "https://way2go.fyi@evil.example/",
        ] {
            assert!(checked_link(bad).is_none(), "{bad}");
        }
    }
}
