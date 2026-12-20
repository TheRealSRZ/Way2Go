//! Long-term device identity: a hybrid Ed25519 + ML-DSA-65 key pair.
//!
//! Every signature Way2Go makes carries both halves, and a verifier accepts it only when both
//! halves check out. An attacker therefore has to break Ed25519 (classical) *and* ML-DSA-65
//! (post-quantum, FIPS 204) to impersonate a device.

use aws_lc_rs::digest;
use aws_lc_rs::signature::{
    ED25519, Ed25519KeyPair, KeyPair, ML_DSA_65, ML_DSA_65_SIGNING, PqdsaKeyPair, UnparsedPublicKey,
};
use serde::{Deserialize, Serialize};
use zeroize::Zeroizing;

use crate::error::{Error, Result};

/// Domain-separation prefix for fingerprints.
const FINGERPRINT_DOMAIN: &[u8] = b"way2go/fingerprint/v1";
/// Magic header of a serialized secret identity.
const SECRET_MAGIC: &[u8] = b"W2GID1";
/// Size of an Ed25519 public key in bytes.
const ED25519_PUBLIC_LEN: usize = 32;
/// Size of an ML-DSA-65 public key in bytes (FIPS 204).
const ML_DSA_65_PUBLIC_LEN: usize = 1952;

/// SHA-256 over both public keys. This is what users pin and what QR codes carry.
#[derive(Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
pub struct Fingerprint(#[serde(with = "crate::hexser::array")] pub [u8; 32]);

impl Fingerprint {
    /// Lower-case hex form, 64 characters.
    #[must_use]
    pub fn to_hex(&self) -> String {
        hex_encode(&self.0)
    }

    /// Parses the 64-character hex form produced by [`Fingerprint::to_hex`].
    pub fn from_hex(s: &str) -> Result<Self> {
        let bytes = crate::hexser::decode(s).map_err(|_| Error::BadKey)?;
        Ok(Self(bytes.try_into().map_err(|_| Error::BadKey)?))
    }
}

impl std::fmt::Debug for Fingerprint {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(f, "Fingerprint({})", self.to_hex())
    }
}

/// The public half of a device identity, safe to send to anyone.
#[derive(Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct PublicIdentity {
    /// Raw 32-byte Ed25519 public key.
    #[serde(with = "crate::hexser::vec")]
    pub ed25519: Vec<u8>,
    /// Raw 1952-byte ML-DSA-65 public key.
    #[serde(with = "crate::hexser::vec")]
    pub ml_dsa_65: Vec<u8>,
}

impl std::fmt::Debug for PublicIdentity {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_tuple("PublicIdentity")
            .field(&self.fingerprint())
            .finish()
    }
}

/// Both halves of a hybrid signature.
#[derive(Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct HybridSignature {
    /// 64-byte Ed25519 signature.
    #[serde(with = "crate::hexser::vec")]
    pub ed25519: Vec<u8>,
    /// 3309-byte ML-DSA-65 signature.
    #[serde(with = "crate::hexser::vec")]
    pub ml_dsa_65: Vec<u8>,
}

impl std::fmt::Debug for HybridSignature {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str("HybridSignature(..)")
    }
}

impl PublicIdentity {
    /// Checks that both keys have the sizes their algorithms define.
    pub fn validate(&self) -> Result<()> {
        if self.ed25519.len() == ED25519_PUBLIC_LEN && self.ml_dsa_65.len() == ML_DSA_65_PUBLIC_LEN
        {
            Ok(())
        } else {
            Err(Error::BadKey)
        }
    }

    /// SHA-256 over a length-prefixed encoding of both public keys.
    #[must_use]
    pub fn fingerprint(&self) -> Fingerprint {
        let mut ctx = digest::Context::new(&digest::SHA256);
        ctx.update(FINGERPRINT_DOMAIN);
        for key in [&self.ed25519, &self.ml_dsa_65] {
            ctx.update(&len_prefix(key.len()));
            ctx.update(key);
        }
        let mut out = [0u8; 32];
        out.copy_from_slice(ctx.finish().as_ref());
        Fingerprint(out)
    }

    /// Verifies a hybrid signature made by [`Identity::sign`]. Both halves must be valid.
    pub fn verify(&self, domain: &str, msg: &[u8], sig: &HybridSignature) -> Result<()> {
        self.validate()?;
        let framed = frame(domain, msg);
        let ed = UnparsedPublicKey::new(&ED25519, &self.ed25519).verify(&framed, &sig.ed25519);
        let pq =
            UnparsedPublicKey::new(&ML_DSA_65, &self.ml_dsa_65).verify(&framed, &sig.ml_dsa_65);
        // Evaluate both before deciding, so a failure in one half reveals nothing about the other.
        match (ed, pq) {
            (Ok(()), Ok(())) => Ok(()),
            _ => Err(Error::BadSignature),
        }
    }
}

/// Verifies a signature made by [`Identity::sign_ed25519`].
pub fn verify_ed25519(public: &[u8; 32], domain: &str, msg: &[u8], sig: &[u8]) -> Result<()> {
    UnparsedPublicKey::new(&ED25519, public)
        .verify(&frame(domain, msg), sig)
        .map_err(|_| Error::BadSignature)
}

/// A device's long-term secret identity.
pub struct Identity {
    ed25519: Ed25519KeyPair,
    ml_dsa_65: PqdsaKeyPair,
}

impl std::fmt::Debug for Identity {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_tuple("Identity")
            .field(&self.fingerprint())
            .finish()
    }
}

impl Identity {
    /// Generates a fresh identity from the operating system's secure random source.
    pub fn generate() -> Result<Self> {
        Ok(Self {
            ed25519: Ed25519KeyPair::generate()?,
            ml_dsa_65: PqdsaKeyPair::generate(&ML_DSA_65_SIGNING)?,
        })
    }

    /// The public half of this identity.
    #[must_use]
    pub fn public(&self) -> PublicIdentity {
        PublicIdentity {
            ed25519: self.ed25519.public_key().as_ref().to_vec(),
            ml_dsa_65: self.ml_dsa_65.public_key().as_ref().to_vec(),
        }
    }

    /// Shortcut for `self.public().fingerprint()`.
    #[must_use]
    pub fn fingerprint(&self) -> Fingerprint {
        self.public().fingerprint()
    }

    /// Signs `msg` with both keys. `domain` separates signatures made for different purposes,
    /// so a signature made for one protocol step can never be replayed as another.
    pub fn sign(&self, domain: &str, msg: &[u8]) -> Result<HybridSignature> {
        let framed = frame(domain, msg);
        let ed25519 = self.ed25519.sign(&framed).as_ref().to_vec();
        let mut ml_dsa_65 = vec![0u8; ML_DSA_65_SIGNING.signature_len()];
        let n = self.ml_dsa_65.sign(&framed, &mut ml_dsa_65)?;
        ml_dsa_65.truncate(n);
        Ok(HybridSignature { ed25519, ml_dsa_65 })
    }

    /// Signs `msg` with the Ed25519 key only, for messages that must fit in one UDP datagram
    /// (discovery hellos). Never use this where the hybrid [`Identity::sign`] fits.
    #[must_use]
    pub fn sign_ed25519(&self, domain: &str, msg: &[u8]) -> [u8; 64] {
        let mut out = [0u8; 64];
        out.copy_from_slice(self.ed25519.sign(&frame(domain, msg)).as_ref());
        out
    }

    /// The raw 32-byte Ed25519 public key.
    ///
    /// # Panics
    /// Never: Ed25519 public keys are always 32 bytes.
    #[must_use]
    pub fn ed25519_public(&self) -> [u8; 32] {
        self.ed25519
            .public_key()
            .as_ref()
            .try_into()
            .expect("Ed25519 public keys are 32 bytes")
    }

    /// Serializes the secret keys for storage: Ed25519 as PKCS #8 and ML-DSA-65 as its 32-byte
    /// FIPS 204 seed. The caller must encrypt the result
    /// at rest, for example with a key held by Android Keystore or Windows DPAPI.
    pub fn to_secret_bytes(&self) -> Result<Zeroizing<Vec<u8>>> {
        let ed = self.ed25519.to_pkcs8()?;
        let pq = self.ml_dsa_65.seed()?;
        let mut out = Zeroizing::new(Vec::with_capacity(
            SECRET_MAGIC.len() + 8 + ed.as_ref().len() + pq.as_ref().len(),
        ));
        out.extend_from_slice(SECRET_MAGIC);
        for part in [ed.as_ref(), pq.as_ref()] {
            out.extend_from_slice(&len_prefix(part.len()));
            out.extend_from_slice(part);
        }
        Ok(out)
    }

    /// Restores an identity written by [`Identity::to_secret_bytes`].
    pub fn from_secret_bytes(bytes: &[u8]) -> Result<Self> {
        let rest = bytes.strip_prefix(SECRET_MAGIC).ok_or(Error::BadKey)?;
        let (ed, rest) = take_prefixed(rest)?;
        let (pq, rest) = take_prefixed(rest)?;
        if !rest.is_empty() {
            return Err(Error::BadKey);
        }
        Ok(Self {
            ed25519: Ed25519KeyPair::from_pkcs8(ed)?,
            ml_dsa_65: PqdsaKeyPair::from_seed(&ML_DSA_65_SIGNING, pq)?,
        })
    }
}

/// `domain || 0x00 || msg`. Domains never contain NUL, so the framing is unambiguous.
fn frame(domain: &str, msg: &[u8]) -> Vec<u8> {
    debug_assert!(!domain.as_bytes().contains(&0));
    let mut framed = Vec::with_capacity(domain.len() + 1 + msg.len());
    framed.extend_from_slice(domain.as_bytes());
    framed.push(0);
    framed.extend_from_slice(msg);
    framed
}

fn len_prefix(len: usize) -> [u8; 4] {
    u32::try_from(len)
        .expect("key material is far below 4 GiB")
        .to_be_bytes()
}

fn take_prefixed(bytes: &[u8]) -> Result<(&[u8], &[u8])> {
    let (len, rest) = bytes.split_first_chunk::<4>().ok_or(Error::BadKey)?;
    let len = u32::from_be_bytes(*len) as usize;
    if rest.len() < len {
        return Err(Error::BadKey);
    }
    Ok(rest.split_at(len))
}

pub(crate) fn hex_encode(bytes: &[u8]) -> String {
    use std::fmt::Write;
    bytes
        .iter()
        .fold(String::with_capacity(bytes.len() * 2), |mut s, b| {
            let _ = write!(s, "{b:02x}");
            s
        })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn sign_and_verify_round_trip() {
        let id = Identity::generate().unwrap();
        let sig = id.sign("way2go/test", b"hello").unwrap();
        assert_eq!(sig.ed25519.len(), 64);
        assert_eq!(sig.ml_dsa_65.len(), 3309);
        id.public().verify("way2go/test", b"hello", &sig).unwrap();
    }

    #[test]
    fn rejects_other_domain_message_or_key() {
        let id = Identity::generate().unwrap();
        let other = Identity::generate().unwrap();
        let sig = id.sign("way2go/test", b"hello").unwrap();
        assert!(id.public().verify("way2go/other", b"hello", &sig).is_err());
        assert!(id.public().verify("way2go/test", b"hellO", &sig).is_err());
        assert!(
            other
                .public()
                .verify("way2go/test", b"hello", &sig)
                .is_err()
        );
    }

    #[test]
    fn rejects_when_either_half_is_forged() {
        let id = Identity::generate().unwrap();
        let other = Identity::generate().unwrap();
        let good = id.sign("d", b"m").unwrap();
        let forged = other.sign("d", b"m").unwrap();

        let mut mixed = good.clone();
        mixed.ml_dsa_65.clone_from(&forged.ml_dsa_65);
        assert!(
            id.public().verify("d", b"m", &mixed).is_err(),
            "bad ML-DSA half accepted"
        );

        let mut mixed = good;
        mixed.ed25519 = forged.ed25519;
        assert!(
            id.public().verify("d", b"m", &mixed).is_err(),
            "bad Ed25519 half accepted"
        );
    }

    #[test]
    fn secret_bytes_round_trip_keeps_fingerprint() {
        let id = Identity::generate().unwrap();
        let bytes = id.to_secret_bytes().unwrap();
        let restored = Identity::from_secret_bytes(&bytes).unwrap();
        assert_eq!(id.fingerprint(), restored.fingerprint());
        let sig = restored.sign("d", b"m").unwrap();
        id.public().verify("d", b"m", &sig).unwrap();
    }

    #[test]
    fn rejects_truncated_secret_bytes() {
        let id = Identity::generate().unwrap();
        let bytes = id.to_secret_bytes().unwrap();
        assert!(Identity::from_secret_bytes(&bytes[..bytes.len() - 1]).is_err());
        assert!(Identity::from_secret_bytes(b"nope").is_err());
    }

    #[test]
    fn fingerprint_hex_round_trip() {
        let fp = Identity::generate().unwrap().fingerprint();
        assert_eq!(Fingerprint::from_hex(&fp.to_hex()).unwrap(), fp);
        assert!(Fingerprint::from_hex("abcd").is_err());
    }

    #[test]
    fn ed25519_only_signature_round_trip() {
        let id = Identity::generate().unwrap();
        let sig = id.sign_ed25519("way2go/test", b"hello");
        let public = id.ed25519_public();
        assert_eq!(public.as_slice(), id.public().ed25519.as_slice());
        verify_ed25519(&public, "way2go/test", b"hello", &sig).unwrap();
        assert!(verify_ed25519(&public, "way2go/other", b"hello", &sig).is_err());
    }

    #[test]
    fn public_key_sizes_match_the_standards() {
        let public = Identity::generate().unwrap().public();
        public.validate().unwrap();
    }
}
