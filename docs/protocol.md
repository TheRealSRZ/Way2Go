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
  Receivers reject the whole offer (`400`) if any name or folder is empty, `.` or `..`, longer than
  255 bytes, contains a control character or any of `/ \ : * ? " < > |`, ends with a dot or space,
  is a reserved Windows name (`CON`, `NUL`, `COM1`, ... with or without an extension), nests deeper
  than 32 folders, or if two files would land on the same name.
- `pin` is present only if the receiver requires one.

The receiver asks its user, who has 120 seconds to answer. Responses:

- `200` with `{ "session": "<id>", "tokens": { "1": "<token>" } }` once the user taps Accept.
- `403` if declined or unanswered, `401` for a missing or wrong PIN, `429` after 5 wrong PINs
  from one address (for 60 seconds), `409` if the receiver is busy with another offer or transfer,
  `410` if the receiver cancelled while asking.

A receiver handles one session at a time. If the sender disconnects before the user answers, the
offer is withdrawn. An accepted session with no upload activity for 120 seconds is dropped.

### Upload

The body is the raw file bytes, with `Content-Length` set to the offered size. Up to 3 files may
upload in parallel. Uploads are accepted only from a connection that proved the same fingerprint
as the offer, and only with the file's token. The receiver writes to `<name>.way2go-part` in the
target folder, hashes while writing, and answers `204` when the body ends with exactly the offered
size. Other answers: `400` wrong size, `413` more bytes than offered, `403` wrong token or device,
`409` file already uploaded, `410` session cancelled, `408` nothing received for 30 seconds. On
any failure the partial file is deleted.

### Complete

```json
{ "sha256": "<64 hex chars>" }
```

`204` if the hash matches: the file is moved into place under a free name (`report.pdf`, then
`report (1).pdf`, ...), so an existing file is never replaced. `422` if not, and the partial file
is deleted. When every file has been saved or has failed, the session ends.

### Cancel

`DELETE /api/v1/transfers/{id}` from the device that made the offer stops running uploads and
deletes partial files. The receiver's user can cancel too; the sender's next request then gets
`410`.

## Versioning

`v` in the hello and the `/api/v1` prefix change together. A device that sees a higher major
version it does not speak shows "Update Way2Go to connect to this device" instead of trying.
