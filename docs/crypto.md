# Way2Go cryptography design (suite `w2g-pq1`)

Status: v0.2. Implemented in [`core/src`](../core/src). Reviews are very welcome; please report
weaknesses privately as described in [SECURITY.md](../SECURITY.md). The project's own security
review and threat model is in [threat-model.md](threat-model.md); it is not an independent audit.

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
   Session resumption, session tickets and 0-RTT are off, so every connection runs a full
   handshake with a fresh hybrid key exchange.
2. **Session certificate.** The receiver presents a throwaway self-signed Ed25519 certificate, from
   v0.6 a new one for every connection (before, one from when it started, by which a stranger could
   have recognised a [hidden](#hidden-devices) device). The client checks the TLS 1.3 `CertificateVerify` signature (proving the server
   holds that key; only Ed25519 is accepted) but does not treat the certificate as an identity.
3. **ALPN.** Both sides offer `way2go/2` first and `way2go/1` second. Two 0.2 devices always
   agree on `way2go/2`. `way2go/1` is accepted only to recognise a Way2Go 0.1 peer and refuse it
   with a clear error (see [Compatibility with 0.1](#compatibility-with-01)).
4. **Post-quantum check.** Each side confirms the negotiated group really is X25519MLKEM768 before
   continuing.
5. **Channel binding with a commit-then-reveal.** Both sides compute
   `E = TLS-Exporter("EXPORTER-way2go-channel-binding-v2", no context, 32 bytes)`. The client
   (C) picks a random 256-bit nonce `N_C`; the server (S) picks `N_S` only when step b arrives.

   ```
   a. C -> S  {suite, identity_C, commit_C, HybridSign_C("way2go/channel-binding/v2/client", E || commit_C)}
              commit_C = SHA-256("way2go/channel-binding/v2/commit" || E || fp_C || N_C)
   b. S       verifies C's signature (and pinned fingerprint, if any), then picks N_S
      S -> C  {suite, identity_S, N_S, HybridSign_S("way2go/channel-binding/v2/server", E || commit_C || N_S)}
   c. C       verifies S's signature (and pinned fingerprint, if any)
      C -> S  {N_C}
   d. S       checks commit_C == SHA-256("...commit" || E || fp_C || N_C), otherwise aborts
   ```

   Every message is a 4-byte big-endian length and a JSON body, at most 16 KiB (the reveal at
   most 256 bytes). The whole exchange must finish within 10 seconds, so a peer that connects and
   goes quiet cannot hold a connection slot.
6. **Pinning.** If the user has met this device before, the peer's fingerprint must equal the pinned
   value, otherwise the connection is refused before anything else about this device is sent.

Why this stops a machine-in-the-middle: `E` is derived from the whole TLS handshake, so an attacker
who terminates TLS separately with each device gets two different values of `E`. A signature from
one device over its `E` is useless on the other connection, and the attacker cannot produce a valid
signature for the real device's identity without its private keys.

## First contact

The first time two devices meet there is no pinned fingerprint yet. Users confirm the pairing in
one of two ways:

- **QR code (preferred):** the receiver shows its address and full 256-bit fingerprint as a QR code.
  Scanning it pins the fingerprint before the first connection.
- **Verification code:** both screens show a 12-character code, for example `7KQ2-M9XA-T4BE`:

  ```
  code = Crockford-Base32( first 60 bits of
           SHA-256("way2go/verification-code/v2" || E || fp_C || fp_S || N_C || N_S) )
  ```

  All inputs have fixed lengths, so the encoding is unambiguous. The code is new for every
  connection; it only has to match while both screens show it. Once a user trusts the device, its
  fingerprint is pinned and later sessions do not depend on the code.

  Both users compare it, because each side can only protect what it does itself. The sender's user
  confirms first, before anything about the files or the PIN leaves the device; then the
  receiver's user decides about the offer (from v0.2.1, see
  [protocol.md](protocol.md#comparing-codes-first)).

### Why the code needs the nonces (fixed in v0.2)

In v0.1 the code was `SHA-256("way2go/verification-code/v1" || min(fp) || max(fp))`, a function of
the two fingerprints alone. Fingerprints are public: every device broadcasts its own in discovery.
A machine-in-the-middle M that wants to sit between A and B on first contact needs one identity M1
for its connection with A and one identity M2 for its connection with B such that
`code(A, M1) == code(M2, B)`. With a 60-bit code that is a birthday search: generate about 2^30
identities on each side and look for a match. Only the Ed25519 half of an identity has to vary
(the fingerprint covers both keys), and an Ed25519 key pair plus one SHA-256 costs tens of
microseconds, so the search takes on the order of 10^5 CPU-seconds, or minutes on rented hardware,
and can be done **before** the victims ever connect. A memoryless parallel collision search
(van Oorschot–Wiener) removes the memory cost. The "2^60 work" claimed for v0.1 was therefore
wrong by a square root, and the work could be precomputed.

In v0.2 the attacker must fix everything it controls on each connection before the honest
device's nonce is known:

- On M's connection with A (A is the client), A is bound to `N_A` by its commitment before M sends
  `N_M1`, and `N_A` stays hidden until then (it is 256 random bits behind SHA-256). A's code is
  therefore uniformly random to M when M makes its last choice on that connection.
- On M's connection with B (B is the server), M is bound to `N_M2` and `M2` by its commitment and
  signature before B picks `N_B`. B's code is therefore uniformly random to M when M commits.

Whatever order M interleaves the two connections in, the two codes are independent random 60-bit
values from M's point of view, so they match with probability 2^-60 per attempt. A failed attempt
shows two different codes to the users. Nothing can be computed offline because each code depends
on fresh nonces and on `E`, which exists only once the TLS session does. This is the
commit-then-reveal pattern of SAS-based authenticated key agreement (Vaudenay, CRYPTO 2005;
Pasini and Vaudenay, PKC 2006), also used by ZRTP's hash commitment (RFC 6189, section 4.4.1.1)
and Bluetooth Secure Simple Pairing's numeric comparison (Core Specification, Vol 2, Part H,
section 7.2.1). Pasini and Vaudenay prove a bound of about `Q * 2^-k` for Q attempts and a k-bit
string in the random-oracle model, which matches the 2^-60 above.

Tests: `client_cannot_change_its_nonce_after_seeing_the_servers`,
`client_does_not_reveal_before_the_server_commits`,
`honest_peers_agree_on_a_fresh_code_each_session` (in `core/src/channel.rs`) and
`verification_code_is_fresh_per_session` (in `core/tests/handshake.rs`).

### Compatibility with 0.1

Way2Go 0.1 only speaks the old exchange and code. Accepting it would let an attacker downgrade two
0.2 devices to the weak code by posing as 0.1 to each of them, so v0.2 refuses it in both
directions and never falls back:

- **0.2 sender, 0.1 receiver:** they negotiate `way2go/1`; the 0.2 sender stops before sending
  anything and reports `PeerOutdated` ("the other device runs an older Way2Go; update both
  devices"). The 0.1 receiver sees the connection close.
- **0.1 sender, 0.2 receiver:** the 0.2 receiver reads the 0.1 hello, answers with a message whose
  suite is `way2go/2 required: update Way2Go to 0.2 or later`, and closes. 0.1 checks the suite
  first, so it shows its "incompatible device" error instead of hanging. A
  [hidden](#hidden-devices) receiver closes without that answer.

Discovery is unchanged, so 0.1 and 0.2 devices still see each other.

## Discovery

UDP multicast hellos carry only the device name, device type, port, protocol version, suite,
fingerprint and Ed25519 public key, signed with that key under the domain `way2go/hello/v1` to
stop casual spoofing. ML-DSA keys and signatures (1952 and 3309 bytes) are left out of hellos to
stay within one UDP datagram, so a hello cannot prove its fingerprint. Hellos are hints only:
nothing is trusted until the secure channel above has completed, and a device that lies about its
fingerprint simply fails channel binding.

## Hidden devices

A hidden device ([networking.md](networking.md#hidden-mode)) must not tell strangers who it is, also
when they connect to it. The order of the exchange above allows that, because the client goes first:
in step b the server has the client's proven identity before it has sent anything of its own. A
hidden server checks there whether the client's fingerprint is on its list, and closes the
connection if not.

What a stranger gets is the server's half of a TLS handshake: random numbers, a certificate whose key
was made for this connection, a signature by that key, and the choice of `way2go/2`. The other fields
of the certificate are the same on every device. After that comes not one byte, no TLS alert either,
and the connection closes. A client that asks for `way2go/1` proves nothing that counts, so it is always
a stranger.

A client that had a transfer or a question here when the device was hidden is let in until 3 minutes after
that has ended, and gets answers about that only. It knows who this is already, but after the end it
does learn that this device is still at this address, as long as it proves its identity again.

- **Knowing a trusted device's fingerprint or public keys does not help.** The check comes after the
  signature. Without the private keys, a client that claims a trusted identity fails like one that
  claims any other or sends nonsense, so it does not even learn who is on the list.
- **Relaying does not help.** A trusted device signs the exporter value `E` of its own connection. An
  attacker that gets it to connect cannot use that signature on a connection to the hidden device,
  where `E` is different.
- **Connecting and sending is not hidden.** Here the hidden device is the client, and goes first: whoever
  answers at that address learns its fingerprint and public keys, even if it then fails to prove that it
  is the pinned device. The device's name follows only after that proof (or, without a pinned
  fingerprint, right away, to show it next to the code).

Tests: [`core/tests/hidden.rs`](../core/tests/hidden.rs).

## Transfers

- Uploads need both a per-file token (128 random bits) and a connection whose channel binding
  proved the same fingerprint as the offer, so a stolen token is useless to another device.
- Tokens and the PIN are compared in constant time. Five wrong PINs from one address lock offers
  from it out for 60 seconds, and 20 wrong PINs from all addresses within a minute refuse every
  PIN offer for the rest of that minute (see [threat-model.md](threat-model.md) for the limits of this).
- File names from the network are validated against Windows and Unix rules and rejected, never
  rewritten, so no name can reach outside the save folder.

## Sharing with a browser

For someone without Way2Go, the app can open a page on the sending device that any browser can
download from ([`core/src/webshare`](../core/src/webshare)). **This is weaker than `w2g-pq1`**, and the
app says so next to the QR code. It is a separate server with its own TLS settings, open only while the
user shares something. The channel between two Way2Go devices is unchanged and never falls back to it.

What is missing, and why:

- **The browser cannot check who it is talking to.** A browser trusts certificates of public
  authorities, which cannot exist for a private address, and it has no way to do Way2Go's channel
  binding or show its verification code. So the page has a throwaway self-signed certificate (ECDSA
  P-256, new for every share, for this device's addresses) and the browser shows a warning. Someone
  who controls the network (attackers A1 and A3 in the threat model) can stand in between with a
  certificate of their own, and then read the code and the files, or change them. The warning looks
  the same either way.
- **The key exchange is post-quantum only if the browser is.** The page prefers X25519MLKEM768 and
  uses it whenever the browser offers it, even if the browser guessed otherwise in its first message.
  Browsers without it get X25519 alone, which a future quantum computer could break in a recording made
  today. The app shows which of the two each visitor has.
- **No end-to-end file check.** TLS protects every byte on the way, but the browser does not compare
  a hash with the sender. If a file changes while it is being sent, the last byte is held back, so the
  browser reports a failed download instead of keeping a mixed file.

What it still guarantees:

- Someone who only listens on the network, such as anyone on an open Wi-Fi, learns neither the files,
  their names nor the code.
- TLS 1.3 only, with the same AES-256-GCM and ChaCha20-Poly1305 suites, no resumption, tickets or early
  data.
- Nobody gets in without the code: 60 random bits, new for each share, compared in constant time and
  with few tries. It is swapped for a 256-bit session token in a `__Host-` cookie that scripts and
  other sites cannot use.

If it matters who receives the files, or the network is not yours, install Way2Go on both devices.

## File integrity

Each file is hashed with SHA-256 while it is written to a `.way2go-part` file. The file is renamed into
place only if the hash matches the value the sender sends after the last byte. A small file that
arrives in a [batch](protocol.md#batches-of-small-files) is checked the same way, before any of it
is written.

## Crypto agility

Every hello and channel-binding message names its suite (`w2g-pq1`). A future suite (for example,
pure ML-KEM-1024 or a different signature scheme) gets a new name; devices refuse suites they do
not know rather than falling back.

## Known limitations

See [threat-model.md](threat-model.md) for the full list with status. In short:

- The TLS session certificate is classical (Ed25519). Identity is post-quantum through the hybrid
  channel-binding signatures, so a forged certificate gains an attacker nothing.
- An optional receive PIN is a usability gate, not a cryptographic secret.
- Discovery hellos are signed with Ed25519 only, so a hello cannot prove its fingerprint (see
  Discovery above).
- The 60-bit code protects one first contact with probability 1 - 2^-60 against an active attacker
  only if the users really compare it. A user who confirms or accepts without looking is not
  protected; the QR code avoids that.
- Way2Go does not protect files after they are saved; they are ordinary files on disk.
- Sharing with a browser has none of the identity checks above, and is post-quantum only with
  browsers that support it (see Sharing with a browser).
