# Way2Go cryptography design (suite `w2g-pq1`)

Status: draft for v0.1. Implemented in [`core/src`](../core/src). Reviews are very welcome; please
report weaknesses privately as described in [SECURITY.md](../SECURITY.md).

## Goals

1. **Confidentiality now and later.** Traffic recorded today must stay secret even if a large
   quantum computer exists in the future ("harvest now, decrypt later").
2. **Authenticity.** A device on the same network must not be able to pose as another device,
   even with a quantum computer, once two devices have met.
3. **No downgrade.** Two Way2Go devices never fall back to weaker, classical-only cryptography.
4. **No home-made primitives.** Only standard, widely reviewed algorithms from audited libraries.

## Building blocks

| Purpose | Algorithm | Standard | Library |
| --- | --- | --- | --- |
| Key exchange | X25519MLKEM768 (hybrid X25519 + ML-KEM-768) | RFC 10024, FIPS 203 | rustls 0.23 with AWS-LC |
| Transport | TLS 1.3 only | RFC 8446 | rustls |
| Bulk encryption | AES-256-GCM or ChaCha20-Poly1305 | TLS 1.3 suites | AWS-LC |
| Identity signatures | Ed25519 **and** ML-DSA-65 | RFC 8032, FIPS 204 | aws-lc-rs |
| Hashing | SHA-256 | FIPS 180-4 | aws-lc-rs |
| Channel binding | TLS 1.3 exporter | RFC 8446 section 7.5 | rustls |

Why hybrid: ML-KEM and ML-DSA are new. If either is ever broken, the classical half (X25519,
Ed25519) still holds, so Way2Go is never weaker than today's best practice. If a quantum computer
breaks X25519 and Ed25519, the post-quantum half still holds.

Why 256-bit symmetric keys: Grover's algorithm roughly halves the effective strength of symmetric
keys against a quantum attacker. AES-256 and ChaCha20 keep about a 128-bit margin. AES-128 suites
are disabled.

## Device identity

On first run each device generates:

- an Ed25519 key pair (32-byte public key), and
- an ML-DSA-65 key pair (1952-byte public key), stored as its 32-byte FIPS 204 seed.

The **fingerprint** is

```
SHA-256( "way2go/fingerprint/v1" || u32be(len(ed)) || ed || u32be(len(mldsa)) || mldsa )
```

The secret keys are serialized by the Rust core and handed to the app only as an opaque blob,
which is stored with `flutter_secure_storage` (Android Keystore on Android, DPAPI on Windows).

A **hybrid signature** over message `m` for purpose `domain` is the pair

```
( Ed25519.Sign(domain || 0x00 || m),  ML-DSA-65.Sign(domain || 0x00 || m) )
```

and verifies only if **both** halves verify. Every protocol step uses its own domain string, so a
signature made for one purpose can never be replayed for another.

## Secure channel

1. **TLS 1.3 handshake.** The provider offers exactly one key-exchange group, X25519MLKEM768, and
   only the two 256-bit cipher suites. A peer offering only classical groups fails the handshake;
   this is covered by the `classical_only_client_cannot_connect` test. TLS 1.2 is compiled out.
2. **Session certificate.** The server presents a throwaway self-signed Ed25519 certificate made at
   start-up. The client checks the TLS 1.3 `CertificateVerify` signature (proving the server holds
   that key) but does not treat the certificate as an identity.
3. **Post-quantum check.** Each side confirms the negotiated group really is X25519MLKEM768 before
   continuing.
4. **Channel binding.** Both sides compute
   `E = TLS-Exporter("EXPORTER-way2go-channel-binding-v1", no context, 32 bytes)`.
   The client sends `{suite, identity, HybridSign("way2go/channel-binding/v1/client", E)}`. The
   server verifies it, then replies with the same structure under the `.../server` domain.
5. **Pinning.** If the user has met this device before, the peer's fingerprint must equal the pinned
   value, otherwise the connection is refused.

Why this stops a machine-in-the-middle: `E` is derived from the whole TLS handshake, so an attacker
who terminates TLS separately with each device gets two different values of `E`. A signature from
one device over its `E` is useless on the other connection, and the attacker cannot produce a valid
signature for the real device's identity without its private keys.

## First contact

The first time two devices meet there is no pinned fingerprint yet. Users confirm the pairing in
one of two ways:

- **QR code (preferred):** the receiver shows its address and full 256-bit fingerprint as a QR code.
  Scanning it pins the fingerprint before the first connection.
- **Verification code:** both screens show a 12-character code
  `Crockford-Base32( first 60 bits of SHA-256("way2go/verification-code/v1" || min(fpA, fpB) || max(fpA, fpB)) )`,
  for example `7KQ2-M9XA-T4BE`. If the codes match, both devices see each other's real
  fingerprint. A forger would need about 2^60 work to find a colliding identity for one specific
  pair of devices.

## Discovery

UDP multicast hellos carry only the device name, device type, port, protocol version, suite,
fingerprint and Ed25519 public key, signed with that key under the domain `way2go/hello/v1` to
stop casual spoofing. ML-DSA keys and signatures (1952 and 3309 bytes) are left out of hellos to
stay within one UDP datagram, so a hello cannot prove its fingerprint. Hellos are hints only:
nothing is trusted until the secure channel above has completed, and a device that lies about its
fingerprint simply fails channel binding.

## Transfers

- Uploads need both a per-file token (128 random bits) and a connection whose channel binding
  proved the same fingerprint as the offer, so a stolen token is useless to another device.
- Tokens and the PIN are compared in constant time. Five wrong PINs from one address lock offers
  from it out for 60 seconds.
- File names from the network are validated against Windows and Unix rules and rejected, never
  rewritten, so no name can reach outside the save folder.

## File integrity

Each file is hashed with SHA-256 while it is written to a `.part` file. The file is renamed into
place only if the hash matches the value the sender sends after the last byte.

## Crypto agility

Every hello and channel-binding message names its suite (`w2g-pq1`). A future suite (for example,
pure ML-KEM-1024 or a different signature scheme) gets a new name; devices refuse suites they do
not know rather than falling back.

## Known limitations

- The TLS session certificate is classical (Ed25519). Identity is post-quantum through the hybrid
  channel-binding signatures, so a forged certificate gains an attacker nothing.
- An optional receive PIN is a usability gate, not a cryptographic secret.
- Way2Go does not protect files after they are saved; they are ordinary files on disk.
