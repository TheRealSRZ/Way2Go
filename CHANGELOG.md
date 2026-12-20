# Changelog

All notable changes are documented here. This file is updated from Conventional Commit titles.

## Unreleased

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
