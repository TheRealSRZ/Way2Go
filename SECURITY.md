# Security policy

Way2Go's job is to move private files safely, so security reports are the most valuable
contribution you can make.

## Reporting a vulnerability

Please **do not** open a public issue. Use GitHub's
[private vulnerability reporting](https://github.com/TheRealSRZ/Way2Go/security/advisories/new)
instead. Include what you found, how to reproduce it, and the impact you expect.

You can expect an acknowledgement within 7 days. Fixes for confirmed issues are released as soon
as practical, and reporters are credited unless they prefer not to be.

## Scope

In scope: the Rust core, the Flutter app, the protocol and crypto design in `docs/`, the release
pipeline, and the website [way2go.fyi](https://way2go.fyi) (`website/`). The design is documented in [docs/crypto.md](docs/crypto.md), and the
project's own threat model and security review, with known open findings, in
[docs/threat-model.md](docs/threat-model.md). That review was done by the project itself; Way2Go
has not had an independent security audit yet.

Already-listed open findings are welcome too, especially with a proposed fix, and can be
discussed in public issues.

## Supported versions

Until v1.0, only the latest release receives security fixes.

v0.2 fixed a weakness in v0.1's first-contact verification code (W2G-01 in the threat model).
For that reason v0.2 refuses to connect to v0.1 devices; please update every device.

## Verifying downloads

Each GitHub release lists SHA-256 checksums in `SHA256SUMS.txt` and carries a build-provenance
attestation. With the GitHub CLI you can check that a file was built by this repository's release
workflow:

```
gh attestation verify Way2Go-windows-x64-portable.zip --repo TheRealSRZ/Way2Go \
  --signer-workflow TheRealSRZ/Way2Go/.github/workflows/release.yml
```
