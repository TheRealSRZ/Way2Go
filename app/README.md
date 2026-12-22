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

## Layout

- `lib/main.dart` starts the Rust node (discovery + receiver on port 52020) and the app.
- `lib/src/backend.dart` is the one interface the screens use to reach Rust. Widget tests swap
  in `test/fake_backend.dart`, so `flutter test` needs no native library.
- `lib/src/state/` holds the Riverpod notifiers: nearby devices, the incoming transfer and the
  outgoing transfer.
- `lib/src/screens/` has the device list, send progress, accept prompt and receive progress,
  and QR pairing (show a code, scan one on Android, or paste a link).
- `android/.../MainActivity.kt` answers a small platform channel: the Wi-Fi multicast lock
  discovery needs on Android, the phone's name and the shared Downloads folder.

## Update check

`lib/src/update_check.dart` asks GitHub for the newest version number, only if the user turned that
on or pressed **Check now** ([details](../docs/app-storage.md#update-checks)). App stores deliver
updates themselves; build for them without it: `flutter build apk --dart-define=WAY2GO_UPDATE_CHECK=false`.

Received files go to `Downloads/Way2Go` (on Android 10 and older, the app's own folder until
the MediaStore step lands).

The Rust side of the bridge (`rust/src/node.rs`) has its own loopback tests:
`cargo test -p way2go_bridge` from the repository root.
