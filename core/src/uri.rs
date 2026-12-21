//! The pairing link shown as a QR code: `way2go://<ipv4>:<port>/<fingerprint>`.
//!
//! Scanning it gives the sender the receiver's address and its full 256-bit fingerprint, so the
//! very first connection is already pinned and needs no verification code.

use std::net::{SocketAddr, SocketAddrV4};
use std::str::FromStr;

use crate::error::{Error, Result};
use crate::identity::Fingerprint;

/// URI scheme of pairing links.
pub const SCHEME: &str = "way2go";

/// A parsed pairing link.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct PairingUri {
    /// Receiver address.
    pub addr: SocketAddrV4,
    /// Receiver fingerprint, to pin.
    pub fingerprint: Fingerprint,
}

impl PairingUri {
    /// The socket address, ready for [`crate::transfer::connect`].
    #[must_use]
    pub fn socket_addr(&self) -> SocketAddr {
        SocketAddr::V4(self.addr)
    }
}

impl std::fmt::Display for PairingUri {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(f, "{SCHEME}://{}/{}", self.addr, self.fingerprint.to_hex())
    }
}

impl FromStr for PairingUri {
    type Err = Error;

    fn from_str(s: &str) -> Result<Self> {
        let bad = || Error::Protocol("not a Way2Go pairing link".into());
        let rest = s
            .trim()
            .strip_prefix(SCHEME)
            .and_then(|r| r.strip_prefix("://"))
            .ok_or_else(bad)?;
        let (addr, fingerprint) = rest.split_once('/').ok_or_else(bad)?;
        let fingerprint = fingerprint.strip_suffix('/').unwrap_or(fingerprint);
        let addr: SocketAddrV4 = addr.parse().map_err(|_| bad())?;
        if !is_device_address(addr) {
            return Err(bad());
        }
        Ok(Self {
            addr,
            fingerprint: Fingerprint::from_hex(&fingerprint.to_ascii_lowercase())
                .map_err(|_| bad())?,
        })
    }
}

/// A link must name one device: not port 0, nor an unspecified, broadcast or multicast address,
/// which a crafted QR code could otherwise use to make the app connect somewhere odd.
fn is_device_address(addr: SocketAddrV4) -> bool {
    let ip = addr.ip();
    addr.port() != 0 && !ip.is_unspecified() && !ip.is_broadcast() && !ip.is_multicast()
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::identity::Identity;

    #[test]
    fn round_trip() {
        let fingerprint = Identity::generate().unwrap().fingerprint();
        let uri = PairingUri {
            addr: "192.168.137.1:52020".parse().unwrap(),
            fingerprint,
        };
        let text = uri.to_string();
        assert!(text.starts_with("way2go://192.168.137.1:52020/"));
        assert_eq!(text.parse::<PairingUri>().unwrap(), uri);
        assert_eq!(
            text.to_uppercase()
                .replace("WAY2GO", "way2go")
                .parse::<PairingUri>()
                .unwrap(),
            uri
        );
    }

    #[test]
    fn rejects_bad_links() {
        for bad in [
            "",
            "https://192.168.1.2:52020/abcd",
            "way2go://192.168.1.2:52020",
            "way2go://192.168.1.2/00",
            "way2go://not-an-ip:52020/00",
            "way2go://192.168.1.2:52020/xyz",
            "way2go://192.168.1.2:0/0000000000000000000000000000000000000000000000000000000000000000",
            "way2go://0.0.0.0:52020/0000000000000000000000000000000000000000000000000000000000000000",
            "way2go://255.255.255.255:52020/0000000000000000000000000000000000000000000000000000000000000000",
            "way2go://239.255.42.99:52020/0000000000000000000000000000000000000000000000000000000000000000",
            "way2go://192.168.1.2:52020/+000000000000000000000000000000000000000000000000000000000000000",
        ] {
            assert!(bad.parse::<PairingUri>().is_err(), "accepted {bad:?}");
        }
    }
}
