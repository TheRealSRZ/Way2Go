# Way2Go protocol v1 (draft, implemented in `core/`)

This describes how two Way2Go devices on the same local network find each other and move files and
text.
The security layer is described in [crypto.md](crypto.md). Everything below runs inside the
authenticated TLS channel unless it says otherwise.

## Constants

| Name | Value |
| --- | --- |
| Multicast group | `224.0.0.168` (inside 224.0.0.0/24, which Android devices reliably deliver) |
| Port (UDP and TCP) | `52020`, configurable |
| ALPN | `way2go/2` (v0.2; `way2go/1` is still offered, only to recognise and refuse Way2Go 0.1) |
| Protocol version (`v`, `/api/v1`) | `1` |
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
  If a fingerprint is heard with two keys, both are checked over a secure connection, and only the one that
  proves the whole identity is listed. Apps can also compare the key with a pinned device's stored identity.
- A device not heard from for 16 seconds is reported lost.
- A hello with another `v` or `suite` is reported as "update needed" rather than ignored (at most
  once a minute per address).
- Names are trimmed, stripped of control characters and cut to 64 characters.
- Datagram size, per-address rate, reply and list-size limits are in
  [networking.md](networking.md#limits-that-keep-discovery-safe-on-a-shared-network).

### Fallbacks when multicast is blocked

1. **Subnet scan:** after a few seconds with no hellos, `GET /api/v1/info` on the addresses of
   each local network on the Way2Go port, sized to the network (every host of a /24 or smaller,
   one /24 of a larger network up to /16, nothing beyond; at most 1,024 addresses, see
   [networking.md](networking.md#the-subnet-scan)). Each probe is a full secure connection, so
   every device found has proven its fingerprint ([`core/src/scan.rs`](../core/src/scan.rs)).
2. **QR code:** the receiver shows `way2go://<ip>:<port>/<fingerprint>`
   ([`core/src/uri.rs`](../core/src/uri.rs)). Scanning it pins the fingerprint for the first
   connection.
3. **Manual address:** the user types an IP address.

## 2. Secure channel

TCP connect, TLS 1.3 handshake with ALPN `way2go/2`, then channel binding: three length-prefixed
messages in which the client commits to a random nonce and signs the TLS exporter, the server
answers with its signed identity and nonce, and the client reveals its nonce. Both sides then
derive the per-session verification code. The messages, signatures and code are specified in
[crypto.md](crypto.md#secure-channel). After that the connection carries HTTP/1.1. Every
connection is authenticated separately; extra upload connections are pinned to the fingerprint
the first one proved. The client allows 10 seconds for all of it. The server allows 10 seconds for the
handshake and 10 more for the binding.

If the peer negotiates `way2go/1` (Way2Go 0.1), a 0.2 client stops before sending anything and
reports that the other device must be updated; a 0.2 server answers the 0.1 hello with a suite of
`way2go/2 required: update Way2Go to 0.2 or later` and closes, so 0.1 shows its "incompatible
device" error instead of hanging (a [hidden](#5-hidden-devices) server closes without an answer).
There is no fallback to the 0.1 exchange
([why](crypto.md#compatibility-with-01)).

## 3. HTTP API

| Method and path | Purpose |
| --- | --- |
| `GET /api/v1/info` | Name, type, versions, fingerprint |
| `POST /api/v1/verify` | Show the verification code on the receiver ([comparing codes first](#comparing-codes-first), v0.2.1) |
| `POST /api/v1/transfers` | Offer files; returns a session id and per-file tokens. Or offer [text](#text), which needs nothing after it |
| `PUT /api/v1/transfers/{id}/files/{fileId}?token=...` | Upload one file's bytes |
| `POST /api/v1/transfers/{id}/files/{fileId}/complete` | Send the file's SHA-256 |
| `POST /api/v1/transfers/{id}/batch` | Upload many small files at once ([batches](#batches-of-small-files), v0.4.0) |
| `POST /api/v1/transfers/{id}/same` | Find out which files need not be sent ([files that are already there](#files-that-are-already-there), v0.6.0) |
| `HEAD /api/v1/transfers/{id}/files/{fileId}?token=...` | Bytes received so far ([resume](#resume), v0.2) |
| `DELETE /api/v1/transfers/{id}` | Cancel from either side |

Error responses carry `{ "error": "<short English text>" }`. The sender reads at most 16 KiB of one
and removes control characters before showing it.

A JSON request body must arrive completely within 15 seconds (`408` otherwise). Bodies are limited
to 4 MiB for an offer, 32 KiB for `same` and 4 KiB for everything else (`413`).

### Info and features

`GET /api/v1/info` answers with the device's name and type, `v`, `suite`, `fingerprint`,
`version` (app version) and, from v0.2, `features`: a list of optional protocol features the
device supports: `"resume"` (v0.2), `"verify"` (v0.2.1), `"batch"` and `"text"` (both v0.4.0),
`"skip"` (v0.6.0). A missing list means none (v0.1).
Unknown features and unknown JSON fields are ignored, which is what lets v0.1 and v0.2 devices
talk to each other.

### Comparing codes first

A sender that does not know the receiver yet (no QR code or link scanned, not a trusted device)
sends nothing about its files, and no PIN, until its own user has confirmed that both screens show
the same verification code. The offer alone cannot do that: it carries the file names and the PIN,
and only the receiver's user is asked about it.

1. The sender connects and reads `GET /api/v1/info`. Without `"verify"` in `features` it stops and
   says that the receiver must be updated (or its QR code scanned). There is no fallback: a device
   in the middle could otherwise claim to be old to skip the comparison.
2. It sends `POST /api/v1/verify` with `{ "sender": { "name": "Sarvez's PC", "type": "desktop" } }`.
   The receiver shows the code of this connection and answers `204`.
3. While its user compares, the sender repeats the request on the same connection every 2 seconds.
   `204` means the receiver still shows the code; `403` means its user declined, or nobody answered
   within 120 seconds.
4. When the sender's user has confirmed, the offer follows on the same connection, so under the
   same code, and the receiver's code screen turns into the usual question.

The other answers are those of an offer: `409` if the receiver is busy and `429` after too many
requests. If the connection closes, the receiver takes the code off its screen. A sender that has
the receiver's fingerprint from a QR code, a link or its trusted devices skips all this, since
channel binding has already proven who the receiver is. v0.2.0 senders skip it too, and still work
with newer receivers.

### Offer

```json
{
  "sender": { "name": "Sarvez's PC", "type": "desktop" },
  "files": [
    { "id": "1", "name": "holiday.mp4", "size": 734003200, "type": "video/mp4", "path": "Trip/",
      "modified": 1782907200000 }
  ],
  "pin": "123456",
  "features": ["resume", "batch", "skip"]
}
```

- `sender` is shown in the prompt; only the fingerprint behind it is proven.
- `id` is 1 to 64 characters from `A-Z a-z 0-9 - _`, unique in the offer. An offer lists 1 to
  10,000 files.
- `path` keeps folder structure for folder transfers and is always relative with `/` separators.
  Names are used exactly as sent: nothing is percent-decoded or otherwise unescaped. Receivers
  reject the whole offer (`400`) if any name or folder:
  - is empty, `.` or `..`, longer than 255 bytes, or nests deeper than 32 folders;
  - makes a path (folders and name together) longer than 4,096 bytes;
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
- `modified` (v0.6.0, optional) is when the file was last changed on the sending device, a whole
  number of milliseconds since 1970-01-01 UTC. See [dates](#dates-and-where-a-file-comes-from).
- Before asking its user, the receiver checks the free space on the save folder's volume (and
  recreates the folder if it went missing). It needs the total size plus 64 KiB per file plus
  32 MiB to spare. If that is missing it shows its user the offer with a note that it does not fit,
  and once the user has answered or the time is up it sends `507` with
  `{ "error": "the receiver does not have enough free space" }`. (v0.2.0 answered at once, which
  told any device how much space is free.)
- `pin` is present only if the receiver requires one.
- `features` (v0.2, optional) lists what the sender supports; `"resume"` asks the receiver to keep
  interrupted uploads, and `"batch"` whether it takes [batches of small files](#batches-of-small-files),
  and `"skip"` (v0.6.0) says that the sender can leave out
  [files that are already there](#files-that-are-already-there).

The receiver asks its user, who has 120 seconds to answer. Responses:

- `200` with `{ "session": "<id>", "tokens": { "1": "<token>" }, "features": ["resume", "batch", "skip"] }` once
  the user taps Accept. `features` (v0.2, optional) lists the features the receiver will use for
  this session: those the sender offered that it also supports. `have` (v0.6.0, optional) lists the
  ids of [files that may be there already](#files-that-are-already-there).
- `403` if declined or unanswered, or at once, before the offer is read, if the receiver only
  accepts trusted devices and the sender is not one of them; `401` for a missing or wrong PIN, `429` after 5 wrong PINs
  from one address (for 60 seconds) or after 20 wrong PINs from all addresses within a minute
  (for the rest of that minute), `429` too after 5 questions to the receiver's user from one
  address, or 20 from all addresses, that did not end in Accept (same times), `409` if the receiver is busy with another offer or transfer,
  `410` if the receiver cancelled while asking, `400` for an unsafe offer, `507` if it does not
  fit.

An offer has either `files` or [`text`](#text), never both: `400` otherwise.

A receiver handles one session and shows one question at a time. If the sender disconnects before the user answers, the
offer is withdrawn. An accepted session with no upload activity for 120 seconds is dropped, unless
it is resumable (see [Resume](#resume)).

### Text

A sender can offer text, such as a link, instead of files. It does so only if the receiver lists
`"text"` in the `features` of `GET /api/v1/info`; otherwise it stops there, before any codes are
compared, and tells its user that the other device needs a newer Way2Go. An older receiver would
refuse an offer without files, but only after it had been sent the text.

```json
{
  "sender": { "name": "Sarvez's PC", "type": "desktop" },
  "files": [],
  "text": "https://way2go.fyi/"
}
```

- `text` is 1 byte to 64 KiB of UTF-8 (65,536 bytes, counted after JSON is decoded). It has no
  control characters except tab, line feed and carriage return, and at least one character that can
  be seen. The receiver refuses anything else with `400`, before it asks its user. The sender checks
  the same first.
- Everything that guards an offer of files guards this one, in the same order:
  [comparing codes first](#comparing-codes-first), trusted devices only, the PIN, the limits on
  questions, one question at a time, and 120 seconds to answer. The answers are the same as well.
  There is no check of free space, because text is never saved, so no `507`.
- The receiver tells its user that this is text and how many characters it has, and shows the text
  only after Accept. The text is part of the offer and so has reached the receiving device by then: a
  sender must not take a decline to mean that the other device never had it.
- After Accept the receiver answers `200` with a `session`, empty `tokens` and no `features`. That is
  the end: there is no session, nothing to complete or cancel, and the receiver is free again.
- An interrupted transfer that waits for its sender ([resume](#resume)) goes on waiting. Text ends it
  neither when it is offered nor when it is accepted.

What the app does with received text is part of
[the threat model](threat-model.md#4-review-by-area) under "Text and links from other devices".

### Upload

The body is the raw file bytes, with `Content-Length` set to the offered size (a different
`Content-Length` is refused with `400` before anything is written). Up to 3 files may
upload in parallel. Uploads are accepted only from a connection that proved the same fingerprint
as the offer, and only with the file's token. The receiver creates the target folders one at a
time and refuses (`400`) any that already exists as a symbolic link, a Windows junction or other
redirecting reparse point, or a file, so data is never written through a link planted in the
save folder. It creates `<name>.way2go-part` with an exclusive create (which never follows or
replaces an existing name), writes through that handle, hashes while writing, and answers `204`
when the body ends with exactly the offered size; a body that goes past the offered size is
stopped at that point. Other answers: `400` wrong size, `413` more bytes than offered, `403` wrong token or device,
`409` file already uploaded, `410` session cancelled, `408` nothing received for 30 seconds. On
any failure the partial file is deleted, except that a resumable session keeps it after an
interruption (below).

The sender gives up on an upload that makes no progress for 60 seconds (a connection that died
without a reset), rather than waiting for the operating system's TCP timeout.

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

**The same file again** (v0.6.0). Before the receiver moves a file into place, it looks for the
very same one: a regular file in the same folder, under the same name or one of its numbered
variants (up to 32 names, ending at the first that is not taken), with the same size and SHA-256.
If there is one, the part file is deleted and that file counts as the saved one, so that sending a
folder twice does not leave two copies of everything. It is not touched and keeps its own date.
Links are not followed and do not count, nor do files that OneDrive and the like keep only online,
since reading one would download it. The receiver reads at most 1 GiB for one file and for at most
30 seconds; what it cannot find out in that time is saved under a free name as before. So the
answer stays well inside the 60 seconds the sender waits. `204` does not say that a file was there
already.

Two files of one offer never become one, even if they are the same: a file that has the name of
another file of the offer, or that was saved in this session, does not count.

How long the answer takes could tell a sender whether a file of that name and size exists. For a
sender the receiver's user has not verified, the receiver therefore looks only for files of up to
256 MiB, on a separate thread, and for a time that depends on nothing but the size: 50 ms and a
second for each 100 MiB. What is not found by then, for example because the disk is busy, is not
used: the file gets a numbered name, as before 0.6. What is found sooner is not used sooner. The file gets its name, or not, in the 5 ms after that, and only then does the answer go out;
a part that is not needed is deleted after the answer. In a [batch](#batches-of-small-files) this
time runs while the file is being written, and a longer write makes the answer later whether the
file is there or not. This hides how long the search takes, not everything: reading a file keeps the
disk and the processor busy, and giving a file its name can take longer than 5 ms on a slow disk, so
small differences that can be measured with many tries are not ruled out. Every try is a file in a
transfer that the receiver's user accepted.

### Dates and where a file comes from

From v0.6.0 a file keeps the date it was last changed. The receiver takes `modified` from the offer
unless it is before 1980 (which not every file system can store) or more than 24 hours ahead of its
own clock. A date it does not take, or cannot set, is no reason to refuse the file, which then has
the time it arrived. The date is set right before the file gets its final name: a part file always
has the time of its last write, because [leftover part files](#leftover-partial-files) are found by
that. Dates before v0.6.0, in either direction, are simply not kept.

On Windows, a file from a sender that the receiver's user has not verified gets the Mark of the Web
(a `Zone.Identifier` stream with `ZoneId=3`) before its final name, so that Windows checks a program
before it runs and Office opens a document in Protected View. File systems without streams (FAT32,
exFAT) cannot keep it. The sender is not told.

### Cancel

`DELETE /api/v1/transfers/{id}` from the device that made the offer stops running uploads and
deletes partial files. The sender also sends it, as a best effort, when it gives up. The
receiver's user can cancel too; the sender's next request then gets `410`.

### Resume

From v0.2, an upload interrupted by a dropped connection (Wi-Fi roaming, a restarted hotspot, the
sending app paused in the background) continues where it stopped, within the same session. It
needs both sides to support it: the sender lists `"resume"` in the offer's `features` and the
receiver lists it in the answer's `features`. Otherwise both behave exactly as in v0.1. Resume
is negotiated only through `features`: it changes neither the protocol version nor the ALPN.

**Receiver.** In a resumable session, when an upload's body breaks off, ends short, sends nothing
for 30 seconds, or is stopped by a resume check (below), the receiver flushes what it received to
the part file and keeps that file open, without reopening it by path later. Every byte it holds
came from the proven sender, in order. The file waits in that state until:

- the sender resumes it;
- the receiver's user cancels, the sender sends `DELETE`, or the same sender makes a new offer of
  files (it has given up on the old session) that is accepted; the part files are deleted. The same
  sender may also do this when no file was interrupted but its last connection has closed, or one
  broke off during a request, and it has not asked about the session since. Until then it gets
  `409`, like others;
- the session has had no activity for **10 minutes** (the resume window): the session is
  cancelled and the part files are deleted. Ten minutes covers roaming, a hotspot restart or a
  briefly paused app, while bounding how long an abandoned session holds disk space. Activity is a
  request about the session itself. `GET /api/v1/info` is not, so a sender that reads its own files
  for longer, to hash them, sends a resume check for the file it is reading every 5 seconds;
- the receiver's user accepts an offer from another device after the session has been idle for 120
  seconds: as before, the receiver is busy (`409`) for others only that long. An offer that is
  not accepted leaves the interrupted session as it is.

**Resume check.** The sender connects again (pinned to the receiver's fingerprint, with its own
identity) and asks:

```
HEAD /api/v1/transfers/{id}/files/{fileId}?token=<token>
```

Only a connection that proved the session's sender fingerprint, with the file's token, gets an
answer: `403` otherwise, `410` if the session is gone or expired (or the file failed), `404` for
an unknown file. `200` carries:

- `Upload-Offset: <n>`, the bytes the receiver holds (`0` if nothing was received yet);
- `Upload-Complete: ?1` if every byte is held and only the hash is missing (the file is
  uploaded or already saved), `?0` otherwise.

If an upload of that file is still running on the receiver (it has not yet noticed that the old
connection died), the check stops it, keeps its data and then answers; if that takes more than 10
seconds the answer is `409` and the sender tries again. For a session that has just finished, a
check for one of its saved files answers `Upload-Offset: <size>` and `Upload-Complete: ?1` for
the resume window.

**Continuing.** If `Upload-Complete` is `?1`, the sender sends `complete` with the SHA-256 of the
whole file. Otherwise it continues the upload:

```
PUT /api/v1/transfers/{id}/files/{fileId}?token=<token>
Upload-Offset: <n>
Content-Length: <size - n>
```

The body is bytes `n` to `size` of the file. The receiver accepts it only if `n` equals exactly
the length it holds (`416` with the right `Upload-Offset` otherwise, leaving the data as it was).
Before reading the body it rebuilds the SHA-256 state by reading the held bytes back from disk; it
never takes a hash or length from the sender. The sender hashes its own first `n` bytes the same
way, so `complete` carries the hash of the whole file, and the receiver still saves the file only
if that matches. Data that changed on disk while waiting, or a resume that went wrong in any way,
therefore fails with `422` and can never produce a wrong file. `Upload-Offset` (repeated, empty,
signed, longer than 20 digits or not a number) and `Content-Length` are checked strictly (`400`).
On a file that has received nothing yet, `Upload-Offset` must be `0` (`416` otherwise); a `PUT`
without it on an interrupted file, or any `PUT` on a file already uploaded, is `409`.

`complete` is idempotent: repeating it for a saved file with the same hash answers `204` (also
for the resume window after the session finished), so a sender whose first answer was lost does
not report a failure.

**Sender retries.** The sender retries a file after a connection error, a timeout, or `409`, at
most 8 times, waiting 1, 2, 4, 8, 16, 30, 30 and 30 seconds (about two minutes in all, inside the
receiver's window), then fails the transfer and sends `DELETE`. Each retry makes a new connection
to the same pinned fingerprint and starts with a resume check. It does not retry other refusals
(`403`, `410`, `416`, `422`, ...) or a problem reading the file on the sending device, and
cancelling stops it at once, including during a pause. A resumed upload allows extra time before
counting as stalled (one second per 50 MiB already held), since the receiver re-reads those bytes
before taking new ones.

### Batches of small files

Uploading a file on its own costs two round trips (`PUT`, then `complete`). At the 10 ms that are
common on Wi-Fi, a thousand small photos or documents spend nearly all their time waiting. A
batch carries many small files in one request and gets one answer with an outcome for each.

It is negotiated like resume and independent of it: the sender lists `"batch"` in the offer's
`features`, and the receiver uses it only if the answer's `features` lists it too. Without it on
either side, both behave exactly as before, so 0.3.3 and older keep working with newer devices.

```
POST /api/v1/transfers/{id}/batch
Content-Length: <length of all of the below>
```

The body holds the files back to back with nothing around them. For each file:

| Bytes | Content |
| --- | --- |
| 1 | Length of the file id, 1 to 64 |
| that many | File id from the offer |
| 1 | Length of the token, 1 to 64 |
| that many | The file's token |
| `size` from the offer | The file's bytes |
| 32 | SHA-256 of these bytes |

The file's size is not repeated: the receiver knows it from the offer, so a file that goes wrong
never makes it lose its place. The token is in the body, not in the address.

**Limits.** Only files of at most 1 MiB (1,048,576 bytes) may travel this way; larger ones use
`PUT`. A batch has at most 128 files and 8 MiB of file bytes, which keeps cancelling and retrying
quick: `Content-Length` is required (`411`) and may not be over 8 MiB plus 162 bytes for each of
128 files (`413`). Lengths are checked before memory is set aside, and a receiver holds at most
five files of a batch in memory, or 17 if its user has not verified the sender (see below). Uploads,
single or in batches, still share 3 connections.

**Receiver.** The request must come from the device that made the offer (`403`). For each file the
receiver checks the token and that the file is still wanted, reads it and its hash, and answers
for it separately. The rules for names, folders, links, protected folders, the exclusive partial
file, the flush to disk and the free name are those of a single upload, and so is the code. One
thing is different: since the file is small, the receiver checks its hash before it writes
anything, so a damaged file never reaches the disk, and a batch that breaks off leaves no partial
file. Up to four files of a batch are written and flushed at the same time, and up to 32 if the
receiver's user has not verified the sender, since each of those also waits for
[a fixed time](#complete). Every file is still
flushed to disk before it is moved into place, and the answer waits for all of them: `204` for a
file means what it means after `complete`.

`200` answers with one entry for each file, in the order of the request:

```json
{ "files": [ { "id": "1", "status": 204 }, { "id": "2", "status": 422, "error": "file was corrupted in transit" } ] }
```

`status` is `204` for a file that is saved, or what its own upload would have ended with: `422`
for a wrong hash, `400` for a folder that is a link or protected, `500` for a disk error, `410` if
the file had already failed. A file that is already saved is skipped, with `204` if it has the
same hash and `409` if not, so sending it again saves nothing twice. `409` also means that another
request is still at that file. None of these stop the files after it.

Anything the receiver cannot read past ends the request: `400` for a malformed batch (a bad length,
an id or token that is not UTF-8, an end inside a file, more than 128 files, a file over 1 MiB, an
empty batch), `403` for a wrong token, `404` for an unknown file or if batches were not agreed on,
`410` once the session is cancelled, and `408` if nothing arrives for 30 seconds. Files of the
batch that were whole by then are still saved.

**Interruptions.** In a resumable session the file that was under way when a batch broke off
simply counts as not received. The sender reconnects with the pauses and the limit of
[Resume](#resume), one count for the whole batch, and sends the resume check for its files in
order. It confirms those with `Upload-Complete: ?1` with `complete` and their hash, and sends the
others again in a new batch. After eight files in a row that the receiver does not have, it stops
asking and sends the rest, since files are taken in order. A resume check for a file that a stale
batch is still busy with stops that batch, as it stops a single upload. Without resume, the file
under way fails and the transfer ends.

The sender reports a file as sent only when its own `204` has arrived. If any file failed, it
reports the saved ones as sent and then ends the transfer with the error, as after a single
upload that failed.

**Sender.** Files that fit are packed in the order of the offer. One connection begins with the
batches and the others with the large files, each going over to the other kind when its own runs
out. That way the small files, which wait mostly for answers and disks, go along while the large
ones fill the network. A sender may give up on a batch that makes no progress for 60 seconds.

### Files that are already there

From v0.6.0, a sender does not have to send what the receiver already has, for example when a folder
is sent again after a few files were added. It is negotiated like resume and independent of it and
of batches: `"skip"` in the offer's `features` and in the answer's. Without it on either side
everything is sent, and the receiver still leaves out [second copies](#complete).

1. When its user has accepted, the receiver looks which of the offered files it may have: a regular
   file in the right folder under the same name (or one of the numbered variants, as in
   [complete](#complete)) with the same size. It goes by names and sizes alone, follows no links,
   and looks for at most 2 seconds. It lists the ids in the answer as `have`.
2. The sender reads those files and sends their hashes, while its other connections send the
   rest:

   ```
   POST /api/v1/transfers/{id}/same
   { "files": [ { "id": "1", "sha256": "<64 hex chars>" } ] }
   ```

3. The receiver reads its own files and answers `200` with the ids of those that are the same:

   ```json
   { "same": ["1"] }
   ```

   These files are done, as if they had been sent and completed. Every other file is still wanted,
   and the sender sends it as usual.

**Only for verified senders.** `have` tells what is in the receiver's save folder. It is only there if
the receiver's user has verified the sender (a trusted device). For anyone else the receiver does not
even look: the answer has the same `features`, no `have`, and comes as soon as it would otherwise.
`same` then answers `{ "same": [] }`. So a sender cannot tell whether it is not trusted or the files
are not there.

**Limits.** A request has 1 to 128 different files of the offer (`400` otherwise), and the sender puts
in no more than 1 GiB of files unless it is a single one. The receiver looks at the content only of
files it listed in `have`, and once each: after that, whatever came of it, the file counts as not
there. A sender can thus make it read no more than it offered and its user accepted, plus up to 1
GiB per request for numbered variants. The sender reads each file once as well, whatever the receiver
claims and however often the connection drops, ignores ids it did not ask about, and gives up on an
answer after 30 seconds and one second per 50 MiB. If the answer makes no sense, it sends the files.

Other answers: `403` if the session belongs to another device, `404` for a file that was not offered
or if `"skip"` was not agreed on, `410` once the session is cancelled (which also stops the reading),
and `409` if another request is still at one of the files after the time that the sender would wait.

**Interruptions.** The request can be repeated, with the pauses and the limit of [Resume](#resume). The
receiver goes on reading when a connection drops. A repeated request waits for that and gets the
answer that was lost; this also works for the resume window after the session has finished. If the
sender makes a new offer instead, it is not told that the receiver is busy.

The free space that an offer needs is worked out as if everything had to be sent.

### Leftover partial files

When the receiver starts, and when its save folder changes, it deletes `*.way2go-part` files in
the save folder tree that were last written more than an hour ago (left by a crash). The sweep
never follows or deletes links, goes at most 32 folders deep and looks at no more than 100,000
entries.

## 4. Pages for browsers

Not part of the protocol between Way2Go devices: a separate HTTPS server, only while the user shares
files with a browser ([why it is weaker](crypto.md#sharing-with-a-browser)). TLS 1.3 with ALPN
`http/1.1`, TCP port `52021` or any free one. Other apps should not build on it; it can change at any time.

| Request | Answer |
| --- | --- |
| `GET /` | The list of files with a session, else a form for the code (`200`) |
| `POST /` | `code=...`, at most 256 bytes. Right: a session cookie and `303` to `/`. Wrong: `403`; too many: `429` |
| `GET /s/<code>` | The link in the QR code. As above, by `GET` |
| `GET /f/<n>` | File number `n`, from 0 |
| `GET /all.zip` | All files, stored without compression, ZIP64 where needed |
| `GET /style.css`, `GET /icon.svg` | What the page looks like |

`HEAD` works wherever `GET` does, except for the link. Downloads have a `Content-Length`, a strong `ETag` and
`Accept-Ranges: bytes`, and honour one `Range` with `If-Range`, so browsers can resume them; the ZIP
too, since it is built the same way each time. The code has 12 characters of the alphabet of the
verification code, and capitals, spaces and dashes do not matter.

## 5. Hidden devices

From v0.6 a device can be hidden ([what that means](networking.md#hidden-mode)). Nothing changes on the
wire, and other devices need no support for it:

- It sends no hellos of any kind, and does not answer any. It handles those it hears as in section 1,
  except that it makes no secure connection to settle a conflict; the device listed first stays.
- As a server it reads message 1 of the secure channel and verifies it. If the client's fingerprint is
  not one it answers, it closes the TCP connection without message 2, a TLS alert or any other byte. It
  does the same if message 1 is not valid. A client should report this like a device that cannot be
  reached.
- It checks the fingerprint again for each HTTP request, since it may have been hidden meanwhile, and
  closes the connection without a response if the client is not one it answers any more. The client whose
  code comparison, offer or transfer is under way still gets answers, also on new connections, until
  that has ended.
- For 3 minutes after that end, the same client can still learn what came of it, because the last
  answer may have been lost: requests under `/api/v1/transfers/{id}` are answered as usual, and a
  `verify` or offer on the connection whose code comparison was declined gets `403`. Any other
  request, such as `info` or a new offer, closes the connection without a response. At most the
  last 8 such clients are remembered.
- A client that negotiates `way2go/1` gets no message that tells it to update, since it has proven
  nothing. The connection closes like that of any stranger.

## Versioning

`v` in the hello and the `/api/v1` prefix change together. A device that sees a higher major
version it does not speak shows "Update Way2Go to connect to this device" instead of trying.

The secure channel is versioned separately, by ALPN: v0.2 changed channel binding (`way2go/2`)
but not `v`, the hello or the HTTP API, so 0.1 and 0.2 devices still discover each other, and the
secure channel tells them to update.
