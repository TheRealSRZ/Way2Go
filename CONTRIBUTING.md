# Contributing to Way2Go

Thanks for helping! This guide keeps changes easy to review.

## Before you start

- For anything bigger than a small fix, open an issue or a Discussion first so we can agree on the
  approach.
- Crypto and protocol changes need a matching update to `docs/crypto.md` or `docs/protocol.md`.
  Never add a fallback to weaker cryptography.

## Workflow

1. Fork the repo and create a branch from `main`.
2. Make your change with tests.
3. Run the checks:
   ```sh
   cargo fmt --all --check && cargo clippy --workspace --all-targets -- -D warnings && cargo test --workspace
   cd app && dart format --output=none --set-exit-if-changed lib test integration_test && flutter analyze && flutter test
   ```
4. Open a pull request. Its title must follow
   [Conventional Commits](https://www.conventionalcommits.org), for example
   `feat: add QR pairing` or `fix: keep transfers alive when the screen turns off`. Titles drive the
   changelog and version numbers.

## Code style

- Rust: `rustfmt` and `clippy` (pedantic) must be clean. `unsafe` code is forbidden in our crates.
- Dart: `dart format` and `flutter analyze` must be clean.
- Keep the Rust bridge in `app/rust` thin; logic belongs in `core/`.

## License

By contributing, you agree that your contributions are licensed under the GNU GPL v3.0 or later.
