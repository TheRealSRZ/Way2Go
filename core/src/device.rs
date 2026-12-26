//! How a device describes itself to others: its name and what kind of device it is.

use serde::{Deserialize, Serialize};

/// Longest device name, in characters, that Way2Go sends or accepts.
pub const MAX_NAME_CHARS: usize = 64;

/// The kind of device, used to pick an icon.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum DeviceType {
    /// A Windows PC or laptop.
    Desktop,
    /// A phone.
    Phone,
    /// A tablet.
    Tablet,
}

/// A device's user-visible description.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct DeviceInfo {
    /// Name the user chose, such as "Living room PC".
    pub name: String,
    /// Kind of device.
    #[serde(rename = "type")]
    pub device_type: DeviceType,
}

impl DeviceInfo {
    /// Creates a description, trimming the name and cutting it to [`MAX_NAME_CHARS`].
    #[must_use]
    pub fn new(name: &str, device_type: DeviceType) -> Self {
        Self {
            name: clean_name(name),
            device_type,
        }
    }
}

/// Trims a device name, drops control characters and invisible formatting characters (bidi
/// overrides and zero-width characters, which could make one name look like another) and limits
/// it to [`MAX_NAME_CHARS`]. An empty result becomes "Way2Go device".
#[must_use]
pub fn clean_name(name: &str) -> String {
    let cleaned = clean_text(name, MAX_NAME_CHARS);
    if cleaned.is_empty() {
        "Way2Go device".to_owned()
    } else {
        cleaned
    }
}

/// Makes text another device sent safe to show: trimmed, without control and invisible formatting
/// characters, at most `max` characters.
pub(crate) fn clean_text(text: &str, max: usize) -> String {
    let cleaned: String = text
        .trim()
        .chars()
        .filter(|c| !c.is_control() && !is_invisible_format(*c))
        .take(max)
        .collect();
    cleaned.trim().to_owned()
}

/// Bidirectional controls (they can reorder the text around a name on screen, as in "Trojan
/// Source", CVE-2021-42574) and invisible characters that no script needs. Zero-width joiner and
/// non-joiner (U+200C, U+200D) are kept: Persian, Indic scripts and emoji sequences use them.
pub(crate) fn is_invisible_format(c: char) -> bool {
    matches!(
        c,
        '\u{00AD}'
            | '\u{061C}'
            | '\u{180E}'
            | '\u{200B}'
            | '\u{200E}'
            | '\u{200F}'
            | '\u{202A}'..='\u{202E}'
            | '\u{2060}'..='\u{2064}'
            | '\u{2066}'..='\u{206F}'
            | '\u{FEFF}'
            | '\u{FFF9}'..='\u{FFFB}'
    )
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn names_are_cleaned_and_limited() {
        assert_eq!(clean_name("  PC\u{7}\n "), "PC");
        assert_eq!(clean_name("   "), "Way2Go device");
        assert_eq!(clean_name(&"x".repeat(200)).chars().count(), MAX_NAME_CHARS);
    }

    #[test]
    fn invisible_and_bidi_characters_are_dropped() {
        assert_eq!(clean_name("Alice\u{202E}CP"), "AliceCP");
        assert_eq!(clean_name("Bo\u{200B}b\u{FEFF}"), "Bob");
        assert_eq!(clean_name("\u{2066}\u{2069}"), "Way2Go device");
        // Ordinary non-Latin names are kept.
        assert_eq!(clean_name("Zoë's Pixel 9"), "Zoë's Pixel 9");
        assert_eq!(clean_name("محمد"), "محمد");
        assert_eq!(clean_name("می\u{200C}خواهم"), "می\u{200C}خواهم");
    }

    #[test]
    fn device_type_serializes_lowercase() {
        let info = DeviceInfo::new("Phone", DeviceType::Phone);
        assert_eq!(
            serde_json::to_string(&info).unwrap(),
            r#"{"name":"Phone","type":"phone"}"#
        );
    }
}
