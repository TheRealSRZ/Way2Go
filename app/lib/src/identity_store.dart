import 'dart:convert';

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

/// Loads this device's identity from secure storage, or creates one on first run.
///
/// The secret keys never leave the Rust core except as an opaque blob that goes straight into
/// Android Keystore-backed storage or Windows DPAPI.
class IdentityStore {
  IdentityStore({FlutterSecureStorage? storage})
    : _storage = storage ?? const FlutterSecureStorage();

  static const _key = 'way2go.identity.v1';

  final FlutterSecureStorage _storage;

  /// Returns the stored identity's fingerprint, creating and storing an identity if needed.
  Future<String> loadOrCreateFingerprint() async {
    final stored = await _storage.read(key: _key);
    if (stored != null) {
      return rust.identityFingerprint(secret: base64Decode(stored));
    }
    final created = await rust.createIdentity();
    await _storage.write(key: _key, value: base64Encode(created.secret));
    return created.fingerprint;
  }
}
