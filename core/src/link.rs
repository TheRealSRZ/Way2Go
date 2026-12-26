//! Deciding whether a text from another device is a web link that may be offered for opening, and
//! which computer it really leads to.
//!
//! Strict on purpose: a link that is refused can still be copied, while one that is accepted ends
//! up in the user's browser, on Windows through `ShellExecuteW`. So the address is taken apart
//! here, checked, and put together again from the checked parts, in plain ASCII. The host the user
//! is shown is the host in the address that opens, letter by letter.

use std::net::{Ipv4Addr, Ipv6Addr};

use unicode_normalization::UnicodeNormalization;
use unicode_normalization::char::is_combining_mark;

use crate::plain_text::is_hidden;

/// Longest address that is opened, in bytes. Windows and older browsers stop at about 2,083.
pub const MAX_LINK_BYTES: usize = 2048;
/// Longest host name, and longest part of one, that DNS allows.
const MAX_HOST: usize = 253;
const MAX_LABEL: usize = 63;

/// A web address that passed every check in [`WebLink::parse`]. There is no other way to make
/// one, so code that opens a `WebLink` cannot be handed anything else.
#[derive(Clone, PartialEq, Eq)]
pub struct WebLink {
    address: String,
    host_at: usize,
    host_len: usize,
}

/// Only the length: a link can hold a secret, such as a sign-in token.
impl std::fmt::Debug for WebLink {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("WebLink")
            .field("bytes", &self.address.len())
            .finish_non_exhaustive()
    }
}

impl WebLink {
    /// Reads `text` as one `http://` or `https://` address and nothing else, white space around it
    /// aside. Returns `None` for anything that is not, or that could mislead:
    ///
    /// - another scheme, no scheme, or not exactly `//` behind it;
    /// - a user name (`https://bank.example@evil.example/`), however it is written;
    /// - white space, control, hidden or direction-changing characters, or a backslash, which
    ///   browsers read as `/`;
    /// - a host that is not a plain name, a four-part IPv4 address or an IPv6 address: numbers such
    ///   as `http://2130706433/` or `http://0x7f.1/` that browsers turn into an address, too;
    /// - more than [`MAX_LINK_BYTES`].
    #[must_use]
    pub fn parse(text: &str) -> Option<Self> {
        let text = text.trim();
        if text.len() > MAX_LINK_BYTES
            || text
                .chars()
                .any(|c| c.is_whitespace() || c.is_control() || c == '\\' || is_hidden(c))
        {
            return None;
        }
        let (scheme, rest) = text.split_once("://")?;
        let scheme = ["https", "http"]
            .into_iter()
            .find(|s| scheme.eq_ignore_ascii_case(s))?;
        let end = rest.find(['/', '?', '#']).unwrap_or(rest.len());
        let (authority, rest) = rest.split_at(end);
        let host = checked_host(authority)?;

        let mut address = format!("{scheme}://");
        let host_at = address.len();
        address.push_str(&host);
        if !rest.starts_with('/') {
            address.push('/');
        }
        push_encoded(&mut address, rest);
        (address.len() <= MAX_LINK_BYTES).then_some(Self {
            address,
            host_at,
            host_len: host.len(),
        })
    }

    /// The address to open: ASCII without spaces, quotes or other characters a command line or a
    /// shell gives a meaning.
    #[must_use]
    pub fn address(&self) -> &str {
        &self.address
    }

    /// The host as it stands in [`WebLink::address`], with the port if it has one. International
    /// names are in their `xn--` form, so a look-alike letter cannot pass for another.
    #[must_use]
    pub fn host(&self) -> &str {
        &self.address[self.host_at..self.host_at + self.host_len]
    }
}

/// The host and port of `authority`, checked and in ASCII.
fn checked_host(authority: &str) -> Option<String> {
    if let Some(rest) = authority.strip_prefix('[') {
        let (ip, port) = rest.split_once(']')?;
        let ip: Ipv6Addr = ip.parse().ok()?;
        return Some(format!("[{ip}]{}", checked_port(port)?));
    }
    // A user name would leave an `@` in the host or the port, neither of which allows it.
    let (name, port) = match authority.find(':') {
        Some(at) => authority.split_at(at),
        None => (authority, ""),
    };
    let port = checked_port(port)?;
    // As browsers do, so that full-width letters and capitals lead where the user is told. Case
    // can undo the normal form, so it is made last as well. Letter by letter, because a whole
    // word would get a final sigma where browsers leave the usual one.
    let name: String = name.nfkc().flat_map(char::to_lowercase).nfkc().collect();
    let labels: Vec<&str> = name.split('.').collect();
    let last = labels.last()?;
    let looks_numeric = last.bytes().all(|b| b.is_ascii_digit())
        || last
            .strip_prefix("0x")
            .is_some_and(|hex| hex.bytes().all(|b| b.is_ascii_hexdigit()));
    let host = if looks_numeric {
        // Browsers read such a name as an IPv4 address in one of many spellings. Only the usual
        // one is accepted; the parser refuses leading zeros and other lengths.
        name.parse::<Ipv4Addr>().ok()?.to_string()
    } else {
        let mut host = String::with_capacity(name.len());
        for (i, label) in labels.iter().enumerate() {
            if i > 0 {
                host.push('.');
            }
            push_label(&mut host, label)?;
        }
        host
    };
    (host.len() <= MAX_HOST).then(|| host + &port)
}

/// `:8080` without leading zeros, or nothing if there is no port.
fn checked_port(port: &str) -> Option<String> {
    if port.is_empty() {
        return Some(String::new());
    }
    let digits = port.strip_prefix(':')?;
    if digits.is_empty() || digits.len() > 5 || !digits.bytes().all(|b| b.is_ascii_digit()) {
        return None;
    }
    let number: u16 = digits.parse().ok()?;
    (number != 0).then(|| format!(":{number}"))
}

/// Adds one part of a host name to `host`, in its `xn--` form if it is not plain ASCII.
fn push_label(host: &mut String, label: &str) -> Option<()> {
    let allowed = |c: char| {
        c.is_ascii_alphanumeric()
            || c == '-'
            || (!c.is_ascii() && (c.is_alphanumeric() || is_combining_mark(c)))
    };
    let starts_badly = label
        .chars()
        .next()
        .is_none_or(|c| c == '-' || is_combining_mark(c));
    if starts_badly || label.ends_with('-') || !label.chars().all(allowed) {
        return None;
    }
    let start = host.len();
    if label.is_ascii() {
        host.push_str(label);
    } else {
        // Encoding takes time with the square of the length, and none this long can fit.
        if label.chars().count() > MAX_LABEL {
            return None;
        }
        host.push_str("xn--");
        push_punycode(host, label)?;
    }
    (host.len() - start <= MAX_LABEL).then_some(())
}

/// Punycode, RFC 3492 section 6.3.
fn push_punycode(out: &mut String, label: &str) -> Option<()> {
    const BASE: u32 = 36;
    const T_MIN: u32 = 1;
    const T_MAX: u32 = 26;
    const DAMP: u32 = 700;
    const SKEW: u32 = 38;
    // a to z are 0 to 25, then come the digits.
    let digit = |d: u32| match u8::try_from(d) {
        Ok(d @ 0..26) => Some(char::from(b'a' + d)),
        Ok(d @ 26..36) => Some(char::from(b'0' + d - 26)),
        _ => None,
    };

    let chars: Vec<u32> = label.chars().map(u32::from).collect();
    out.extend(label.chars().filter(char::is_ascii));
    let basic = u32::try_from(label.bytes().filter(u8::is_ascii).count()).ok()?;
    if basic > 0 {
        out.push('-');
    }
    let length = u32::try_from(chars.len()).ok()?;
    let (mut n, mut delta, mut bias, mut handled) = (128u32, 0u32, 72u32, basic);
    while handled < length {
        let next = chars.iter().copied().filter(|c| *c >= n).min()?;
        delta = delta.checked_add((next - n).checked_mul(handled + 1)?)?;
        n = next;
        for &c in &chars {
            if c < n {
                delta = delta.checked_add(1)?;
            }
            if c != n {
                continue;
            }
            let mut q = delta;
            let mut k = BASE;
            loop {
                let t = k.saturating_sub(bias).clamp(T_MIN, T_MAX);
                if q < t {
                    break;
                }
                out.push(digit(t + (q - t) % (BASE - t))?);
                q = (q - t) / (BASE - t);
                k += BASE;
            }
            out.push(digit(q)?);
            // Section 6.1, bias adaptation.
            let mut d = if handled == basic {
                delta / DAMP
            } else {
                delta / 2
            };
            d += d / (handled + 1);
            let mut k = 0;
            while d > ((BASE - T_MIN) * T_MAX) / 2 {
                d /= BASE - T_MIN;
                k += BASE;
            }
            bias = k + (BASE - T_MIN + 1) * d / (d + SKEW);
            delta = 0;
            handled += 1;
        }
        delta += 1;
        n += 1;
    }
    Some(())
}

/// Adds the path, query and fragment, with everything percent-encoded that is not a plain URL
/// character: letters of other scripts, and quotes, brackets, `|`, `^` and the like, which a
/// browser's command line on Windows could trip over.
fn push_encoded(out: &mut String, rest: &str) {
    const PLAIN: &[u8] = b"-._~:/?#[]@!$&()*+,;=";
    let bytes = rest.as_bytes();
    for (i, &b) in bytes.iter().enumerate() {
        let escape = b == b'%'
            && matches!(bytes.get(i + 1..i + 3), Some(hex) if hex.iter().all(u8::is_ascii_hexdigit));
        if b.is_ascii_alphanumeric() || PLAIN.contains(&b) || escape {
            out.push(char::from(b));
        } else {
            const HEX: &[u8; 16] = b"0123456789ABCDEF";
            out.push('%');
            out.push(char::from(HEX[usize::from(b >> 4)]));
            out.push(char::from(HEX[usize::from(b & 15)]));
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn opened(text: &str) -> Option<(String, String)> {
        WebLink::parse(text).map(|l| (l.address().to_owned(), l.host().to_owned()))
    }

    #[test]
    fn ordinary_links_are_kept_as_they_are() {
        for (link, host) in [
            ("https://way2go.fyi/changelog", "way2go.fyi"),
            (
                "http://192.168.1.1:8080/setup?a=1&b[]=2#top",
                "192.168.1.1:8080",
            ),
            (
                "https://medium.com/@someone/a-b_c.d~e;f=(1),2!*+$",
                "medium.com",
            ),
            ("https://example.com/caf%C3%A9?q=100%25", "example.com"),
            ("http://localhost:3000/", "localhost:3000"),
            ("https://[2001:db8::1]:8443/x", "[2001:db8::1]:8443"),
            ("https://xn--mnchen-3ya.example/", "xn--mnchen-3ya.example"),
            ("https://a.example/?next=https://b.example/", "a.example"),
        ] {
            assert_eq!(opened(link), Some((link.into(), host.into())), "{link}");
        }
    }

    #[test]
    fn harmless_differences_are_evened_out() {
        for (link, address) in [
            ("  https://example.com/a\r\n", "https://example.com/a"),
            ("HTTPS://Example.COM", "https://example.com/"),
            ("https://example.com?q=1", "https://example.com/?q=1"),
            ("https://example.com#x", "https://example.com/#x"),
            ("http://example.com:0080/", "http://example.com:80/"),
            (
                "https://example.com/caf\u{e9}",
                "https://example.com/caf%C3%A9",
            ),
            (
                "https://example.com/100%/%zz%4",
                "https://example.com/100%25/%25zz%254",
            ),
        ] {
            assert_eq!(opened(link).unwrap().0, address);
        }
    }

    #[test]
    fn only_a_single_web_link_counts() {
        for text in [
            "",
            "https://",
            "https:///evil.example",
            "https:/example.com",
            "https:example.com",
            "//example.com",
            "example.com",
            "www.example.com",
            "look: https://example.com",
            "https://example.com https://evil.example",
            "https://example.com\nhttps://evil.example",
            "https://example.com/a b",
            "https://example.com/a\tb",
            "https://example.com/a\u{3000}b",
            "https://example.com/a\u{2028}b",
            "javascript:alert(1)",
            "javascript://example.com/%0Aalert(1)",
            "file:///C:/Windows/System32/calc.exe",
            "file://server/share/evil.exe",
            r"\\server\share\evil.exe",
            "ftp://example.com/",
            "ms-settings:network",
            r"search-ms:query=x&crumb=location:\\evil",
            "intent://example.com#Intent;scheme=https;end",
            "data:text/html,x",
            "httpsx://example.com",
            "ht\u{200B}tps://example.com",
            "\u{FF48}ttps://example.com",
            "https://example.com/\0",
            "https://example.com/\u{1b}[31m",
        ] {
            assert_eq!(opened(text), None, "{text:?}");
        }
    }

    #[test]
    fn misleading_hosts_are_refused() {
        for text in [
            "https://bank.example@evil.example/",
            "https://bank.example:443@evil.example/",
            "https://user:pass@evil.example/",
            "https://@evil.example/",
            "https://bank.example\u{FF20}evil.example/",
            "https://bank.example%40evil.example/",
            r"https://bank.example\@evil.example/",
            r"https://evil.example\bank.example/",
            // Look-alikes of the slash that ends a host.
            "https://bank.example\u{2044}login.evil.example/",
            "https://bank.example\u{2215}login.evil.example/",
            "https://bank.example\u{FF0F}login.evil.example/",
            "https://bank.example\u{29F8}login.evil.example/",
            "https://bank.example\u{2100}x.evil.example/",
            // Characters that hide or reorder.
            "https://bank\u{202E}moc.example/",
            "https://ba\u{200B}nk.example/",
            "https://ba\u{200D}nk.example/",
            "https://bank\u{AD}.example/",
            "https://bank.example/\u{202E}gpj.exe",
            "https://bank.example/\u{2066}x",
            // Not a name DNS or a browser takes as it is.
            "https://.example.com/",
            "https://example..com/",
            "https://example.com./",
            "https://-a.example/",
            "https://a-.example/",
            "https://a_b.example/",
            "https://a!b.example/",
            "https://a,b.example/",
            "https://a'b.example/",
            "https://a\"b.example/",
            "https://a%41.example/",
            "https://\u{301}a.example/",
            // Ports.
            "https://example.com:/",
            "https://example.com:0/",
            "https://example.com:65536/",
            "https://example.com:+80/",
            "https://example.com:80:80/",
            "https://example.com:8\u{FF10}/",
            // Other spellings of an IPv4 address.
            "http://2130706433/",
            "http://0x7f000001/",
            "http://0x7f.1/",
            "http://127.1/",
            "http://127.0.0.0x1/",
            "http://127.0.0.01/",
            "http://1.2.3.4.5/",
            "http://1.2.3.256/",
            "http://example.1/",
            "http://example.0x/",
            "http://\u{FF10}x7f.1/",
            // Broken IPv6.
            "http://[::1/",
            "http://[::1]x/",
            "http://[::1%25eth0]/",
            "http://[evil.example]/",
        ] {
            assert_eq!(opened(text), None, "{text:?}");
        }
    }

    #[test]
    fn international_hosts_are_shown_as_what_they_are() {
        for (link, host) in [
            // The first letter is Cyrillic.
            ("https://\u{430}pple.com/", "xn--pple-43d.com"),
            ("https://m\u{fc}nchen.example/", "xn--mnchen-3ya.example"),
            // The same name with the accent as a character of its own, and in capitals.
            ("https://mu\u{308}nchen.example/", "xn--mnchen-3ya.example"),
            ("https://M\u{dc}NCHEN.example/", "xn--mnchen-3ya.example"),
            (
                "https://\u{4f8b}\u{5b50}.\u{6d4b}\u{8bd5}:81/",
                "xn--fsqu00a.xn--0zwm56d:81",
            ),
            (
                "https://\u{939}\u{93f}\u{928}\u{94d}\u{926}\u{940}.example/",
                "xn--j2bd4cyah0f.example",
            ),
            // A capital sigma at the end of a word is not a final one to a browser.
            (
                "https://\u{39d}\u{395}\u{39f}\u{3a3}.example/",
                "xn--qxaphq.example",
            ),
            // Full-width letters and dots are what a browser makes of them.
            ("https://\u{FF45}vil\u{FF0E}example/", "evil.example"),
        ] {
            assert_eq!(opened(link).unwrap().1, host);
        }
    }

    #[test]
    fn punycode_matches_the_examples_of_rfc_3492() {
        for (label, expected) in [
            ("ليهمابتكلموشعربي؟", "egbpdaj6bu4bxfgehfvwxn"),
            ("他们为什么不说中文", "ihqwcrb4cv8a8dqg056pqjye"),
            ("3年B組金八先生", "3B-ww4c5e180e575a65lsy2b"),
            ("パフィーdeルンバ", "de-jg4avhby1noc0d"),
            ("そのスピードで", "d9juau41awczczp"),
        ] {
            let mut out = String::new();
            push_punycode(&mut out, label).unwrap();
            assert_eq!(out, expected);
        }
    }

    #[test]
    fn nothing_a_command_line_could_trip_over_is_left() {
        let link = "https://example.com/\"'<>^|`{}?x=\"%20--flag&y='#\"";
        assert_eq!(
            opened(link).unwrap().0,
            "https://example.com/%22%27%3C%3E%5E%7C%60%7B%7D?x=%22%20--flag&y=%27#%22"
        );
        // Whatever goes in, only these come out, and reading the address again changes nothing.
        let plain = |b: u8| b.is_ascii_alphanumeric() || b"-._~:/?#[]@!$&()*+,;=%".contains(&b);
        for c in (1..0x3000).filter_map(char::from_u32) {
            for text in [
                format!("https://a.example/{c}?{c}#{c}"),
                format!("https://a{c}b.example/"),
            ] {
                let Some((address, host)) = opened(&text) else {
                    continue;
                };
                assert!(address.bytes().all(plain), "{address}");
                assert_eq!(opened(&address), Some((address.clone(), host)), "{address}");
            }
        }
    }

    #[test]
    fn length_is_limited_before_and_after_encoding() {
        let path = |n: usize, c: &str| format!("https://a.example/{}", c.repeat(n));
        assert!(opened(&path(MAX_LINK_BYTES - 18, "x")).is_some());
        assert!(opened(&path(MAX_LINK_BYTES - 17, "x")).is_none());
        // Six bytes for each letter.
        assert!(opened(&path(1000, "\u{e9}")).is_none());
        let label = |n: usize, c: &str| format!("https://{}.example/", c.repeat(n));
        assert!(opened(&label(63, "a")).is_some());
        assert!(opened(&label(64, "a")).is_none());
        assert!(opened(&label(300, "\u{e9}")).is_none());
        assert!(opened(&format!("https://{}example/", "a.".repeat(130))).is_none());
    }

    #[test]
    fn the_link_is_not_in_debug_output() {
        let link = WebLink::parse("https://example.com/reset?token=abc").unwrap();
        assert!(!format!("{link:?}").contains("token"));
    }
}
