# Way2Go protocol v1 (draft)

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

While receiving is on, each device sends a hello on start-up and every few seconds, and replies to
hellos it sees:

```json
{
  "v": 1,
  "suite": "w2g-pq1",
  "name": "Living room PC",
  "type": "desktop",
  "port": 52020,
  "fingerprint": "<64 hex chars>",
  "announce": true,
  "sig": "<Ed25519 signature over the canonical JSON without sig, hex>"
}
```

`type` is one of `desktop`, `phone`, `tablet`. Replies set `announce` to `false`.

### Fallbacks when multicast is blocked

1. **Subnet scan:** after about 3 seconds with no hellos, `GET /api/v1/info` on every address of
   the local /24 on the Way2Go port.
2. **QR code:** the receiver shows `way2go://<ip>:<port>/<fingerprint>`.
3. **Manual address:** the user types an IP address.

## 2. Secure channel

TCP connect, TLS 1.3 handshake, then channel binding as in [crypto.md](crypto.md). After that the
connection carries HTTP/1.1.

## 3. HTTP API

| Method and path | Purpose |
| --- | --- |
| `GET /api/v1/info` | Name, type, versions, fingerprint |
| `POST /api/v1/transfers` | Offer files; returns a session id and per-file tokens |
| `PUT /api/v1/transfers/{id}/files/{fileId}?token=...` | Upload one file's bytes |
| `POST /api/v1/transfers/{id}/files/{fileId}/complete` | Send the file's SHA-256 |
| `HEAD /api/v1/transfers/{id}/files/{fileId}` | Bytes received so far (resume, v0.2) |
| `DELETE /api/v1/transfers/{id}` | Cancel from either side |

### Offer

```json
{
  "files": [
    { "id": "1", "name": "holiday.mp4", "size": 734003200, "type": "video/mp4", "path": "Trip/" }
  ],
  "pin": "123456"
}
```

`path` keeps folder structure for folder transfers and is always relative; receivers reject `..`,
absolute paths and reserved Windows names. `pin` is present only if the receiver requires one.

Responses:

- `200` with `{ "session": "<id>", "tokens": { "1": "<token>" } }` once the user taps Accept.
- `403` if declined, `401` for a missing or wrong PIN, `409` if the receiver is busy.

### Upload

The body is the raw file bytes. Up to 3 files may upload in parallel. The receiver writes to
`<name>.part`, hashes while writing, and answers `204` when the body ends.

### Complete

```json
{ "sha256": "<64 hex chars>" }
```

`204` if the hash matches (the file is renamed into place), `422` if not (the `.part` file is
deleted).

## Versioning

`v` in the hello and the `/api/v1` prefix change together. A device that sees a higher major
version it does not speak shows "Update Way2Go to connect to this device" instead of trying.
