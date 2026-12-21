# Way2Go protocol v1 (draft, implemented in `core/`)

This describes how two Way2Go devices on the same local network find each other and move files.
The security layer is described in [crypto.md](crypto.md). Everything below runs inside the
authenticated TLS channel unless it says otherwise.

## Constants

| Name | Value |
| --- | --- |
| Multicast group | `224.0.0.168` (inside 224.0.0.0/24, which Android devices reliably deliver) |
| Port (UDP and TCP) | `52020`, configurable |
| ALPN | `way2go/1` |
| Crypto suite | `w2g-pq1` |

Way2Go deliberately uses its own port, group and paths, so it can run alongside other local
transfer apps.

## 1. Discovery (UDP multicast, outside TLS)

While receiving is on, each device multicasts a hello to the group on every IPv4 interface on
start-up and every 5 seconds, and answers each announcement it sees with a unicast reply to the
sender's address. A hello can also be sent straight to one address, which is how a typed IP
address finds a device when multicast is blocked. Implemented in
[`core/src/discovery.rs`](../core/src/discovery.rs).

```json
{
  "v": 1,
  "suite": "w2g-pq1",
  "name": "Living room PC",
  "type": "desktop",
  "port": 52020,
  "fingerprint": "<64 hex chars>",
  "ed25519": "<64 hex chars: the Ed25519 public key>",
  "announce": true,
  "sig": "<128 hex chars>"
}
```

- `type` is one of `desktop`, `phone`, `tablet`. Replies set `announce` to `false`.
- `port` is the TCP port of the transfer server. `0` means the device is only looking for others:
  it gets replies but is not listed.
- `sig` is Ed25519 over `"way2go/hello/v1" || 0x00 || body`, where `body` is the hello without
  `sig`, serialized as compact JSON with the fields in the order shown above.
- `ed25519` lets a receiver check the signature. It cannot prove the fingerprint (that needs the
  ML-DSA-65 key too), so hellos are hints: nothing is trusted until the secure channel succeeds.
  Once a fingerprint is heard with one key, hellos claiming it with another key are ignored until
  it times out. Apps can also compare the key with a pinned device's stored identity.
- A device not heard from for 16 seconds is reported lost.
- A hello with another `v` or `suite` is reported as "update needed" rather than ignored.
- Names are trimmed, stripped of control characters and cut to 64 characters.

### Fallbacks when multicast is blocked

1. **Subnet scan:** after about 3 seconds with no hellos, `GET /api/v1/info` on every address of
   the local /24 on the Way2Go port. Each probe is a full secure connection, so every device
   found has proven its fingerprint ([`core/src/scan.rs`](../core/src/scan.rs)).
2. **QR code:** the receiver shows `way2go://<ip>:<port>/<fingerprint>`
   ([`core/src/uri.rs`](../core/src/uri.rs)). Scanning it pins the fingerprint for the first
   connection.
3. **Manual address:** the user types an IP address.

## 2. Secure channel

TCP connect, TLS 1.3 handshake, then channel binding as in [crypto.md](crypto.md). After that the
connection carries HTTP/1.1. Every connection is authenticated separately; extra upload
connections are pinned to the fingerprint the first one proved. The handshake and binding must
finish within 15 seconds.

## 3. HTTP API

| Method and path | Purpose |
| --- | --- |
| `GET /api/v1/info` | Name, type, versions, fingerprint |
| `POST /api/v1/transfers` | Offer files; returns a session id and per-file tokens |
| `PUT /api/v1/transfers/{id}/files/{fileId}?token=...` | Upload one file's bytes |
| `POST /api/v1/transfers/{id}/files/{fileId}/complete` | Send the file's SHA-256 |
| `HEAD /api/v1/transfers/{id}/files/{fileId}` | Bytes received so far (resume, planned for v0.2) |
| `DELETE /api/v1/transfers/{id}` | Cancel from either side |

Error responses carry `{ "error": "<short English text>" }`.

### Offer

```json
{
  "sender": { "name": "Sarvez's PC", "type": "desktop" },
  "files": [
    { "id": "1", "name": "holiday.mp4", "size": 734003200, "type": "video/mp4", "path": "Trip/" }
  ],
  "pin": "123456"
}
```

- `sender` is shown in the prompt; only the fingerprint behind it is proven.
- `id` is 1 to 64 characters from `A-Z a-z 0-9 - _`, unique in the offer. An offer lists 1 to
  10,000 files.
- `path` keeps folder structure for folder transfers and is always relative with `/` separators.
  Names are used exactly as sent: nothing is percent-decoded or otherwise unescaped. Receivers
  reject the whole offer (`400`) if any name or folder:
  - is empty, `.` or `..`, longer than 255 bytes, or nests deeper than 32 folders;
  - contains a control character or any of `/ \ : * ? " < > |` (so also NTFS alternate data
    streams such as `a:b` or `a::$DATA`);
  - contains a look-alike of a path separator (U+2044, U+2215, U+2216, U+29F5, U+29F8, U+29F9) or
    a bidirectional override or isolate (U+202A to U+202E, U+2066 to U+2069), which can disguise
    `gpj.exe` as `exe.jpg`;
  - ends with a dot or space (Windows strips them);
  - is a reserved Windows device name (`CON`, `PRN`, `AUX`, `NUL`, `CONIN$`, `CONOUT$`, `CLOCK$`,
    `COM0`-`COM9`, `LPT0`-`LPT9` and the superscript forms `COM¹`-`COM³`, `LPT¹`-`LPT³`), with or
    without an extension or trailing spaces;
  - has the shape of an NTFS 8.3 short name (`PROGRA~1`, `REPORT~1.PDF`: up to 8 characters
    ending in `~` and digits, extension up to 3), which Windows may resolve to another file;
  - after Unicode compatibility normalisation (NFKC) contains `/` or `\`, consists only of dots
    and spaces (fullwidth `．．`, `‥`), or is a device name (fullwidth `ＣＯＮ`). Fullwidth `：`,
    `？` and similar stay allowed, since East Asian file names use them in place of the forbidden
    ASCII characters.

  The offer is also rejected if two entries would land on the same name on a case-insensitive or
  normalisation-insensitive file system (compared after NFKC and lower-casing, so `a.txt` and
  `A.TXT`, or `é` as one or as two code points, clash), if a file has the same name as a folder of
  another entry, or if the sizes add up to more than 2^64 - 1. Such offers are refused rather
  than renamed, since no real folder contains them.
- Before asking its user, the receiver checks the free space on the save folder's volume (and
  recreates the folder if it went missing). It needs the total size plus 64 KiB per file plus
  32 MiB to spare, and otherwise answers `507` with
  `{ "error": "the receiver does not have enough free space" }`.
- `pin` is present only if the receiver requires one.

The receiver asks its user, who has 120 seconds to answer. Responses:

- `200` with `{ "session": "<id>", "tokens": { "1": "<token>" } }` once the user taps Accept.
- `403` if declined or unanswered, `401` for a missing or wrong PIN, `429` after 5 wrong PINs
  from one address (for 60 seconds), `409` if the receiver is busy with another offer or transfer,
  `410` if the receiver cancelled while asking, `400` for an unsafe offer, `507` if it does not
  fit.

A receiver handles one session at a time. If the sender disconnects before the user answers, the
offer is withdrawn. An accepted session with no upload activity for 120 seconds is dropped.

### Upload

The body is the raw file bytes, with `Content-Length` set to the offered size. Up to 3 files may
upload in parallel. Uploads are accepted only from a connection that proved the same fingerprint
as the offer, and only with the file's token. The receiver creates the target folders one at a
time and refuses (`400`) any that already exists as a symbolic link, a Windows junction or other
redirecting reparse point, or a file, so data is never written through a link planted in the
save folder. It creates `<name>.way2go-part` with an exclusive create (which never follows or
replaces an existing name), writes through that handle, hashes while writing, and answers `204`
when the body ends with exactly the offered size; a body that goes past the offered size is
stopped at that point. Other answers: `400` wrong size, `413` more bytes than offered, `403` wrong token or device,
`409` file already uploaded, `410` session cancelled, `408` nothing received for 30 seconds. On
any failure the partial file is deleted.

### Complete

```json
{ "sha256": "<64 hex chars>" }
```

`204` if the hash matches: the file is moved into place under a free name (`report.pdf`, then
`report (1).pdf`, ...), so an existing file is never replaced. The move is a hard link to the new
name (atomic, and fails if the name exists) followed by removing the part name; on file systems
without hard links (FAT32, exFAT, Android shared storage) the receiver reserves the name with an
exclusive create and renames over that empty placeholder. `422` if not, and the partial file
is deleted. When every file has been saved or has failed, the session ends.

### Cancel

`DELETE /api/v1/transfers/{id}` from the device that made the offer stops running uploads and
deletes partial files.

### Leftover partial files

When the receiver starts, and when its save folder changes, it deletes `*.way2go-part` files in
the save folder tree that were last written more than an hour ago (left by a crash). The sweep
never follows or deletes links, goes at most 32 folders deep and looks at no more than 100,000
entries. The receiver's user can cancel too; the sender's next request then gets
`410`.

## Versioning

`v` in the hello and the `/api/v1` prefix change together. A device that sees a higher major
version it does not speak shows "Update Way2Go to connect to this device" instead of trying.
