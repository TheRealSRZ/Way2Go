//! Facts about this build of the app, and the one web page it can open.

use flutter_rust_bridge::frb;

/// A page of Way2Go's website that the app can open in the user's browser. The addresses are
/// fixed here, so nothing that came from the network can ever choose one.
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
    }
}
