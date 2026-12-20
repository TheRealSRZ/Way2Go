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

/// Trims a device name, drops control characters and limits it to [`MAX_NAME_CHARS`].
/// An empty result becomes "Way2Go device".
#[must_use]
pub fn clean_name(name: &str) -> String {
    let cleaned: String = name
        .trim()
        .chars()
        .filter(|c| !c.is_control())
        .take(MAX_NAME_CHARS)
        .collect();
    let cleaned = cleaned.trim().to_owned();
    if cleaned.is_empty() {
        "Way2Go device".to_owned()
    } else {
        cleaned
    }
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
    fn device_type_serializes_lowercase() {
        let info = DeviceInfo::new("Phone", DeviceType::Phone);
        assert_eq!(
            serde_json::to_string(&info).unwrap(),
            r#"{"name":"Phone","type":"phone"}"#
        );
    }
}
