import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// Somewhere to keep small secrets: this device's identity keys and the receive PIN.
///
/// The app uses [PlatformSecretStore]; tests use [MemorySecretStore].
abstract interface class SecretStore {
  /// The stored value, or null if there is none. Throws if the store cannot be read, for
  /// example when the key protecting it is gone after a backup was restored on a new device.
  Future<String?> read(String key);

  /// Stores `value` under `key`.
  Future<void> write(String key, String value);

  /// Removes `key`, if it is there.
  Future<void> delete(String key);
}

/// Android: values are encrypted with AES-256-GCM under a key that is itself wrapped by an
/// RSA key held in the Android Keystore (hardware-backed where the phone has a TEE or
/// StrongBox), so the plain values never touch the disk.
///
/// `resetOnError` is off: the plugin's default is to wipe every stored value when one cannot
/// be decrypted, which would silently replace this device's identity. Way2Go instead tells
/// the user and lets them reset it on purpose (see `IdentityStore`).
///
/// No biometric prompt: the app must be able to start, and receive, without the user
/// unlocking a prompt each time; the Keystore already ties the key to this app and device.
const secureAndroidOptions = AndroidOptions(
  resetOnError: false,
  migrateOnAlgorithmChange: true,
  migrateWithBackup: true,
);

/// Windows: values are encrypted with DPAPI for the signed-in Windows user and kept in the
/// app's support folder. Backward compatibility with the old Credential Manager store stays
/// off: it is weaker (any app running as the user can list credentials) and Way2Go never
/// used it.
const secureWindowsOptions = WindowsOptions();

/// [SecretStore] backed by `flutter_secure_storage` with [secureAndroidOptions] and
/// [secureWindowsOptions].
class PlatformSecretStore implements SecretStore {
  PlatformSecretStore({FlutterSecureStorage? storage})
    : _storage =
          storage ??
          const FlutterSecureStorage(
            aOptions: secureAndroidOptions,
            wOptions: secureWindowsOptions,
          );

  final FlutterSecureStorage _storage;

  @override
  Future<String?> read(String key) => _storage.read(key: key);

  @override
  Future<void> write(String key, String value) =>
      _storage.write(key: key, value: value);

  @override
  Future<void> delete(String key) => _storage.delete(key: key);
}

/// A [SecretStore] in memory, for tests. Set [failReads] or [failWrites] to act like a store
/// that cannot be used.
class MemorySecretStore implements SecretStore {
  MemorySecretStore([Map<String, String>? values]) : values = values ?? {};

  final Map<String, String> values;
  bool failReads = false;
  bool failWrites = false;

  @override
  Future<String?> read(String key) async {
    if (failReads) throw StateError('secure storage cannot be read');
    return values[key];
  }

  @override
  Future<void> write(String key, String value) async {
    if (failWrites) throw StateError('secure storage cannot be written');
    values[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    if (failWrites) throw StateError('secure storage cannot be written');
    values.remove(key);
  }
}

/// The PIN senders must know, kept in secure storage rather than in `settings.json`.
///
/// It is stored as the PIN itself, not a hash: the Rust core compares the PIN a sender sends
/// against it (in constant time), so it needs the value, and a hash of a 4 to 8 digit PIN
/// would be reversed in moments anyway. Secure storage keeps it out of plain files, backups
/// of the settings and casual reading.
class ReceivePinStore {
  const ReceivePinStore(this._store);

  static const _key = 'way2go.receive-pin.v1';

  final SecretStore _store;

  /// The stored PIN, or empty for none. Throws if secure storage cannot be read.
  Future<String> read() async => await _store.read(_key) ?? '';

  /// Stores `pin`, or removes it when empty.
  Future<void> write(String pin) =>
      pin.isEmpty ? _store.delete(_key) : _store.write(_key, pin);
}
