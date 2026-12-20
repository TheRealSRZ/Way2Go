# Way2Go

Free, open-source file transfer between **Windows 11** and **Android** over the Wi-Fi network or
phone hotspot your devices already share. No internet, no account, no cloud, and every transfer is
protected with **post-quantum encryption**.

> **Status:** early development (Phase 1). Discovery and encrypted transfers work in the Rust core
> and can be tried between two PCs with `way2go-cli`; the app screens are next. See the
> [roadmap](#roadmap).

## Why Way2Go

- **Works offline:** a phone hotspot with no mobile data is enough.
- **Fast:** files go straight from device to device at local network speed.
- **Private:** nothing leaves your network, and nothing is saved until the receiver taps Accept.
- **Future-proof security:** TLS 1.3 with the hybrid X25519 + ML-KEM-768 key exchange, and device
  identities signed with both Ed25519 and ML-DSA-65. Details in [docs/crypto.md](docs/crypto.md).

## Repository layout

| Path | What it is |
| --- | --- |
| [`core/`](core) | `way2go_core` Rust crate: crypto, secure channel, discovery and transfers |
| [`cli/`](cli) | `way2go-cli`, a command-line Way2Go for testing between PCs |
| [`app/`](app) | Flutter app for Android and Windows; `app/rust` bridges to the core |
| [`website/`](website) | Astro website (downloads, docs, privacy) |
| [`docs/`](docs) | Protocol and crypto design |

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

## Try it between two PCs

Until the apps have screens, `way2go-cli` speaks the same protocol. Build it with
`cargo build --release -p way2go_cli` (the binary is `target/release/way2go-cli`, or
`way2go-cli.exe` on Windows), copy it to both PCs, and connect both to the same Wi-Fi or hotspot.

```sh
# PC A: wait for files (asks before accepting each transfer)
way2go-cli receive --dir ./inbox

# PC B: find PC A, then send it files or whole folders
way2go-cli discover
way2go-cli send "PC A" photo.jpg Holiday/
# ...or by IP address, or with the way2go:// link PC A prints
way2go-cli send 192.168.1.20 photo.jpg
```

Both screens show the same verification code; check that they match. On Windows, allow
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
| 1. Transfer core | Discovery and encrypted transfers, tested PC to PC (this) |
| 2. Apps | Device list, send and receive screens, QR pairing, Android background transfers |
| 3. Release v0.1 | Installer, portable .zip and APKs on GitHub Releases |
| 4. Go live | Website on the custom domain, signed Windows builds, winget and F-Droid |

## Contributing

Contributions are welcome. Please read [CONTRIBUTING.md](CONTRIBUTING.md) and the
[Code of Conduct](CODE_OF_CONDUCT.md). Report security problems privately as described in
[SECURITY.md](SECURITY.md).

## License

Way2Go is free software under the [GNU General Public License v3.0 or later](LICENSE).
