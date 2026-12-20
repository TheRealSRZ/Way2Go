# Changelog

All notable changes are documented here. This file is updated from Conventional Commit titles.

## Unreleased

- Windows releases are ready to be signed through the SignPath Foundation once the project is
  accepted. See the [code signing policy](https://way2go.fyi/code-signing-policy).
- The Windows installer now asks before it adds the firewall rule for private networks.
- `way2go_bridge.dll` and the installer now report the product name and version, like
  `way2go.exe`.

## 0.1.0

First public release.

- New look: the W-path logo and the deep teal and mint palette in the app, its Android and
  Windows icons (with an Android 13 themed icon) and the website.
- Settings page on Windows and Android: device name, where received files go, an optional
  receive PIN, light or dark theme, and transfer history on or off.
- History page: files and folders sent and received, the other device's name, and whether each
  transfer finished. Only a short summary is kept, on the device, and it can be cleared.
- A device never lists itself and refuses its own address or pairing code.
- PCs with VirtualBox, Hyper-V, VMware, WSL or Docker adapters show their Wi-Fi address in
  pairing codes, and the network scan skips those adapters.

- Discovery: signed UDP hellos over multicast (224.0.0.168:52020) with unicast replies, direct
  probes for typed IP addresses, a subnet scan and `way2go://` pairing links for QR codes.
- Encrypted transfers over the post-quantum channel: accept or decline prompt, parallel uploads,
  SHA-256 check before saving, cancel from either side, optional PIN, safe file names, and never
  overwriting existing files.
- `way2go-cli` for trying discovery and transfers between two PCs.

- Rust core with post-quantum secure channel: TLS 1.3 restricted to X25519MLKEM768, hybrid
  Ed25519 + ML-DSA-65 device identities, TLS-exporter channel binding and verification codes.
- Flutter app skeleton for Android and Windows, connected to the core through flutter_rust_bridge.
- Astro website skeleton, CI for the core, app, Android, Windows and website.
