# Way2Go threat model and security review (v0.2)

> **This is an internal review by the Way2Go project, not an independent security audit.** It was
> written by the project (with AI-assisted code review) while preparing v0.2, from the source
> code in this repository. Nobody outside the project has checked it. Please read it as a map of
> what we think the risks are, and tell us where it is wrong: see [SECURITY.md](../SECURITY.md).

Last reviewed: December 2026, for v0.3.2 (the code and the published Windows and Android files) and for
v0.6.0 (the code, the published files, the libraries, the website and the release workflows). Design details: [crypto.md](crypto.md) and
[protocol.md](protocol.md).

## Contents

1. [What Way2Go protects](#1-what-way2go-protects)
2. [Trust boundaries](#2-trust-boundaries)
3. [Attackers](#3-attackers)
4. [Review by area](#4-review-by-area)
5. [Findings and their status](#5-findings-and-their-status)
6. [Assumptions and out of scope](#6-assumptions-and-out-of-scope)

How to read section 4: each area lists the threats (tagged with STRIDE: **S**poofing,
**T**ampering, **R**epudiation, **I**nformation disclosure, **D**enial of service, **E**levation of
privilege), the controls that exist, what risk remains, and its status. Finding ids (W2G-xx) point
to the table in section 5.

## 1. What Way2Go protects

| Asset | Why it matters |
| --- | --- |
| File contents and names in transit | The reason the app exists. Must stay confidential and unmodified, also against "record now, decrypt later" with a future quantum computer. |
| Device identity secret keys (Ed25519 + ML-DSA-65) | Whoever holds them can pose as the device to every device that trusts it. |
| Pinned / trusted fingerprints | Decide who may skip the verification code. Tampering with them lets an attacker in later. |
| Receive PIN | Gate against unwanted offers. |
| The save folder and the rest of the file system | Received files must land only where the user chose and never overwrite or escape it. |
| Availability of receiving | A user should be able to receive when they want to. |
| Settings and transfer history | Reveal who the user exchanged files with and when (history keeps no paths, addresses or fingerprints). |
| Release artifacts (exe, installer, APKs) | A tampered build defeats every other control. |

## 2. Trust boundaries

```
 +---------------------- device ----------------------+        local network / hotspot
 | Flutter UI  <--FRB-->  Rust core (way2go_core)     |   UDP 52020 (hellos, untrusted)
 |   settings.json, history.json (app data dir)      | <-------------------------------->
 |   identity blob (Keystore / DPAPI secure storage) |   TCP 52020: TLS 1.3 X25519MLKEM768
 |   save folder (Downloads/Way2Go)                  | <-------------------------------->
 +----------------------------------------------------+        other Way2Go devices
            ^ OS: other apps, malware, backups                 ^ attacker on the same LAN
 Build & release: GitHub Actions, crates.io, pub.dev, npm, Flutter SDK, Gradle, SignPath
```

1. **Network to core.** Every UDP datagram and every byte before channel binding completes is
   hostile. After channel binding, the peer is a *proven identity* but not necessarily a *wanted*
   one: anyone can generate an identity.
2. **Core to UI.** Names, file names and codes from peers are shown to the user; they are cleaned
   in the core (control and bidi characters removed, lengths bounded).
3. **App to operating system.** Secret keys go to platform secure storage; settings, history and
   received files are ordinary files readable by the user's account.
4. **Source to release.** Dependencies, CI actions and toolchains run with access to signing
   material in the release workflow.
5. **GitHub to app (optional).** Only if the user turned on **Check for new versions**, or pressed
   **Check now**, the app asks `api.github.com` over HTTPS for the newest release
   ([what is sent](app-storage.md#update-checks)). The answer is hostile input: 10 seconds and
   256 KB at most, no redirects, and only a version number of the form `1.2.3` is taken from it. A
   false answer can at worst name a version that does not exist, or hide one that does. Nothing is
   downloaded or run, and the page that **See what's new** opens is fixed in the app.
6. **Browsers to core (optional).** Only while the user shares files with a browser, a second server
   answers on TCP 52021. Every request is hostile, also from someone who has the code: a browser
   proves no identity (see 4.14).

## 3. Attackers

| Attacker | Can | Cannot (assumed) |
| --- | --- | --- |
| **A1 Same-LAN active attacker** | See, drop, inject, reorder and redirect any packet (ARP spoofing, rogue DHCP, spoofed hellos); run many identities and IP addresses; precompute offline. | Break X25519 *and* ML-KEM-768, or Ed25519 *and* ML-DSA-65, or SHA-256. |
| **A2 Malicious peer** | Run a modified Way2Go, complete channel binding with its own identity, send crafted offers, names, paths and bodies. | Prove someone else's identity. |
| **A3 Malicious hotspot host** | All of A1, and it is the router: it controls addressing, client isolation and multicast forwarding. | Same as A1. |
| **A4 Local malware / other apps** | Read files the user can read; on rooted or unlocked devices, much more. Other Android apps without root: only what Android exposes (public storage, backups if enabled). | Read Android Keystore-protected or DPAPI-protected secrets without running as the user (Windows) or rooting the device (Android). |
| **A5 Supply chain** | Publish a malicious version of a dependency or GitHub Action, or a hijacked tag; tamper with a download in transit. | Change a pinned commit SHA or a crates.io checksum in `Cargo.lock`. |
| **A6 Future quantum attacker** | Decrypt recorded classical key exchanges; forge classical signatures. | Break ML-KEM-768 / ML-DSA-65 (assumed). |

## 4. Review by area

### 4.1 TLS and post-quantum key exchange (`core/src/tls.rs`)

- **Threats:** I (passive recording, A6), T/S (MITM, A1), D (handshake floods).
- **Controls:** TLS 1.3 only (the `tls12` feature is compiled out); one key-exchange group,
  X25519MLKEM768 (RFC 10024, published August 2026; FIPS 203 ML-KEM); AES-256-GCM and
  ChaCha20-Poly1305 only; both sides re-check the negotiated group (`ensure_post_quantum`).
  rustls 0.23.49 with aws-lc-rs 1.20 (AWS-LC). **v0.2:** no
  session resumption, tickets or 0-RTT (no replay surface, no per-client cache); the client
  accepts only Ed25519 `CertificateVerify`, so no RSA/ECDSA parsing is reachable; the session
  certificate key is wiped on drop.
- **Residual risk:** the TLS certificate is classical and unauthenticated by design; identity
  comes from channel binding (4.3). The certificate parser (webpki in rustls) is still reachable
  by any peer. A full handshake costs the receiver an ML-KEM encapsulation; floods are bounded
  by the connection limit (see W2G-05).
- **Status:** good.

### 4.2 Hybrid identity (`core/src/identity.rs`)

- **Threats:** S (forging a device, A1/A6), I (key theft, A4).
- **Controls:** every signature has an Ed25519 half and an ML-DSA-65 half (FIPS 204, pure mode);
  both must verify and both are always evaluated. Domain separation:
  `domain || 0x00 || message`, one domain per protocol step. Fingerprint: SHA-256 over
  length-prefixed public keys with its own domain. Public key sizes are checked before use.
  Secret serialization is held in `Zeroizing` buffers; AWS-LC wipes its key structures and the
  PKCS #8 document and seed buffers on drop.
- **Residual risk:** the blob crosses into Dart as a byte list that Dart cannot reliably wipe
  (W2G-12). Ed25519 keys are not checked for small order; that only lets a peer make its *own*
  identity weaker, and the ML-DSA half must still verify.
- **Status:** good.

### 4.3 Channel binding (`core/src/channel.rs`)

- **Threats:** S/T (MITM relaying or splicing two sessions, A1), D (slow peers).
- **Controls:** each side signs the RFC 8446 exporter `E` of *its* TLS session (RFC 9266-style
  channel binding), so a signature cannot be moved to another session. The server checks the
  client before revealing its own identity. Pinned fingerprints are checked before anything else
  is sent. **v0.2:** exporter label and domains moved to `v2`; signatures also cover the nonce
  commitment and server nonce; messages bounded to 16 KiB (reveal: 256 bytes) before allocation;
  the whole exchange must finish within 10 seconds (a peer that connects and goes quiet is dropped).
- **Residual risk:** a peer's identity is proven, not vetted: any LAN device can make one (W2G-07).
- **Status:** good.

### 4.4 Verification code strength (`core/src/sas.rs`, `core/src/channel.rs`) - W2G-01

- **Threats:** S/T/I on first contact (A1/A3 sitting between two devices that have never met).
- **Finding (v0.1, High):** the 60-bit code was a hash of the two fingerprints only, and every
  device broadcasts its fingerprint. An attacker could find identities M1, M2 with
  `code(A, M1) == code(M2, B)` by a birthday search of about 2^30 identities per side, varying
  only the cheap Ed25519 half, offline and before the victims connect (roughly 10^5 CPU-seconds;
  memoryless with parallel collision search). With it, both users would see matching codes while
  the attacker read and could alter every file. The documentation's "2^60 work" claim was wrong.
- **Fix (v0.2):** commit-then-reveal of one 256-bit nonce per side inside channel binding, as in
  SAS-based authenticated key agreement (Vaudenay 2005; Pasini-Vaudenay 2006), ZRTP and Bluetooth
  numeric comparison. The code hashes `E`, both fingerprints and both nonces; it is fresh for
  every connection. An attacker succeeds with probability about 2^-60 per attempt and can
  precompute nothing. Argument and tests: [crypto.md](crypto.md#why-the-code-needs-the-nonces-fixed-in-v02).
- **Compatibility:** negotiated with ALPN `way2go/2`. 0.1 peers are refused in both directions
  with a clear error; there is no fallback, because a fallback would let an attacker downgrade
  two 0.2 devices to the weak code.
- **v0.2.1 (W2G-16):** the sender's user must confirm the code as well, before file names,
  the PIN or any file leave the device. Until then only the receiver's user was asked, which
  protected the receiver but not the sender. A receiver that cannot do this step is refused, with
  no fallback ([protocol.md](protocol.md#comparing-codes-first)).
- **Residual risk:** users who confirm without comparing are unprotected (the QR code avoids
  this). Each failed attempt is visible as mismatching codes, so the UI should say clearly that
  a mismatch means "do not accept".
- **Status:** fixed in v0.2.

### 4.5 Upload tokens, session ids and the PIN (`core/src/transfer/server.rs`)

- **Threats:** S (uploading into someone else's session), D/E (guessing the PIN, A1/A2).
- **Controls:** session ids and per-file tokens are 128 random bits from AWS-LC; uploads also
  require the channel-bound fingerprint that made the offer, so a leaked token is useless to
  another device; tokens and PIN are compared with `verify_slices_are_equal`; five wrong PINs
  from one IP lock that IP out for 60 seconds; one session at a time.
- **Residual risk:**
  - W2G-06: the lockout is per IP address, and a LAN attacker can use many addresses and
    identities, so a short PIN can be brute-forced in minutes; failed attempts are not shown to
    the user. The comparison leaks the PIN length (it returns early on a length mismatch).
  - W2G-03: until v0.2's storage work, the PIN is stored in plain text in `settings.json`.
  - W2G-07: any device can prompt the user with offers (no rate limit, no "only trusted devices").
- **Status:** PIN in secure storage, trusted devices and a receive toggle are part of v0.2's
  trusted-devices work; W2G-06 and the offer rate limit are open (see section 5).
- **Status after v0.2:** W2G-03 fixed (PIN in secure storage, 0.1 PIN migrated). W2G-07 fixed:
  trusted devices, **Only accept from trusted devices** and a **Receive files** switch. W2G-06
  mostly fixed: PINs and tokens are compared as SHA-256 digests in constant time (no length
  leak); wrong PINs are remembered for at most 256 addresses; and on top of the per-address
  lockout, 20 wrong PINs from all addresses within a minute refuse every PIN offer for the rest
  of that minute. Still open: failed attempts are not shown to the user, and a 4-digit PIN stays
  weak against a patient attacker, so trusted devices are the stronger control.
- **v0.2.1:** questions to the user are limited per address and in total (W2G-19), the accept
  screen always shows one offer and never swaps it for another, and its buttons ignore taps in the
  first half second (W2G-20). "Only accept from trusted devices" is enforced in the core before
  the offer is read (W2G-21). The PIN goes only to a receiver whose identity or code was confirmed.
- **v0.6.0, accepting automatically** (`incoming.dart`): the user can turn it on for a trusted device, after a
  screen that says what it means. It is decided when an offer arrives, from the trusted list at that moment, and
  every doubt ends in a question: text, a file that can run code or hides its type, an empty offer, less than
  1 GiB left after the files, settings that could not be read, another question on screen, or another device's
  transfer that would end. The core has checked the identity, the PIN and "only trusted" before.
  *Residual risk:* whoever uses that device can put files here unasked, down to the last free GiB, and what is not
  recognised as risky (4.17), such as an archive, is saved like a photo. Removing trust does not stop a transfer
  that is already running.
- **Review of v0.6.0:** a question to the user now ends by itself after 3 minutes. Accepted offers no longer
  count towards the limit for everyone, which let someone with many addresses keep the user's own devices from
  asking. A connection that broke right after a file with a wrong hash left the receiver "busy" until its user
  cancelled (W2G-35). The PIN is left out of debug output. **Codes match**, on both sides, ignores taps in the
  first half second like **Accept**, and a double click on **Accept** no longer cancels the transfer (W2G-33).
  A trusted device that may send without asking can also learn which files are in the save folder, by offering
  names and hashes, without anyone at the screen.

### 4.6 Discovery (`core/src/discovery.rs`, `core/src/scan.rs`)

- **Threats:** S (fake devices in the list, A1), D (floods, list squatting), reflection.
- **Controls:** hellos are signed with Ed25519 (casual spoofing only; a hello cannot prove its
  fingerprint) and are treated as hints: a send to a listed device pins the hello's fingerprint,
  so a spoofed entry fails channel binding. Multicast TTL 1; datagrams bounded to 2 KiB; names
  cleaned; unicast replies at most once a second per address. The subnet scan proves every hit
  over the full secure channel.
- **Residual risk:**
  - W2G-08: the peer map and the event channel are unbounded; a flood of hellos with fresh
    identities (one Ed25519 key each) grows memory and floods the UI list. Unsigned datagrams
    with another version produce "incompatible device" events without a rate limit.
  - W2G-09: the first hello for a fingerprint wins; an attacker announcing a victim's
    fingerprint with its own key keeps the real device out of the list (denial of service only).
  - W2G-10: the reply limit is per address *and port*, and replies go to any source, so the
    service can be used as a weak (about 1:1) reflector.
- **Status:** rate limiting of discovery is part of v0.2's network-reliability work; W2G-09 and
  W2G-10 are open.
- **Status after v0.2:** W2G-08 fixed: datagrams over 1,472 bytes or not shaped like JSON are
  dropped before parsing, each source IP gets a token bucket (burst 8, then 4 per second) before
  signature checks, the device list holds at most 256 devices and "update needed" events come at
  most once a minute per IP ([networking.md](networking.md#limits-that-keep-discovery-safe-on-a-shared-network)).
  The event channel is still unbounded in type, but its rate is now bounded by these limits.
  W2G-10 fixed: replies go only to private, link-local or same-network addresses, at most one per
  second per IP (any port) and 16 per second in total. W2G-09 mostly fixed: a hello carries only
  the Ed25519 key, so anyone could sign a hello claiming another device's fingerprint. When two
  keys claim one fingerprint, discovery now opens a secure connection to both and lists only the
  one that proves the full hybrid identity, then drops hellos signed with any other key (at most
  4 checks at a time, one round per fingerprint per 10 s, 256 remembered keys). Still open: a
  device's own genuine hello can be re-sent from another address to point its listing there
  until its next hello (sends are pinned to the fingerprint, so this can only make a send fail
  with "wrong device"), and a full device list keeps the devices it has, so
  a flood can still hide devices from the list (denial of service only; the QR code and typed
  addresses still work).
- **v0.6.0, hidden mode** ([networking.md](networking.md#hidden-mode), [crypto.md](crypto.md#hidden-devices)):
  - *Threat:* I (A1 and A3 record the name and fingerprint of every device on a public Wi-Fi, and recognise a
    device again elsewhere).
  - *Controls:* while hidden, no datagram leaves the device, also not as an answer, and no secure check or scan
    starts that others could provoke. On a connection the client proves its identity first; if it is not one of
    the admitted devices, the connection closes without another byte, and the same way whoever it claimed to be.
    The TLS certificate is new for every connection. A damaged settings file starts the app hidden, and the app
    never shows "hidden" unless the core confirmed it.
  - *Residual risk:* the open port with Way2Go's kind of TLS handshake, the multicast membership and the IP
    address remain visible, so others can tell that some Way2Go device is there. While the QR code is on screen,
    everyone who connects gets an answer (not with "only trusted" on). For 3 minutes after its transfer ended, that
    sender can still learn how it ended. Sending is not hidden: whoever answers at the address learns this device's
    fingerprint. Lists of other devices keep it for up to 16 seconds.
- **Review of v0.6.0:** a device that says it needs another version was listed and shown without a limit, so
  one device on the network could fill the home screen and the memory with them. Now at most a few are kept, and
  their texts are cleaned and cut (W2G-32).

### 4.7 Malformed input and resource exhaustion

- **Threats:** D, E (memory corruption is excluded by `unsafe_code = forbid` in Way2Go's own
  code; AWS-LC is C).
- **Controls:** every length is bounded before allocation (auth frames 16 KiB, offers 4 MiB and
  10,000 files, small bodies 4 KiB, file ids 64 characters, datagrams 2 KiB); JSON via serde with
  typed structs; strict hex (v0.2: a leading `+` is no longer accepted); pairing links must name
  a unicast address and a non-zero port (v0.2); timeouts on connect (10 s), handshake (15 s),
  channel binding (10 s, v0.2), headers (30 s), upload idle (30 s), session idle (120 s);
  at most 32 connections.
- **Residual risk:** W2G-05: the 32-connection limit is global and the handshake timeout is
  15 seconds, so one LAN host can hold every slot and block receiving. W2G-11: an authenticated
  but idle HTTP keep-alive connection has no idle timeout.
- **Status:** open (transfer server).
- **Status after v0.2:** W2G-05 fixed: at most 8 connections per IP address (enough for 3
  uploads, an offer and 3 reconnects), TLS handshake limited to 10 s, then channel binding to
  10 s more (W2G-02). W2G-11 fixed: kept-alive connections close after 20 s idle; while a
  resuming sender re-hashes a large part it keeps its connection alive with a small
  `GET /api/v1/info` every 5 s.
- **v0.2.1:** JSON bodies must arrive within 15 s (W2G-17), and checking an offer's names
  uses a small, fixed amount of memory per file and runs off the network threads; a path is
  limited to 4,096 bytes (W2G-18). Error answers are bounded and cleaned before they are shown.
- **v0.3.3:** the receiver closes connections from internet addresses before the TLS
  handshake, and discovery ignores their datagrams (W2G-27). Allowed are loopback, private and
  link-local addresses, 100.64.0.0/10 (Tailscale, but also carrier networks) and the device's own
  networks.
- **v0.4.0, batches of small files** ([protocol.md](protocol.md#batches-of-small-files),
  `core/src/transfer/server/batch.rs`): a new binary format that is read from the network.
  - *Who can reach it:* only the device whose offer the user accepted, on a connection that proved
    its fingerprint, in a session where both sides agreed on batches. Each file needs its token,
    compared in constant time. Another device on the Wi-Fi gets `403`, and learns nothing more.
  - *Malformed or hostile input:* there are two length fields of one byte, each checked against 64
    before it is used; a file's size comes from the accepted offer, not from the batch. A body
    without `Content-Length` or over 8.02 MiB is refused before it is read. Memory for a file is
    set aside only once its first bytes arrive, and a batch holds at most five files of 1 MiB. With
    8 connections per address that is 40 MiB at most, for the one accepted sender. Since v0.6.0 more
    files of a sender that is not trusted are saved at once, up to the whole batch (64 MiB in all).
    Anything that does not fit the format ends the request.
  - *Trickling:* as with single uploads, 30 seconds without a byte ends the request. A sender that
    sends one byte now and then keeps its own accepted session busy, which the user can cancel.
  - *Tampering and mix-ups:* a file is saved only if its bytes match the hash that follows them, and
    under the checked path from the offer, through the same functions as single uploads (links,
    protected folders, no replacing). A repeated file is saved once, and cannot be changed by
    sending it again with other bytes.
  - *False confirmations:* the answer goes out only after every file is flushed to disk and in
    place. The sender compares the ids in the answer with what it sent, and counts a file as sent
    only with that file's own `204`.
- **v0.6.0, files that are already there** ([protocol.md](protocol.md), `server/same.rs`): a new request of at most
  128 entries and 32 KiB. Each file is compared once per session, lookups stop after 2 seconds, and reading stops
  when the transfer is cancelled, so a peer cannot make the other side read without end.
- **Review of v0.6.0:** discovery is stricter than the receiver: it does not count 100.64.0.0/10 as nearby
  unless the device itself is on such a network. Way2Go also does not connect *to* internet addresses any more,
  which a pairing link could name. Text from the other device is cleaned and cut in every error message.

### 4.8 File system (`core/src/transfer/paths.rs`, server)

- **Threats:** T/E (path traversal, overwriting, reserved names, symlinks), D (disk filling), I (finding out what
  is in the save folder).
- **Controls (v0.1):** names from the network are validated against Windows and Unix rules and
  rejected, never rewritten; unique names; data goes to a `.way2go-part` file and is renamed only
  after its SHA-256 matches.
- **v0.2:** hardened further by the filesystem-hardening and resumable-transfer work (see that
  work's notes in the changelog). Resumable transfers add stored partial state, which must be
  bound to the sender's fingerprint and re-verified by hash.
- **Residual risk:** received files are ordinary files; Way2Go does not scan them, and only warns by
  their names (4.17). Windows marks
  downloaded files with Mark-of-the-Web only if the app sets it (not done).
- **Status:** in progress in v0.2 (other workstream).
- **Status after v0.2:** done. Look-alike separators and dots (after NFKC), bidirectional
  overrides, 8.3 short names and more device-name forms are refused; entries that clash on
  case-insensitive or normalisation-insensitive file systems are refused; folders are created one
  at a time and existing links, junctions and non-folders are refused; data is written through the
  handle from an exclusive create and finished with a no-replace hard link (or an exclusive
  placeholder); free space is checked before the user is asked; leftover part files are swept
  without following links. Resumed uploads are bound to the session's proven fingerprint and file
  token, and the receiver rebuilds the hash from its own bytes. Details in
  [protocol.md](protocol.md#offer). Mark-of-the-Web is still not set.
- **v0.3.3:** nothing received goes into the folder the program runs from, or anywhere inside
  it (`protected_dirs`). Windows looks for libraries there first, and the portable version can be
  unzipped into or below the save folder, so a sender could have placed a library that runs at the
  next start (W2G-25). The app does not offer that folder as the save folder either. A save folder of
  its own inside the program's folder is allowed, because a sender cannot leave the save folder.
- **v0.6.0:**
  - *Mark of the Web* (W2G-28): files from a device that was not trusted when the user accepted get the
    `Zone.Identifier` stream with the internet zone, before they get their final name. Files from trusted devices
    do not. FAT and exFAT cannot store it, and a file that was already there keeps what it had.
  - *Dates:* only the time of the last change, only between 1980 and a day from now, set through a handle that was
    checked not to be a link. The sender's dates travel, encrypted, with the offer, so the receiver sees them before
    accepting.
  - *Files that are already there:* a file counts as there only if its size and SHA-256 match, it is a regular file
    and it did not change while it was read; in any doubt the new one is saved. Two files of one offer never
    become one.
  - *Residual risk:* a trusted sender learns which of the files in an accepted offer exist here. For others the
    answer comes after a time that depends only on the file's size, but load on the disk or processor can still leave
    small differences. Each try is a file in a transfer the user accepted. A receiver can falsely claim to have a
    file, as it could always claim to have saved one.
- **Review of v0.6.0:** an offered folder with the name of a file that is already there was refused, which told
  the sender, before anyone accepted, that the file exists. It now goes to a numbered folder (`pay (1).pdf`), and
  links are still refused (W2G-36). Names that are too long for the disk are cut instead of failing.

### 4.9 Local storage of keys, settings and history

- **Threats:** I/T (A4 reading or changing keys, trust lists or settings; cloud backups).
- **Controls:** the identity blob is stored with `flutter_secure_storage` (Android Keystore,
  Windows DPAPI for the user). History keeps no paths, addresses or fingerprints and can be
  turned off.
- **Residual risk:**
  - W2G-03: PIN in plain text (fixed by v0.2's PIN-in-secure-storage work).
  - W2G-04: Android backup is not disabled, so `settings.json` and `history.json` can go to cloud
    backup and device-to-device transfer; a restored secure-storage entry whose Keystore key did
    not travel can also fail to decrypt.
  - Trusted fingerprints (v0.2) are integrity-critical: if they are stored in a plain file,
    malware running as the user could add itself. Under assumption A4 (it can already read every
    received file) this is accepted, but the list should live in secure storage or carry a MAC
    keyed from it.
- **Status:** W2G-03 in v0.2; W2G-04 open (Android manifest).
- **Status after v0.2:** W2G-03 fixed. W2G-04 fixed: `allowBackup="false"` and data extraction
  rules exclude every domain from cloud backup and device-to-device transfer. An identity that
  cannot be decrypted is reported, never silently replaced, and the plugin's wipe-on-error is off
  ([app-storage.md](app-storage.md)). Trusted devices live in a plain `trusted.json` in the app
  folder, without a MAC: accepted under A4 for now. The user's groups of devices (v0.5) are in `groups.json`
  next to it. Being in a group vouches for nobody: a device that is not trusted still has its code compared,
  one code at a time, and one that uses a trusted device's name with another identity can't be ticked.
- **Review of v0.6.0:**
  - If the record of the identity was damaged *and* secure storage came back empty, a new identity was made
    without a word. The app now asks (W2G-37). **Reset identity** also works after Android has lost its key, and the
    app overwrites its own copy of the secret after the start (part of W2G-12).
  - Two settings changed quickly one after the other could undo each other, also **Only accept from trusted
    devices** (W2G-37). A damaged settings file is kept as `.bak` when it is replaced.
  - *Open, W2G-44:* on Windows the storage plugin writes its file in place. If the PC loses power or the disk is
    full at that moment, the identity can be lost. This happens only when a PIN or the identity is saved, and the app
    then says so and asks. A fix belongs in the plugin.

### 4.10 Files and text from other apps (`ShareReceiver.kt`, `drop_target.cpp`)

- **Threats:** I (another Android app, A4, shares something that makes Way2Go send its own private
  files), T/E (a file name that escapes the folder or hides its type), D (filling the storage).
- **Controls (v0.3):** the share entry point accepts only `content://` items and refuses Way2Go's
  own providers and `file://` paths; names are reduced to a plain file name without control or
  bidirectional characters and always stay in the share's own folder; at most 10,000 items;
  copying stops while 200 MB are still free. Files and names are shown, and nothing is sent until
  the user picks a device. Copies are deleted when the transfer is over, and at the next start.
  Way2Go has a single activity (`singleTask`), so a share cannot start a second copy of it.
  On Windows only real files and folders (`CF_HDROP`) are accepted, always as a copy.
- **Controls for text (v0.4.0):** shared text and links are read only if there are no files, are
  refused above 64 KiB, stay in memory and are never logged. The home screen shows the first lines,
  without invisible characters, before the user picks a device.
- **Residual risk:** any app can bring Way2Go to the front with files of its choice; the user must
  notice that they did not share them.
- **Review of v0.6.0 (Android):** an app that shares a file and never delivers it no longer holds up the shares
  of others, very long names no longer keep the phone busy, and options for Flutter in an incoming intent are
  ignored. On Android 12 and newer, other apps cannot draw over Way2Go (W2G-40). Older versions
  have no way for an app to ask for that.

### 4.11 Notifications and running in the background (`notices.dart`, `tray_icon.cpp`, `single_instance.cpp`)

- **Threats:** S/T (a device name that imitates another message or hides text), I (someone looking
  at the screen learns what is sent), T (a click meant for something else accepts an offer), D
  (another program on this PC keeps Way2Go from starting or closes it).
- **Controls (v0.3):** notifications hold no file names, paths, addresses or verification codes, and
  of text only that it is text, not even its length.
  Device names lose control, invisible and bidirectional characters and are cut to a fixed length.
  A notification can only open the app: accepting still needs the code on screen, and the Accept
  button stays off for half a second each time Way2Go comes to the front. Android notifications
  are private on the lock screen. On Windows, starting Way2Go again only sends the running copy a
  message that says "show your window"; it carries no data, so a second copy cannot pass on
  files, options or commands. There is no autostart: Way2Go runs in the background only after the
  user started it and chose to keep it running, and its icon shows that it does.
- **Residual risk:** any program of the same Windows user can send that message, close Way2Go or
  hold its mutex so that it starts slowly (5 seconds) or, by also imitating its window, not at all.
  Such a program (A4) can do far worse directly. On Windows, the lock screen may show device names
  in notifications, as the user set it in Windows. While Way2Go runs in the notification area it
  keeps announcing this device and accepts offers, as it does with its window open.
- **Status:** good.

### 4.12 Logging

- **Controls:** the core does not log itself; history is minimal; `Debug` output of identities shows
  only the fingerprint and never secret keys; errors carry no tokens, PINs or keys.
- **Residual risk:** rustls's `logging` feature is on; with a debug logger installed it logs
  handshake steps (no secrets; no key log file is configured). Error strings for invalid paths
  include the offending file name, which the sender chose.
- **Status:** good; drop the rustls `logging` feature in release builds when convenient.
- **Status after v0.2:** unchanged; the rustls `logging` feature is still on.
- **Review of v0.6.0:** the published Android app did have a logger: the bridge library installs one by default,
  at the most detailed level. TLS handshakes, with the certificates in them, went to the system log, which other
  apps cannot read but a connected computer can. No keys, PINs, file names or contents (W2G-39). Released apps now
  have no logger.

### 4.13 Supply chain and release integrity

- **Threats:** T/E (malicious dependency, action or toolchain; tampered download, A5).
- **Controls:** `Cargo.lock` with crates.io checksums; few, mainstream dependencies; draft
  releases published by hand; `SHA256SUMS.txt` and GitHub build-provenance attestations; Android
  release builds refuse the debug key; Windows signing via SignPath once approved. **v0.2:** CI
  actions pinned to full commit SHAs and kept current by Dependabot with a 5-day cooldown; CI
  checkouts do not keep the token; `cargo-deny` checks RustSec advisories, yanked crates,
  GPL-3.0-compatible licences, a banned second TLS/crypto stack and crates.io-only sources; npm
  audit and registry signature checks for the website.
- **Residual risk:** W2G-13: `release.yml` and `website-deploy.yml` still use tag-pinned actions,
  including in jobs that hold the Android keystore, the SignPath token and `contents: write`.
  Releases are unsigned on Windows until SignPath is approved, so SmartScreen and some antivirus
  engines will warn. Dart packages have no automated advisory gate (Dependabot alerts only).
  Builds are not yet reproducible.
- **Status:** CI hardened in v0.2; release workflow pins open (W2G-13).
- **Status after v0.2:** W2G-13 fixed: every action in `ci.yml`, `release.yml` and
  `website-deploy.yml` is pinned to a commit SHA, checkouts keep no credentials, workflows grant
  no permissions by default, the release build uses no caches, APK permissions are checked against
  an allowlist and the Visual C++ runtime's Microsoft signature is checked
  ([release-safety.md](release-safety.md)). **v0.2.1:** the job that builds the APKs no
  longer sees the Android signing key; a separate job without any build code signs them
  (W2G-24). The Gradle download is checked against its published SHA-256, and Dart package
  updates wait 5 days like the others. Windows signing through SignPath is deliberately
  deferred by the maintainer, so SmartScreen and antivirus warnings remain likely until then.
- **Review of v0.6.0:** the build tool for the Rust library ignored its lockfile, so seven of its packages were
  whatever was newest on the day of the release (W2G-34). The compiler was not fixed either, a package with
  other content than its lockfile says only gave a warning, and the Cloudflare token was in the same job as all of
  the website's build code (W2G-41). All four are fixed. An unused library, `dartjni.dll`, is no longer in the
  Windows zip, and its folder may hold only the DLLs on a list. Every Windows build is started once before it can be
  published. The signing secrets are now in a GitHub environment that only tags named `v*` may use,
  and the Cloudflare ones in another that only `main` may use, so no other workflow run can read them (W2G-45,
  [release-safety.md](release-safety.md#where-the-secrets-are)). Whoever can push to `main` or push a tag can still
  use them. Still open: Gradle's libraries come over HTTPS from Google and Maven without a list of checksums.

### 4.14 Text and links from other devices (`link.rs`, `plain_text.rs`, `TextTools.kt`)

- **Assets:** what the text says (often a password or a code), and the user's browser.
- **Threats:**
  - I: a device in the middle, or one that only claims to be the receiver, gets the text; the text
    ends up in the history, a file, a log, a notification or another app;
  - S/T: text that looks like something else, with invisible or direction-changing characters; a link
    that seems to lead to another site (`https://bank.example@evil.example/`, look-alike letters, a
    backslash, an address written as a number);
  - E: a "link" that makes the system run a program, open a file or start another app (`file:`,
    `ms-settings:`, `intent:`, a UNC path, extra command-line arguments);
  - D: flooding the user with questions, or the app with huge text.
- **Controls (v0.4.0):**
  - Text goes through every check that files do. To a device the user has not verified, nothing is
    sent before the codes were compared. The sender asks what the device supports first, as it does for
    files, so an older device never gets the text. A device that claims not to know text can tell from
    the end of the connection that this was some, and nothing else.
  - 64 KiB at most, no control characters, nothing empty; the receiver checks before it asks. The
    text is handed to the app only after Accept. The app keeps the last 20 texts and does not let a
    new offer replace one the user has not read.
  - Characters that cannot be seen are left out of what is shown, and the user is told how many. That
    includes direction overrides and isolates, zero-width characters and tags. Joiners stay where
    scripts and emoji need them. **Copy** gives exactly what is on screen; the original is not kept, so
    nothing hidden can reach the clipboard.
  - A link can be opened only if it is the whole text. One parser, in the core and without `unsafe`,
    takes it apart: `http` or `https` only, no user name, no white space, control, hidden or backslash
    characters, a plain host name, IPv4 or IPv6 address, 2,048 bytes at most. It then writes the
    address again from the checked parts, in ASCII, with quotes and everything unusual
    percent-encoded. The host shown above **Open link** is the host in that address: in full, and
    with letters of other scripts in their `xn--` form.
  - Nothing opens or copies by itself, and links in longer text cannot be tapped. The address is
    checked once more right before the call. On Windows, `ShellExecuteW` can only be given an address
    that passed the parser, never a string from the app. On Android the link opens as a browsable
    `http(s)` page.
  - The text is never written to a file or a log. The history says "Text", without its length, which
    would help to guess a password. Types that hold text leave it out of their debug output.
  - On Android, copied text is marked as sensitive, because Way2Go cannot know that it is not a
    password. Android 13 and newer then do not show it on screen. The menu of a selection offers only
    Copy and Select all, not sharing or a web search.
- **Residual risk:**
  - The text reaches the other device with the offer, so a changed app there could read it even if
    its user declines. Way2Go's own app does not show it.
  - A link can still lead to a harmful site. The user sees which one, but Way2Go does not judge it. A
    name in one script that resembles another in the same script (`rn` for `m`) is not caught.
  - On Windows the clipboard history, and its sync if the user turned that on, may keep copied text.
    On either system, other programs can read the clipboard as usual.
  - If the connection breaks between Accept and the answer, the receiver has the text while the
    sender is told that it failed. Sending it again asks the user again.
- **Status:** good.

### 4.15 Sharing with a browser (`core/src/webshare`)

The user can let someone without Way2Go download files from a page on this device. The server is
separate from the transfer server, on its own TCP port (52021, or any free one), and is there only
while its screen is open. Why it is weaker than a transfer is explained in
[crypto.md](crypto.md#sharing-with-a-browser).

- **Threats:** S/T/I (someone in between shows a certificate of their own, A1/A3), I (guessing the
  code; a website open in a browser on the same network reaches the page; other files than the
  picked ones), T (a file name that runs as HTML or a script), D (holding connections open).
- **Controls:**
  - *Getting in.* A code of 60 random bits, new for each share, in the link behind the QR code or typed.
    Without it the page names neither the files, their number nor this device. Codes are compared in
    constant time; after 5 wrong ones from an address, or 1,000 in total, none are looked at for a
    minute.
    The code is swapped at once for a random session cookie (`__Host-`, `Secure`, `HttpOnly`,
    `SameSite=Strict`) and leaves the address bar.
  - *Websites.* The `Host` header must be this device's own address and port, which stops DNS
    rebinding. A form that `Sec-Fetch-Site` or `Origin` marks as coming from another site is
    refused, and browsers do not send the cookie along with requests from other sites, so those cannot
    start a download. The link itself may be opened from anywhere, but only as a page of its own, not in
    a frame or as a picture. The page cannot be framed.
  - *What is served.* Files are asked for by number, never by path. Only files the user picked are
    opened, when they are asked for, and only if they are still the same size and were not changed
    since. Links inside a picked folder are left out. Every file is an `application/octet-stream` attachment with `nosniff` and a sandbox policy,
    so none of them ever runs as part of the page.
  - *The page.* No JavaScript at all and a Content Security Policy that allows none. Names are escaped,
    without control, bidirectional or reserved characters. Nothing is cached.
  - *Limits.* Only private, link-local or same-network addresses; 10 connections per address and 32
    in total, with as many again kept for those who have the code; 16 KB of headers; no request bodies
    except 256 bytes for the code; time limits for the handshake, for each request and for a browser
    that takes no data (2 minutes); 64 sessions; the browser's name is only ever one of a fixed list.
  - *The end.* The page closes when the user stops it or leaves the screen, when Way2Go closes, and after 30
    minutes in which nobody with the code used it. A running download keeps it open that long, and ends
    when the page closes. Reading a file for a download stops when the browser leaves.
- **Residual risk:** an active attacker on the network can stand in between, because the browser
  cannot check the certificate and the user is told to go past the warning. The app says that this
  way is weaker, and to compare the address first, which does not help against ARP spoofing. Whoever
  has the code can pass it on, or download as often as they like until the share ends. The certificate
  names this device's addresses on its other networks to anyone nearby who connects. Browsers may
  keep the address in their history; the code in it is worthless once the share has ended. On a
  shared network, someone can still fill the connections meant for people without the code, or use up
  the 1,000 wrong codes a minute from many addresses, so that nobody new gets in. On Windows, closing
  the window can hide Way2Go in the notification area while the page stays open, until it is unused for
  30 minutes. Whoever has the code can also sign out other browsers by opening many sessions, as only 64 are
  kept.
- **Status:** good for what it is; use the app on both sides where it matters.

### 4.16 Android's local network permission (`LocalNetworkAccess.kt`, `local_network.dart`)

- **Threats:** D (without the permission Android 17 drops everything, and the app looks broken), S (an
  attacker on the network wants the user to believe something about the permission).
- **Controls:** whether it is missing comes only from Android, never from anything on the network. The
  card and the question are fixed texts. The button opens only Way2Go's own page in the Android
  settings. While blocked, the core sends and retries no more than usual and the scan stays off.
- **Effect on security:** a gain. Someone who declines keeps Way2Go off the local network for good,
  whatever the app does. Granting it gives Way2Go nothing it did not have before Android 17.
- **Residual risk:** Android's question speaks of nearby devices in general, and its group also covers
  Bluetooth and UWB permissions. Way2Go declares none of those, so it cannot get them.
- **Status:** good.

### 4.17 Files that can run code (`core/src/transfer/risk.rs`, `widgets/risk.dart`)

- **Threats:** E (A2 sends a program and the user opens it: once it runs, no protection of Way2Go
  matters), S (a program dressed up as a document, such as `invoice.pdf.exe`).
- **Controls:** the receiver's own core looks at the last extension of each name, after the same Unicode
  normalisation as the path rules, and compares it with fixed lists of programs, scripts, shortcuts,
  Android apps, Office files with macros and disk images. The lists follow what Outlook, Defender,
  Edge and Chromium block or warn about. The review of v0.6.0 added 21 endings, such as `.ppkg`, `.udl`, `.wcx`
  and more kinds of Access files, and invisible characters can no longer hide that a name is disguised. Before accepting, the user sees how many there are, of what
  kind and what to do, and those files come first in the list, the deceptive ones on top. The marks
  stay after the transfer. Each new offer starts at the top of the screen, where the warning is, and
  for a deceptive name from an untrusted device **Accept** does not stand out. The sender has no say in it: nothing about this is on the network. The
  text is stronger for a device that is not trusted, and stays for a trusted one, because trust
  proves who sends and not what. The name's real ending is always visible (W2G-26).
- **Not flagged, on purpose:** web pages and pictures (`html`, `svg`), archives (`zip`) and the old
  Office formats (`doc`, `xls`, `ppt`). They are everyday files, and a warning that is always there is
  one nobody reads.
- **Residual risk:** it goes by the name only. A program in an archive, a document that attacks its
  viewer, or a file the user renames gets no warning, so no warning does not mean safe. It informs and
  does not block. On Windows, files from devices that are not trusted carry the Mark of the Web since v0.6.0, so
  Windows adds its own checks when they are opened (4.8).
- **Status:** good.

## 5. Findings and their status

Severity is for v0.1 for W2G-01 to W2G-15, and for v0.2.0 from W2G-16 on, which a second review
found after that release. W2G-32 and later are from the review of v0.6.0. Check the [changelog](../CHANGELOG.md) for what shipped in which version.

| Id | Area | Finding | Severity | Status |
| --- | --- | --- | --- | --- |
| W2G-01 | Verification code | Code was a function of public fingerprints; MITM could precompute matching codes (about 2^31 work). | High | Fixed in v0.2 (commit-then-reveal, `way2go/2`) |
| W2G-02 | Channel binding | No time limit inside the auth exchange (relied on callers). | Low | Fixed in v0.2 (10 s) |
| W2G-03 | Storage | PIN stored in plain text in `settings.json`. | Medium | Fixed in v0.2 (secure storage; 0.1 PIN migrated) |
| W2G-04 | Android | App data, including settings and history, is eligible for backup. | Medium | Fixed in v0.2 (no backup or device-to-device copy) |
| W2G-05 | Receiver | One host can occupy all 32 connection slots for 15 s at a time. | Medium | Fixed in v0.2 (8 connections per address, 10 s handshake) |
| W2G-06 | Receiver | PIN lockout is per IP; length leaks; failures invisible to the user. | Medium | Mostly fixed in v0.2 (digest compare, global backoff); failed attempts not yet shown |
| W2G-07 | Receiver | Anyone can prompt the user with offers; no trusted-only mode. | Low | Fixed in v0.2 (trusted devices, trusted-only mode, receive switch) |
| W2G-08 | Discovery | Unbounded peer map and event channel; unsigned "incompatible" events. | Medium | Fixed in v0.2 (per-IP rate limits, 256-device cap) |
| W2G-09 | Discovery | First hello for a fingerprint wins; squatting hides a device. | Low | Mostly fixed in v0.2 (contested fingerprints are checked over a secure connection) |
| W2G-10 | Discovery | Weak reflection: reply limit per address and port, any source. | Low | Fixed in v0.2 (replies per IP, global cap, private addresses only) |
| W2G-11 | Receiver | Authenticated idle keep-alive connections have no idle timeout. | Low | Fixed in v0.2 (20 s idle timeout) |
| W2G-12 | Bridge | Identity secret crosses FFI as a plain byte list; not wiped. | Low | Partly fixed after v0.6.0 (the app overwrites its copy after the start; the bridge's own copies remain) |
| W2G-13 | Release | Release and website workflows use tag-pinned actions near secrets. | Medium | Fixed in v0.2 (all workflows SHA-pinned) |
| W2G-14 | TLS | Resumption/tickets on by default; any signature scheme accepted for the session certificate. | Info | Fixed in v0.2 |
| W2G-15 | Parsing | Hex decoding accepted a leading `+`; bidi controls allowed in device names; pairing links could name broadcast, multicast or port 0. | Low | Fixed in v0.2 |
| W2G-16 | First contact | Only the receiver's user confirmed the code; the sender sent file names, the PIN and files once the receiver accepted. | High | Fixed in v0.2.1 (the sender confirms first) |
| W2G-17 | Receiver | No time limit on request bodies. | Medium | Fixed in v0.2.1 (15 s) |
| W2G-18 | Receiver | Checking the names of a large offer used far more memory than the offer itself. | Medium | Fixed in v0.2.1 (fixed-size keys, path limit) |
| W2G-19 | Receiver | No limit on how often devices can ask the user. | Medium | Fixed in v0.2.1 (per address and in total) |
| W2G-20 | App | The accept screen could change to another offer while the user was reading it. | Medium | Fixed in v0.2.1 (one screen per offer, short button delay) |
| W2G-21 | Receiver | Trusted-only mode was applied in the app, after the offer had been processed; free space was checked before asking. | Low | Fixed in v0.2.1 (enforced in the core; told only after the user answers) |
| W2G-22 | Receiver | An offer could replace an interrupted session without the user accepting it. | Low | Fixed in v0.2.1 |
| W2G-23 | App | The copied-name warning missed look-alike and invisible characters; names from a scan were not cleaned. | Low | Fixed in v0.2.1 |
| W2G-24 | Release | The Android signing key was available to the job that runs build dependencies. | Low | Fixed in v0.2.1 (separate signing job) |
| W2G-25 | Windows | A received library could land next to `way2go.exe` when the save folder was, or held, the folder it runs from, and would run at the next start. Needed the user to accept the transfer. | Medium | Fixed in v0.3.3 (`protected_dirs`, save folder check) |
| W2G-26 | App | The list of an offer cut long names off at the end, which could hide `.exe`. | Low | Fixed in v0.3.3 (the end always shows; invisible characters removed) |
| W2G-27 | Receiver | Connections from internet addresses were accepted where the device is reachable from there. | Low | Fixed in v0.3.3 (closed before the handshake) |
| W2G-28 | Windows | Received files do not carry the Mark of the Web, so SmartScreen and Protected View do not check them. | Low | Fixed in v0.6.0 for files from devices that are not trusted, on drives that can store it |
| W2G-29 | Windows | The program's own files are built without Control Flow Guard and shadow stacks (ASLR, DEP and stack cookies are on). | Info | Control Flow Guard on after v0.6.0, also for the Rust and C code. Shadow stacks stay off: Flutter's engine does not support them yet |
| W2G-30 | Privacy | On a shared network, everyone sees a device's name and a fingerprint that never changes. | Low | Fixed in v0.6.0 (hidden mode, off by default) |
| W2G-31 | TLS | The throwaway certificate stayed the same while the receiver ran, so it could be recognised without its name. | Info | Fixed in v0.6.0 (new for each connection) |
| W2G-32 | Discovery | Any device on the network could fill the home screen and memory with "needs another version" notices. | Medium | Fixed after v0.6.0 (few are kept, texts cut) |
| W2G-33 | App | **Codes match** had no delay against a stray tap, so one could trust a device unseen. A double click on **Accept** cancelled the transfer. | Medium | Fixed after v0.6.0 |
| W2G-34 | Release | The build tool for the Rust library ignored its lockfile, so unreviewed package versions ran while releases were built. | Medium | Fixed after v0.6.0 |
| W2G-35 | Receiver | A sender could leave the receiver "busy" by dropping the connection after a file with a wrong hash. | Low | Fixed after v0.6.0 |
| W2G-36 | Receiver | An offer could find out whether a file with a certain name is in the save folder, before anyone accepted. | Low | Fixed after v0.6.0 |
| W2G-37 | App | The identity could be replaced without asking if its record was damaged and secure storage was empty; settings changed quickly could undo each other. | Low | Fixed after v0.6.0 |
| W2G-38 | Windows | Way2Go looked for its library below the current folder before its own. Someone who gets the user to start it from a prepared folder could run code. | Low | Fixed after v0.6.0 (full path; no libraries from the current folder or `PATH`) |
| W2G-39 | Android | Released apps wrote TLS handshakes, with certificates, to the system log. | Low | Fixed after v0.6.0 (no logger) |
| W2G-40 | Android | Another app could draw over the accept and verify screens. | Low | Fixed after v0.6.0 on Android 12 and newer; not possible below |
| W2G-41 | Release | The Rust compiler was not fixed; changed Dart packages gave only a warning; the Cloudflare token was in the job that runs the website's build code. | Low | Fixed after v0.6.0 |
| W2G-42 | Website | Browsers were not told to use only https (HSTS), so the first request of each visit could be intercepted. | Low | Fixed after v0.6.0 (one year, `way2go.fyi` and `www`) |
| W2G-43 | Command line | A fingerprint in a pairing link silently replaced the one given with `--expect`. | Low | Fixed after v0.6.0 (stops if they differ) |
| W2G-44 | Windows | The secure storage plugin overwrites its file in place, so a power cut at that moment can lose the identity. | Low | Open (in the plugin) |
| W2G-45 | Release | The signing and deployment secrets are not limited to a protected GitHub environment. | Low | Fixed after v0.6.0 (environments `release`, for tags `v*`, and `website`, for `main`) |

## 6. Assumptions and out of scope

- The operating system, the platform secure storage and the user's account are not compromised.
  Malware running as the user (A4) can read received files and, on Windows, ask DPAPI to decrypt
  the identity; Way2Go does not try to defend against that.
- Both users actually compare the verification code, or scan the QR code, on first contact.
- On Android, QR codes are read on the phone by open-source libraries (CameraX and ZXing) that do not
  contact the internet. The text of a scanned code is untrusted: only `way2go://` links of at most
  512 characters are passed on, and the core checks them like a pasted link.
- Way2Go contacts the internet only for the update check in section 2, if the user turned it on or
  pressed **Check now**.
- AWS-LC, rustls and the platform random number generators are correct.
- Out of scope: the safety of received file *contents* (Way2Go does not scan files), metadata
  visible on the network (that two devices run Way2Go, when, and roughly how much data), and
  physical access to an unlocked device.
