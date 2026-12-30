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

  /// Removes everything, also if the store cannot be read any more, so that it can be used again.
  Future<void> wipe();
}

/// Android: the plugin's standard scheme (flutter_secure_storage 11). Values are encrypted
/// with AES-GCM under a random key that is wrapped by an RSA-OAEP (SHA-256) key generated
/// inside the Android Keystore, hardware-backed on phones with a TEE, so the plain values
/// never touch the disk and the wrapping key never leaves the Keystore.
///
/// `resetOnError` is off: the plugin's default is to wipe every stored value when one cannot
/// be decrypted, which would silently replace this device's identity. Way2Go instead tells
/// the user and lets them reset it on purpose (see `IdentityStore`).
///
/// Not the plugin's Keystore-AES ("biometric") scheme: on any phone with a screen lock it
/// requires a biometric or PIN prompt to read, and the app must start, and receive, without
/// one. Switching scheme would also migrate the existing identity, a needless risk.
const secureAndroidOptions = AndroidOptions(
  resetOnError: false,
  migrateOnAlgorithmChange: true,
);

/// For [PlatformSecretStore.wipe] only. With [secureAndroidOptions] the plugin refuses even to delete
/// once the Keystore key is gone.
const _wipeAndroidOptions = AndroidOptions(
  resetOnError: true,
  migrateOnAlgorithmChange: true,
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

  /// On Windows the plugin tries forever to write its file, for example while the disk is full. The
  /// app says that something is wrong instead.
  static const _writeTime = Duration(seconds: 20);

  @override
  Future<String?> read(String key) => _storage.read(key: key);

  @override
  Future<void> write(String key, String value) =>
      _storage.write(key: key, value: value).timeout(_writeTime);

  @override
  Future<void> delete(String key) =>
      _storage.delete(key: key).timeout(_writeTime);

  @override
  Future<void> wipe() =>
      _storage.deleteAll(aOptions: _wipeAndroidOptions).timeout(_writeTime);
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

  @override
  Future<void> wipe() async {
    values.clear();
    failReads = failWrites = false;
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
