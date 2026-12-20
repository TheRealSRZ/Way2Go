# Way2Go app

Flutter app for Android and Windows. All networking and cryptography live in the Rust core
(`../core`); `rust/` is a thin flutter_rust_bridge crate that exposes it to Dart, and
`lib/src/rust/` holds the generated bindings.

```sh
flutter pub get
flutter test
flutter run -d windows
```

Regenerate bindings after changing `rust/src/api`: `flutter_rust_bridge_codegen generate`.
