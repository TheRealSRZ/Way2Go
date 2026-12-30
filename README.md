# Way2Go

Free, open-source file transfer between **Windows 11** and **Android** over the Wi-Fi network or
phone hotspot your devices already share. No internet, no account, no cloud, and every transfer is
protected with **post-quantum encryption**.

Website: [way2go.fyi](https://way2go.fyi)

> **Status:** Way2Go is an early release, so please
> [report problems](https://github.com/TheRealSRZ/Way2Go/issues). Version 0.3 is about quicker
> sending and easier use; see the [changelog](CHANGELOG.md) and the [roadmap](#roadmap).

> **Upgrading from 0.1:** Way2Go 0.2 and later do not connect to 0.1, in either direction, because 0.1's
> verification code was too weak ([threat model](docs/threat-model.md), finding W2G-01). A 0.1
> device still shows up in the list, but transfers with it stop with a message to update. Update
> both devices.

## Download

Get the latest build from [GitHub Releases](https://github.com/TheRealSRZ/Way2Go/releases/latest):

| File | For |
| --- | --- |
| `Way2Go-windows-x64-portable.zip` | Windows 11: unzip it to a folder of your own and open `way2go.exe`. Nothing to install |
| `Way2Go-android-universal.apk` | Any Android phone |
| `Way2Go-android-arm64.apk` | Smaller download for modern 64-bit phones |

Each release lists SHA-256 checksums in `SHA256SUMS.txt` and carries GitHub build provenance, so
you can check that a file was built from this repository: see
[docs/release-safety.md](docs/release-safety.md) for how, and why antivirus tools may still warn.
Windows files are not code signed yet, so there is no installer for now: signing through the SignPath Foundation is prepared and
switches on once the project is accepted (see the
[code signing policy](https://way2go.fyi/code-signing-policy)).

## How to use it

1. Put both devices on the same Wi-Fi, or connect one to the other's hotspot.
2. Open Way2Go on both. Nearby devices appear on their own. A short guide opens the first time; find
   it later in Settings.
3. Pick a device, then files or a folder. You can also start from the files: on Android, share
   them to Way2Go from any app; on Windows, drag them onto the Way2Go window. The first time, both screens show a verification code:
   check that they match, then tap **Codes match, send** on the sending device. Nothing about your
   files is sent before that. (New in 0.2.1.)
4. The receiver sees who is sending and what, and taps **Accept** or **Decline**. Tap **Codes
   match, trust this device** and Way2Go checks that device's identity for you from then on.

If a device does not show up, scan its pairing QR code, enter its IP address, or let Way2Go scan
the network. On Windows, allow Way2Go on **Private** networks when Windows Firewall asks.

## Features

- **Works without internet:** transfers only use your own network, so Wi-Fi without an internet
  connection or a phone hotspot with mobile data turned off is enough. See
  [Offline and hotspots](#offline-and-hotspots) for the details.
- **Fast:** files go straight from device to device at local network speed, several at once, with
  no size limit. Pick more while something is sending and it waits in the queue. Interrupted transfers
  resume where they stopped, small files travel together, and Android keeps transfers running in the
  background. On Windows,
  Way2Go can stay in the notification area when you close its window, and tells you when files arrive.
- **Several devices at once:** tick devices, or tap a group you saved, and send them the same files or
  text. Each one accepts for itself, and one that is slow or declines does not hold up the others.
- **Files, folders, text and links:** text is encrypted like files, shown only after **Accept**, and
  never saved.
- **Works with devices without Way2Go:** an iPhone or a Mac can download your files in its browser,
  after scanning a QR code or typing an address and an access code. The connection is encrypted, but
  this is weaker than sending from app to app, because a browser cannot check who it is talking to.
  See [docs/crypto.md](docs/crypto.md#sharing-with-a-browser).
- **Private:** your files never leave your network, and nothing is saved until the receiver taps Accept.
  Each file is checked with SHA-256 before it is saved, existing files are never overwritten, and
  disguised or unsafe file names and links are refused. What the app stores is listed in
  [docs/app-storage.md](docs/app-storage.md).
- **Future-proof security:** TLS 1.3 with the hybrid X25519 + ML-KEM-768 key exchange, device
  identities signed with both Ed25519 and ML-DSA-65, and a verification code that is new for every
  connection. Details in [docs/crypto.md](docs/crypto.md); risks and their status in
  [docs/threat-model.md](docs/threat-model.md).
- **Warns about programs:** before you accept, Way2Go says which files can run code, and points out
  names such as `invoice.pdf.exe`. On Windows, files from devices you do not trust are marked as downloaded,
  so that Windows checks them too.
- **Trusted devices:** verify a device once and Way2Go recognises it from then on, warns if its
  identity changes, and can accept files only from trusted devices. For those you choose, it can accept
  files without asking; this is off until you turn it on.
- **Hidden on public Wi-Fi:** one switch, and nearby devices no longer see this device's name or fingerprint.
  It can still send, and receive from devices you trust or that scan your QR code. Hidden is not undetectable:
  see [docs/networking.md](docs/networking.md#hidden-mode).
- **Keeps dates, skips copies:** files keep the date they were last changed, and a file that is already there
  is not saved again as `photo (1).jpg`.
- **Finds devices on its own:** signed discovery over multicast, with QR pairing codes, typed IP
  addresses and a network scan for networks that block multicast. It follows network changes,
  such as turning on a hotspot, without a restart. A device never lists itself, and virtual
  machine, mobile data and VPN adapters are skipped.
- **Settings:** device name, where received files go, receiving on or off, an optional receive PIN
  (kept in secure storage), light or dark theme, and transfer history on or off.
- **English, Bahasa Melayu and 简体中文 (Mandarin):** follows your device or your choice in Settings. See
  [docs/translation.md](docs/translation.md) to improve or add a language.
- **History:** a short summary of what was sent and received, kept only on the device for as long
  as you choose (forever, 30 or 7 days), which you can clear.

## Offline and hotspots

Discovery, pairing and transfers all stay on the local network, with no server, relay or usage
reporting. Way2Go contacts the internet only if you turn on **Check for new versions** or press
**Check now** in Settings: it then asks GitHub for the newest version number. On Android, QR codes
are read on the phone with the open-source CameraX and ZXing libraries. A phone hotspot is a small
local network of its own, so it works with mobile data off, either between the phone running the
hotspot and a device connected to it, or between two devices connected to the same hotspot.

A few things to know:

- **Windows marks new networks as Public.** The firewall rule only allows Way2Go on Private
  networks, so the first time a PC joins a phone hotspot, set that network to Private in
  **Settings > Network & internet > Wi-Fi > (the hotspot) > Network profile type**. Otherwise the
  PC can send but cannot receive, and may not find the phone.
- **Way2Go never changes the firewall itself.** Windows asks the first time it runs; if you
  cancelled that, Way2Go's home screen shows how to allow it. Keep `way2go.exe` in the same folder,
  because Windows ties the permission to its location.
- **Android 17 and newer ask before an app may use the local network.** Choose **Allow**, or allow
  **Nearby devices** for Way2Go in the Android settings later. Without it, no device can be found.
- **Some hotspots and guest Wi-Fi networks keep devices apart** ("client isolation"). Two devices
  connected to such a network cannot reach each other; the phone running the hotspot can still
  reach each of them. QR pairing or a typed IP address helps only when a network blocks multicast
  alone; it cannot get past client isolation, so use a phone hotspot instead.
- **A phone may need mobile data to turn its hotspot on** if its carrier checks tethering first.
  Most phones do not.

More on discovery, hotspots and troubleshooting in [docs/networking.md](docs/networking.md).

## Repository layout

| Path | What it is |
| --- | --- |
| [`core/`](core) | `way2go_core` Rust crate: crypto, secure channel, discovery and transfers |
| [`cli/`](cli) | `way2go-cli`, a command-line Way2Go for testing between PCs |
| [`app/`](app) | Flutter app for Android and Windows; `app/rust` bridges to the core |
| [`website/`](website) | Astro website for [way2go.fyi](https://way2go.fyi), deployed to Cloudflare Workers |
| [`docs/`](docs) | Protocol, crypto, networking, threat model, storage, release safety and code signing docs, and the brand artwork |
| [`tool/`](tool) | Helper scripts, such as rendering the brand icons |

## Building from source

You need [Flutter 3.50](https://docs.flutter.dev/get-started), a stable
[Rust toolchain](https://rustup.rs) and CMake. Android builds also need Android Studio with the
NDK; Windows builds need Visual Studio with the "Desktop development with C++" workload.

```sh
# Rust core: format, lint and test
cargo fmt --all --check
cargo clippy --workspace --all-targets
cargo test --workspace

# App
cd app
flutter pub get
flutter test
flutter run -d windows      # or: flutter run -d <android device>

# Website on http://localhost:4321
cd website
npm install
npm run dev
```

## Command-line version

`way2go-cli` speaks the same protocol as the app, which is handy for testing between PCs. Build
it with `cargo build --release -p way2go_cli` (the binary is `target/release/way2go-cli`, or
`way2go-cli.exe` on Windows), copy it to both PCs, and connect both to the same Wi-Fi or hotspot.

```sh
# PC A: wait for files (asks before accepting each transfer)
way2go-cli receive --dir ./inbox

# PC B: find PC A, then send it files or whole folders
way2go-cli discover
way2go-cli send "PC A" photo.jpg Holiday/
# ...or by IP address, or with the way2go:// link PC A prints
way2go-cli send 192.168.1.20 photo.jpg

# For a device without Way2Go: open a page that its browser can download from
way2go-cli share photo.jpg Holiday/
```

Both screens show the same verification code. The sender asks you to confirm that it matches before
it sends anything about your files; with a `way2go://` link there is nothing to compare, because the
link already says who the receiver is. For scripts, use the link or `--expect <fingerprint>`. On
Windows, allow
`way2go-cli` through the firewall on **Private** networks when asked. If `discover` finds nothing,
the network probably blocks multicast: use `way2go-cli scan` or the IP address. Run
`way2go-cli --help` for every option.

## Regenerating bindings

If you change anything in `app/rust/src/api`, regenerate the Dart bindings:

```sh
cargo install flutter_rust_bridge_codegen --version 2.13.0 --locked
cd app && flutter_rust_bridge_codegen generate
```

## Roadmap

| Phase | Goal |
| --- | --- |
| 0. Foundation | Repo, CI, crypto core, app and website skeletons (done) |
| 1. Transfer core | Discovery and encrypted transfers, tested PC to PC (done) |
| 2. Apps | Device list, send and receive screens, QR pairing (done) |
| 3. Release v0.1 | New look, settings, history, installer, portable .zip and APKs on GitHub Releases (done) |
| 4. Go live | Website live on way2go.fyi (done); WinGet, F-Droid and signed Windows builds (next) |
| 5. v0.2 | Security and reliability: per-session codes, trusted devices, resumable transfers, background transfers on Android (done) |
| 6. v0.3 | Quicker sending and easier use: share and drag and drop, transfer queue, Windows notification area, first-time guide, English and Bahasa Melayu, update notices (done) |
| 7. v0.3.1 | Mandarin, smaller downloads, smoother transfers, portable Windows app only until it is signed (done) |
| 8. v0.3.2 | Notifications that pop up during and after transfers (done) |
| 9. v0.3.3 | Security fixes from a review of the code and the downloads (done) |
| 10. v0.4 | Send to a browser, text and links, faster small files, Android 17, warnings about programs (done) |
| 11. v0.4.1 | A Windows app that uses the whole window, with facts for power users (done) |
| 12. v0.5 | Sending to several devices at once, with saved groups (done) |
| 13. v0.6 | File dates, no second copies, automatic accepting from chosen devices, hidden mode, Windows checks for files from others (done) |
| 14. v0.6.1 | Security fixes from a review of the apps, the website and the releases (done) |

## Contributing

Contributions are welcome. Please read [CONTRIBUTING.md](CONTRIBUTING.md) and the
[Code of Conduct](CODE_OF_CONDUCT.md). Report security problems privately as described in
[SECURITY.md](SECURITY.md).

## Sources

The standards, research, documentation and software behind Way2Go, and what each was used for, are in
[SOURCES.md](SOURCES.md).

## License

Way2Go is free software under the [GNU General Public License v3.0 or later](LICENSE).
