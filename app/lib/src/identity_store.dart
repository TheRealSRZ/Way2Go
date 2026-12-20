import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'rust/api/device.dart' as rust;

/// What the UI needs to know about this device's identity.
class DeviceInfo {
  const DeviceInfo({required this.name, required this.fingerprint});

  /// The name other devices see.
  final String name;

  /// 64-character hex fingerprint over the Ed25519 and ML-DSA-65 public keys.
  final String fingerprint;
}

/// This device's stored identity.
class StoredIdentity {
  const StoredIdentity({required this.secret, required this.fingerprint});

  /// The opaque secret-key blob, handed straight back to the Rust core.
  final Uint8List secret;

  /// Its fingerprint as hex.
  final String fingerprint;
}

/// Loads this device's identity from secure storage, or creates one on first run.
///
/// The secret keys never leave the Rust core except as an opaque blob that goes straight into
/// Android Keystore-backed storage or Windows DPAPI, and back into the core at startup.
class IdentityStore {
  IdentityStore({FlutterSecureStorage? storage})
    : _storage = storage ?? const FlutterSecureStorage();

  static const _key = 'way2go.identity.v1';

  final FlutterSecureStorage _storage;

  /// Returns the stored identity, creating and storing one if needed.
  Future<StoredIdentity> loadOrCreate() async {
    final stored = await _storage.read(key: _key);
    if (stored != null) {
      final secret = base64Decode(stored);
      final fingerprint = await rust.identityFingerprint(secret: secret);
      return StoredIdentity(secret: secret, fingerprint: fingerprint);
    }
    final created = await rust.createIdentity();
    await _storage.write(key: _key, value: base64Encode(created.secret));
    return StoredIdentity(
      secret: created.secret,
      fingerprint: created.fingerprint,
    );
  }
}
