import 'dart:convert';
import 'dart:typed_data';

import 'json_store.dart';
import 'rust/api/device.dart' as rust;
import 'secure_store.dart';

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
  const StoredIdentity({
    required this.secret,
    required this.fingerprint,
    this.isNew = false,
  });

  /// The opaque secret-key blob, handed straight back to the Rust core.
  final Uint8List secret;

  /// Its fingerprint as hex.
  final String fingerprint;

  /// Whether it was made just now, because there was none.
  final bool isNew;
}

/// Why this device's identity cannot be used.
enum IdentityProblem {
  /// Secure storage could not be opened or decrypted.
  unreadable,

  /// Secure storage opened, but the identity that was there before is gone, for example
  /// after a backup was restored on another phone or PC.
  missing,

  /// The stored identity is not a valid key.
  damaged,
}

/// Thrown by [IdentityStore.load] instead of quietly making a new identity, so other devices
/// never see this one change without the user knowing.
class IdentityUnavailable implements Exception {
  const IdentityUnavailable(this.problem);

  final IdentityProblem problem;

  @override
  String toString() => 'IdentityUnavailable(${problem.name})';
}

/// Loads this device's identity from secure storage, or creates one on first run.
///
/// The secret keys never leave the Rust core except as an opaque blob that goes straight into
/// Android Keystore-backed storage or Windows DPAPI, and back into the core at startup.
///
/// Next to it, a small public record (`identity.json`, holding only the fingerprint) notes
/// that an identity exists. If secure storage later comes back empty or unreadable, the
/// record tells the two cases apart: first run, or an identity that was lost. A lost identity
/// is reported as [IdentityUnavailable]; only [reset] replaces it.
class IdentityStore {
  IdentityStore({
    required this._secrets,
    required this._record,
    Future<String> Function(Uint8List secret)? fingerprintOf,
    Future<StoredIdentity> Function()? create,
  }) : _fingerprintOf = fingerprintOf ?? _rustFingerprint,
       _create = create ?? _rustCreate;

  static const _key = 'way2go.identity.v1';

  final SecretStore _secrets;
  final JsonStore _record;
  final Future<String> Function(Uint8List secret) _fingerprintOf;
  final Future<StoredIdentity> Function() _create;

  static Future<String> _rustFingerprint(Uint8List secret) =>
      rust.identityFingerprint(secret: secret);

  static Future<StoredIdentity> _rustCreate() async {
    final created = await rust.createIdentity();
    return StoredIdentity(
      secret: created.secret,
      fingerprint: created.fingerprint,
    );
  }

  /// Returns the stored identity, creating one on first run. Throws [IdentityUnavailable]
  /// if an identity existed but cannot be read now.
  Future<StoredIdentity> load() async {
    final String? stored;
    try {
      stored = await _secrets.read(_key);
    } on Object {
      throw const IdentityUnavailable(IdentityProblem.unreadable);
    }
    if (stored == null) {
      // A record that cannot be read was not written on a first run either.
      if (await _recordedFingerprint() != null || _record.damaged) {
        throw const IdentityUnavailable(IdentityProblem.missing);
      }
      return _createAndStore();
    }
    final StoredIdentity identity;
    try {
      final secret = base64Decode(stored);
      identity = StoredIdentity(
        secret: secret,
        fingerprint: await _fingerprintOf(secret),
      );
    } on Object {
      throw const IdentityUnavailable(IdentityProblem.damaged);
    }
    if (await _recordedFingerprint() != identity.fingerprint) {
      // Installs from before the record existed, or a record that was lost: note it now. If that does
      // not work, for example because the disk is full, it is no reason not to start.
      try {
        await _writeRecord(identity.fingerprint);
      } on Object {
        // Tried again at the next start.
      }
    }
    return identity;
  }

  /// Deletes the stored identity and creates a new one. Only on the user's say-so: devices
  /// that trusted the old identity will see this one as changed.
  Future<StoredIdentity> reset() async {
    try {
      await _secrets.delete(_key);
    } on Object {
      // The store is unreadable as a whole, as when Android lost the key it is encrypted with. Then
      // nothing in it can be saved, and it would refuse the new identity too.
      await _secrets.wipe();
    }
    await _record.write(null);
    return _createAndStore();
  }

  Future<StoredIdentity> _createAndStore() async {
    final created = await _create();
    await _secrets.write(_key, base64Encode(created.secret));
    await _writeRecord(created.fingerprint);
    return StoredIdentity(
      secret: created.secret,
      fingerprint: created.fingerprint,
      isNew: true,
    );
  }

  Future<String?> _recordedFingerprint() async {
    final json = await _record.read();
    if (json is! Map) return null;
    final fingerprint = json['fingerprint'];
    return fingerprint is String && fingerprint.isNotEmpty ? fingerprint : null;
  }

  Future<void> _writeRecord(String fingerprint) =>
      _record.write({'v': 1, 'fingerprint': fingerprint});
}
