//! Serde helpers that write byte strings as lower-case hex in JSON.

/// Strict hex decoding: an even number of `0-9`, `a-f` or `A-F` digits and nothing else.
/// (`u8::from_str_radix` alone would also accept a leading `+`, giving one value several
/// spellings.)
pub(crate) fn decode(s: &str) -> Result<Vec<u8>, String> {
    if !s.len().is_multiple_of(2) || !s.bytes().all(|b| b.is_ascii_hexdigit()) {
        return Err("expected an even number of hex digits".into());
    }
    (0..s.len())
        .step_by(2)
        .map(|i| u8::from_str_radix(&s[i..i + 2], 16).map_err(|e| e.to_string()))
        .collect()
}

/// `Vec<u8>` as hex.
pub mod vec {
    use serde::de::Error as _;
    use serde::{Deserialize, Deserializer, Serializer};

    /// Serializes bytes as hex.
    pub fn serialize<S: Serializer>(bytes: &[u8], s: S) -> Result<S::Ok, S::Error> {
        s.serialize_str(&crate::identity::hex_encode(bytes))
    }

    /// Parses hex into bytes.
    pub fn deserialize<'de, D: Deserializer<'de>>(d: D) -> Result<Vec<u8>, D::Error> {
        let s = String::deserialize(d)?;
        super::decode(&s).map_err(D::Error::custom)
    }
}

/// `[u8; 32]` as hex.
pub mod array {
    use serde::de::Error as _;
    use serde::{Deserialize, Deserializer, Serializer};

    /// Serializes a 32-byte array as hex.
    pub fn serialize<S: Serializer>(bytes: &[u8; 32], s: S) -> Result<S::Ok, S::Error> {
        s.serialize_str(&crate::identity::hex_encode(bytes))
    }

    /// Parses 64 hex characters into a 32-byte array.
    pub fn deserialize<'de, D: Deserializer<'de>>(d: D) -> Result<[u8; 32], D::Error> {
        let s = String::deserialize(d)?;
        super::decode(&s)
            .map_err(D::Error::custom)?
            .try_into()
            .map_err(|_| D::Error::custom("expected 32 bytes"))
    }
}

#[cfg(test)]
mod tests {
    #[test]
    fn decode_rejects_bad_input() {
        assert!(super::decode("abc").is_err());
        assert!(super::decode("zz").is_err());
        assert!(super::decode("+f").is_err(), "sign prefix accepted");
        assert!(super::decode("-1").is_err());
        assert!(super::decode(" f").is_err());
        assert_eq!(super::decode("").unwrap(), Vec::<u8>::new());
        assert_eq!(super::decode("ABcd").unwrap(), vec![0xab, 0xcd]);
        assert_eq!(super::decode("00ff").unwrap(), vec![0, 255]);
    }
}
