//! Verification code that two people compare the first time their devices meet.
//!
//! The code is a short authenticated string (SAS): 12 Crockford base32 characters, 60 bits. It is
//! derived per connection from the TLS exporter, both fingerprints and two nonces exchanged as a
//! commit-then-reveal in [`crate::channel`], so a machine-in-the-middle gets one guess with
//! probability about 2^-60 per attempt and cannot search for matching codes in advance.

use aws_lc_rs::digest;

use crate::identity::Fingerprint;

/// Domain of the per-session code (`way2go/2`).
const SESSION_DOMAIN: &[u8] = b"way2go/verification-code/v2";
/// Domain of the fingerprint-only code of Way2Go 0.1 (`way2go/1`).
const LEGACY_DOMAIN: &[u8] = b"way2go/verification-code/v1";
/// Crockford base32: no I, L, O or U, so the code is easy to read aloud.
const ALPHABET: &[u8; 32] = b"0123456789ABCDEFGHJKMNPQRSTVWXYZ";
/// 12 characters x 5 bits = 60 bits.
const CODE_CHARS: usize = 12;

/// The code for one `way2go/2` session, as shown on both screens.
///
/// `client` and `server` are the TLS roles, so both devices pass the same values in the same
/// order. Every input has a fixed length, so the hash input is unambiguous.
#[must_use]
pub(crate) fn session_code(
    exporter: &[u8; 32],
    client: &Fingerprint,
    server: &Fingerprint,
    client_nonce: &[u8; 32],
    server_nonce: &[u8; 32],
) -> String {
    let mut ctx = digest::Context::new(&digest::SHA256);
    ctx.update(SESSION_DOMAIN);
    ctx.update(exporter);
    ctx.update(&client.0);
    ctx.update(&server.0);
    ctx.update(client_nonce);
    ctx.update(server_nonce);
    format_code(ctx.finish().as_ref())
}

/// Way2Go 0.1's code, computed from the two fingerprints alone. The order of the arguments does
/// not matter.
///
/// **Do not show this code to users.** Fingerprints are public (they are broadcast in discovery),
/// so a machine-in-the-middle can search offline, with about 2^30 work per side, for two
/// identities of its own whose codes with each victim match. Connections use the per-session
/// code in [`crate::Authenticated::verification_code`] instead. This function is kept only so
/// existing callers keep compiling and for tests; it will be removed.
#[must_use]
pub fn verification_code(a: &Fingerprint, b: &Fingerprint) -> String {
    let (lo, hi) = if a.0 <= b.0 { (a, b) } else { (b, a) };
    let mut ctx = digest::Context::new(&digest::SHA256);
    ctx.update(LEGACY_DOMAIN);
    ctx.update(&lo.0);
    ctx.update(&hi.0);
    format_code(ctx.finish().as_ref())
}

/// Formats the first 60 bits of `hash` as `XXXX-XXXX-XXXX`.
///
/// # Panics
/// Never: `hash` is a SHA-256 output and each index is masked to 5 bits before conversion.
fn format_code(hash: &[u8]) -> String {
    let mut first = [0u8; 8];
    first.copy_from_slice(&hash[..8]);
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

    fn well_formed(code: &str) {
        assert_eq!(code.len(), 14);
        assert_eq!(code.matches('-').count(), 2);
        assert!(
            code.bytes()
                .filter(|b| *b != b'-')
                .all(|b| ALPHABET.contains(&b))
        );
    }

    #[test]
    fn legacy_code_is_symmetric_and_well_formed() {
        let a = Fingerprint([1; 32]);
        let b = Fingerprint([2; 32]);
        let code = verification_code(&a, &b);
        assert_eq!(code, verification_code(&b, &a));
        well_formed(&code);
    }

    #[test]
    fn session_code_is_well_formed_and_depends_on_every_input() {
        let (e, c, s, nc, ns) = (
            [0u8; 32],
            Fingerprint([1; 32]),
            Fingerprint([2; 32]),
            [3u8; 32],
            [4u8; 32],
        );
        let base = session_code(&e, &c, &s, &nc, &ns);
        well_formed(&base);
        assert_ne!(base, session_code(&[9; 32], &c, &s, &nc, &ns));
        assert_ne!(base, session_code(&e, &Fingerprint([9; 32]), &s, &nc, &ns));
        assert_ne!(base, session_code(&e, &c, &Fingerprint([9; 32]), &nc, &ns));
        assert_ne!(base, session_code(&e, &c, &s, &[9; 32], &ns));
        assert_ne!(base, session_code(&e, &c, &s, &nc, &[9; 32]));
        // Roles are part of the input: swapping them gives a different code.
        assert_ne!(base, session_code(&e, &s, &c, &ns, &nc));
        // And it never equals the static 0.1 code for the same pair.
        assert_ne!(base, verification_code(&c, &s));
    }

    #[test]
    fn codes_use_all_sixty_bits() {
        let mut hash = [0u8; 32];
        assert_eq!(format_code(&hash), "0000-0000-0000");
        hash[..8].copy_from_slice(&u64::MAX.to_be_bytes());
        assert_eq!(format_code(&hash), "ZZZZ-ZZZZ-ZZZZ");
        // Bit 60 from the top is the last bit used; bit 61 is ignored.
        hash[..8].copy_from_slice(&(1u64 << 4).to_be_bytes());
        assert_eq!(format_code(&hash), "0000-0000-0001");
        hash[..8].copy_from_slice(&(1u64 << 3).to_be_bytes());
        assert_eq!(format_code(&hash), "0000-0000-0000");
    }
}
