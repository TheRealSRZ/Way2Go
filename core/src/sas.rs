//! Verification code that two people compare the first time their devices meet.

use aws_lc_rs::digest;

use crate::identity::Fingerprint;

const SAS_DOMAIN: &[u8] = b"way2go/verification-code/v1";
/// Crockford base32: no I, L, O or U, so the code is easy to read aloud.
const ALPHABET: &[u8; 32] = b"0123456789ABCDEFGHJKMNPQRSTVWXYZ";
/// 12 characters x 5 bits = 60 bits. A forger would need about 2^60 work per targeted pair.
const CODE_CHARS: usize = 12;

/// Returns a code such as `7KQ2-M9XA-T4BE` that is identical on both devices if, and only if,
/// each device sees the other's real fingerprint. The order of the arguments does not matter.
///
/// # Panics
/// Never: each index is masked to 5 bits before conversion.
#[must_use]
pub fn verification_code(a: &Fingerprint, b: &Fingerprint) -> String {
    let (lo, hi) = if a.0 <= b.0 { (a, b) } else { (b, a) };
    let mut ctx = digest::Context::new(&digest::SHA256);
    ctx.update(SAS_DOMAIN);
    ctx.update(&lo.0);
    ctx.update(&hi.0);
    let hash = ctx.finish();

    let mut first = [0u8; 8];
    first.copy_from_slice(&hash.as_ref()[..8]);
    let bits = u64::from_be_bytes(first);

    let mut code = String::with_capacity(CODE_CHARS + 2);
    for i in 0..CODE_CHARS {
        if i > 0 && i.is_multiple_of(4) {
            code.push('-');
        }
        let shift = 64 - 5 * (i + 1);
        let index = usize::try_from((bits >> shift) & 0x1f).expect("5 bits fit in usize");
        code.push(char::from(ALPHABET[index]));
    }
    code
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn symmetric_and_well_formed() {
        let a = Fingerprint([1; 32]);
        let b = Fingerprint([2; 32]);
        let code = verification_code(&a, &b);
        assert_eq!(code, verification_code(&b, &a));
        assert_eq!(code.len(), 14);
        assert_eq!(code.matches('-').count(), 2);
    }

    #[test]
    fn differs_for_a_different_peer() {
        let a = Fingerprint([1; 32]);
        assert_ne!(
            verification_code(&a, &Fingerprint([2; 32])),
            verification_code(&a, &Fingerprint([3; 32]))
        );
    }
}
