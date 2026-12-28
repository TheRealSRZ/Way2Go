import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../json_store.dart';
import '../rust/api/types.dart';
import 'name_key.dart';

/// A device the user has verified by comparing the verification code on both screens.
///
/// Only public facts are kept: the fingerprint is the device's public identity, not a secret.
/// Verification codes are never stored; they may differ from one connection to the next.
@immutable
class TrustedDevice {
  const TrustedDevice({
    required this.fingerprint,
    required this.name,
    required this.kind,
    required this.verifiedAt,
    this.nickname,
    this.autoAccept = false,
  });

  /// Full 64-character lowercase hex fingerprint, proven when the user verified it.
  final String fingerprint;

  /// The name the device last gave over a verified connection.
  final String name;

  /// What the user calls it on this device, if they renamed it here.
  final String? nickname;

  final DeviceKind kind;

  /// When the user confirmed the codes matched.
  final DateTime verifiedAt;

  /// Whether files from it are saved without asking. Off until the user turns it on; see
  /// `IncomingNotifier` for what is asked about all the same.
  final bool autoAccept;

  /// The nickname if there is one, else the device's own name.
  String get displayName => nickname ?? name;

  /// Longest stored name or nickname, in characters. Matches the core's limit for names.
  static const maxNameLength = 64;

  /// Longest nickname the user can type.
  static const maxNicknameLength = 40;

  static final _hex64 = RegExp(r'^[0-9a-f]{64}$');

  /// Whether `fingerprint` is a full fingerprint as the core writes it.
  static bool isFingerprint(String fingerprint) => _hex64.hasMatch(fingerprint);

  TrustedDevice copyWith({
    String? name,
    String? nickname,
    bool clearNickname = false,
    bool? autoAccept,
  }) => TrustedDevice(
    fingerprint: fingerprint,
    name: name ?? this.name,
    nickname: clearNickname ? null : nickname ?? this.nickname,
    kind: kind,
    verifiedAt: verifiedAt,
    autoAccept: autoAccept ?? this.autoAccept,
  );

  Map<String, Object?> toJson() => {
    'fp': fingerprint,
    'name': name,
    if (nickname != null) 'nick': nickname,
    'kind': kind.name,
    'at': verifiedAt.toUtc().toIso8601String(),
    if (autoAccept) 'auto': true,
  };

  /// Reads one saved entry; null if it is damaged in any way.
  static TrustedDevice? fromJson(Object? json) {
    if (json is! Map) return null;
    final fingerprint = json['fp'];
    final name = json['name'];
    final nickname = json['nick'];
    final at = DateTime.tryParse('${json['at']}');
    if (fingerprint is! String || !isFingerprint(fingerprint)) return null;
    if (name is! String || at == null) return null;
    return TrustedDevice(
      fingerprint: fingerprint,
      name: _clip(name),
      nickname: nickname is String && nickname.trim().isNotEmpty
          ? _clip(nickname.trim())
          : null,
      kind: DeviceKind.values.firstWhere(
        (k) => k.name == json['kind'],
        orElse: () => DeviceKind.desktop,
      ),
      verifiedAt: at.toLocal(),
      // Anything but a clear yes means asking.
      autoAccept: json['auto'] == true,
    );
  }

  static String _clip(String text) =>
      text.length > maxNameLength ? text.substring(0, maxNameLength) : text;

  @override
  bool operator ==(Object other) =>
      other is TrustedDevice &&
      other.fingerprint == fingerprint &&
      other.name == name &&
      other.nickname == nickname &&
      other.kind == kind &&
      other.verifiedAt == verifiedAt &&
      other.autoAccept == autoAccept;

  @override
  int get hashCode =>
      Object.hash(fingerprint, name, nickname, kind, verifiedAt, autoAccept);
}

/// Thrown when the user tries to trust more than [TrustedDevicesNotifier.limit] devices.
class TrustListFull implements Exception {
  const TrustListFull();
}

/// Where trusted devices are saved. Overridden in `main` and in tests.
final trustedStoreProvider = Provider<JsonStore>((ref) => MemoryJsonStore());

/// The trusted devices the app started with. Overridden in `main` and in tests.
final initialTrustedProvider = Provider<List<TrustedDevice>>((ref) => const []);

/// Reads the saved trusted devices, skipping damaged entries and anything past the limit.
Future<List<TrustedDevice>> loadTrusted(JsonStore store) async {
  final json = await store.read();
  final list = json is Map ? json['devices'] : null;
  if (list is! List) return const [];
  final seen = <String>{};
  return [
    for (final item in list.take(TrustedDevicesNotifier.limit * 2))
      if (TrustedDevice.fromJson(item) case final device?
          when seen.add(device.fingerprint))
        device,
  ].take(TrustedDevicesNotifier.limit).toList();
}

/// The devices this user has verified, by fingerprint.
///
/// Nothing here ever trusts a device by itself: [trust] is only called when the user confirms
/// that the codes match, and an entry is only replaced after the user removes it.
class TrustedDevicesNotifier extends Notifier<Map<String, TrustedDevice>> {
  /// The most devices kept, so the file stays small.
  static const limit = 100;

  @override
  Map<String, TrustedDevice> build() => {
    for (final d in ref.watch(initialTrustedProvider)) d.fingerprint: d,
  };

  /// The trusted entry for `fingerprint`, if any.
  TrustedDevice? lookup(String fingerprint) => state[fingerprint];

  /// Devices whose removal is being saved, and those that are to be asked about again. They count
  /// as gone from the moment the user said so, not only once the file is written.
  final Set<String> _leaving = {};
  final Set<String> _askingAgain = {};

  /// Whether the user trusts the device with `fingerprint` right now.
  bool isTrusted(String fingerprint) =>
      state.containsKey(fingerprint) && !_leaving.contains(fingerprint);

  /// Whether files from the device with `fingerprint` may be accepted without asking right now.
  bool mayAutoAccept(String fingerprint) =>
      isTrusted(fingerprint) &&
      state[fingerprint]!.autoAccept &&
      !_askingAgain.contains(fingerprint);

  /// Marks a device trusted after the user compared the codes. `fingerprint` must be the one
  /// proven over the connection whose code they compared. Keeps an existing entry as it is.
  Future<void> trust({
    required String fingerprint,
    required String name,
    required DeviceKind kind,
    DateTime? now,
  }) async {
    if (!TrustedDevice.isFingerprint(fingerprint)) {
      throw ArgumentError('not a fingerprint');
    }
    await _change((devices) {
      if (devices.containsKey(fingerprint)) return null;
      if (devices.length >= limit) throw const TrustListFull();
      return {
        ...devices,
        fingerprint: TrustedDevice(
          fingerprint: fingerprint,
          name: TrustedDevice._clip(name),
          kind: kind,
          verifiedAt: now ?? DateTime.now(),
        ),
      };
    });
  }

  /// Sets a local nickname; empty clears it.
  Future<void> rename(String fingerprint, String nickname) async {
    final trimmed = nickname.trim();
    await _edit(
      fingerprint,
      (device) => trimmed.isEmpty
          ? device.copyWith(clearNickname: true)
          : device.copyWith(nickname: TrustedDevice._clip(trimmed)),
    );
  }

  /// Saves files from a device without asking from now on, or asks again.
  Future<void> setAutoAccept(String fingerprint, {required bool on}) async {
    if (!on) _askingAgain.add(fingerprint);
    try {
      await _edit(fingerprint, (device) => device.copyWith(autoAccept: on));
    } finally {
      if (!on) _askingAgain.remove(fingerprint);
    }
  }

  /// Notes the name a trusted device gave over a connection that proved its fingerprint.
  void sawName(String fingerprint, String name) {
    final device = state[fingerprint];
    final clipped = TrustedDevice._clip(name);
    if (device == null || clipped.isEmpty || device.name == clipped) return;
    _edit(fingerprint, (device) => device.copyWith(name: clipped)).ignore();
  }

  /// Forgets a device. Sending to it or receiving from it asks for the code again.
  Future<void> remove(String fingerprint) async {
    _leaving.add(fingerprint);
    try {
      await _change(
        (devices) => devices.containsKey(fingerprint)
            ? ({...devices}..remove(fingerprint))
            : null,
      );
    } finally {
      _leaving.remove(fingerprint);
    }
  }

  /// The trusted device whose name `name` is, or looks like, when `fingerprint` is not that
  /// device: a sign that its identity changed, or that another device is pretending to be it.
  /// Both the name the device gave and the user's own name for it count.
  TrustedDevice? impersonated(String fingerprint, String name) {
    if (state.containsKey(fingerprint)) return null;
    final wanted = nameKey(name);
    if (wanted.isEmpty) return null;
    for (final device in state.values) {
      final nickname = device.nickname;
      if (nameKey(device.name) == wanted ||
          (nickname != null && nameKey(nickname) == wanted)) {
        return device;
      }
    }
    return null;
  }

  /// The change before the next one.
  Future<void> _last = Future.value();

  Future<void> _edit(
    String fingerprint,
    TrustedDevice Function(TrustedDevice device) edit,
  ) => _change((devices) {
    final device = devices[fingerprint];
    return device == null ? null : {...devices, fingerprint: edit(device)};
  });

  /// Saves what `change` makes of the list, then shows it. If saving fails nothing changes and the
  /// error is thrown.
  ///
  /// One change after another, each to what the one before it left: a new name that arrives while a
  /// removal is being saved must not bring the device back.
  Future<void> _change(
    Map<String, TrustedDevice>? Function(Map<String, TrustedDevice> devices)
    change,
  ) {
    final done = _last.then((_) async {
      if (!ref.mounted) return;
      final next = change(state);
      if (next != null) await _save(next);
    });
    _last = done.then((_) {}, onError: (_) {});
    return done;
  }

  Future<void> _save(Map<String, TrustedDevice> next) async {
    final list = next.values.toList()
      ..sort((a, b) => a.verifiedAt.compareTo(b.verifiedAt));
    await ref.read(trustedStoreProvider).write({
      'v': 1,
      'devices': [for (final d in list) d.toJson()],
    });
    if (ref.mounted) state = next;
  }
}

final trustedProvider =
    NotifierProvider<TrustedDevicesNotifier, Map<String, TrustedDevice>>(
      TrustedDevicesNotifier.new,
    );
