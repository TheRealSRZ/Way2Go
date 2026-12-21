import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../json_store.dart';
import '../secure_store.dart';
import 'incoming.dart';
import 'providers.dart';

/// How long the transfer history keeps entries.
enum HistoryRetention {
  /// Until the user clears it (still only the most recent 200 entries).
  forever(null),

  /// 30 days.
  month(Duration(days: 30)),

  /// 7 days.
  week(Duration(days: 7));

  const HistoryRetention(this.keep);

  /// How long an entry stays, or null for no time limit.
  final Duration? keep;
}

/// What the user can change on the settings screen.
@immutable
class AppSettings {
  const AppSettings({
    required this.deviceName,
    required this.saveDir,
    this.pin = '',
    this.themeMode = ThemeMode.system,
    this.keepHistory = true,
    this.historyRetention = HistoryRetention.forever,
    this.receiving = true,
    this.onlyTrusted = false,
  });

  /// The name other devices see.
  final String deviceName;

  /// Where received files go.
  final String saveDir;

  /// The PIN senders must know, or empty for none. Lives in secure storage, never in
  /// `settings.json`; see [ReceivePinStore].
  final String pin;

  /// Light, dark or follow the system.
  final ThemeMode themeMode;

  /// Whether finished transfers are added to the history.
  final bool keepHistory;

  /// How long history entries are kept.
  final HistoryRetention historyRetention;

  /// Whether this device accepts transfers and lets others find it.
  final bool receiving;

  /// Whether offers from devices that are not trusted are declined without asking.
  final bool onlyTrusted;

  /// Longest device name, in characters. The core shortens longer names anyway.
  static const maxNameLength = 40;

  AppSettings copyWith({
    String? deviceName,
    String? saveDir,
    String? pin,
    ThemeMode? themeMode,
    bool? keepHistory,
    HistoryRetention? historyRetention,
    bool? receiving,
    bool? onlyTrusted,
  }) => AppSettings(
    deviceName: deviceName ?? this.deviceName,
    saveDir: saveDir ?? this.saveDir,
    pin: pin ?? this.pin,
    themeMode: themeMode ?? this.themeMode,
    keepHistory: keepHistory ?? this.keepHistory,
    historyRetention: historyRetention ?? this.historyRetention,
    receiving: receiving ?? this.receiving,
    onlyTrusted: onlyTrusted ?? this.onlyTrusted,
  );

  /// What goes in `settings.json`. Not the PIN: only whether one is set, so a PIN that
  /// cannot be read back later is noticed instead of quietly dropped.
  Map<String, Object?> toJson() => {
    'v': 2,
    'deviceName': deviceName,
    'saveDir': saveDir,
    'pinSet': pin.isNotEmpty,
    'theme': themeMode.name,
    'keepHistory': keepHistory,
    'historyRetention': historyRetention.name,
    'receiving': receiving,
    'onlyTrusted': onlyTrusted,
  };

  /// Reads saved settings. Anything missing or unreadable falls back to `defaults`. The PIN
  /// is not read from here; see [loadSettings].
  static AppSettings fromJson(Object? json, AppSettings defaults) {
    if (json is! Map) return defaults;
    String text(String key, String fallback) {
      final value = json[key];
      return value is String ? value : fallback;
    }

    bool flag(String key, bool fallback) {
      final value = json[key];
      return value is bool ? value : fallback;
    }

    final name = text('deviceName', '').trim();
    final theme = text('theme', defaults.themeMode.name);
    final retention = text('historyRetention', defaults.historyRetention.name);
    return AppSettings(
      deviceName: name.isEmpty ? defaults.deviceName : name,
      saveDir: text('saveDir', defaults.saveDir),
      pin: defaults.pin,
      themeMode: ThemeMode.values.firstWhere(
        (m) => m.name == theme,
        orElse: () => defaults.themeMode,
      ),
      keepHistory: flag('keepHistory', defaults.keepHistory),
      historyRetention: HistoryRetention.values.firstWhere(
        (r) => r.name == retention,
        orElse: () => defaults.historyRetention,
      ),
      receiving: flag('receiving', defaults.receiving),
      onlyTrusted: flag('onlyTrusted', defaults.onlyTrusted),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is AppSettings &&
      other.deviceName == deviceName &&
      other.saveDir == saveDir &&
      other.pin == pin &&
      other.themeMode == themeMode &&
      other.keepHistory == keepHistory &&
      other.historyRetention == historyRetention &&
      other.receiving == receiving &&
      other.onlyTrusted == onlyTrusted;

  @override
  int get hashCode => Object.hash(
    deviceName,
    saveDir,
    pin,
    themeMode,
    keepHistory,
    historyRetention,
    receiving,
    onlyTrusted,
  );
}

/// Something the user should know about from startup, shown once on the home screen.
enum StartupNotice {
  /// The receive PIN could not be read back, so receiving was turned off.
  pinLost,
}

/// Reads saved settings and the receive PIN.
///
/// Moves a PIN that an older version saved in plain text into secure storage, and removes it
/// from `settings.json`. If a PIN was set but cannot be read back, receiving is turned off
/// rather than left open without the PIN, and [StartupNotice.pinLost] is returned.
Future<(AppSettings, StartupNotice?)> loadSettings(
  JsonStore store,
  ReceivePinStore pins,
  AppSettings defaults,
) async {
  final json = await store.read();
  var settings = AppSettings.fromJson(json, defaults);
  final legacy = json is Map ? json['pin'] : null;
  if (legacy is String) {
    // Saved by Way2Go 0.1 in plain text.
    if (legacy.isNotEmpty) {
      try {
        await pins.write(legacy);
      } on Object {
        // Secure storage is not usable right now. Keep the file as it is and use the PIN,
        // so receiving stays protected; the move is tried again next time.
        return (settings.copyWith(pin: legacy), null);
      }
    }
    settings = settings.copyWith(pin: legacy);
    await _tryWrite(store, settings);
    return (settings, null);
  }

  String pin;
  try {
    pin = await pins.read();
  } on Object {
    pin = '';
  }
  final pinSet = json is Map && json['pinSet'] == true;
  if (pin.isEmpty && pinSet) {
    settings = settings.copyWith(receiving: false);
    await _tryWrite(store, settings);
    return (settings, StartupNotice.pinLost);
  }
  return (settings.copyWith(pin: pin), null);
}

/// Saves settings during startup, where a failed write must not stop the app opening.
Future<void> _tryWrite(JsonStore store, AppSettings settings) async {
  try {
    await store.write(settings.toJson());
  } on Object {
    // Tried again the next time a setting changes or the app starts.
  }
}

/// Where settings are saved. Overridden in `main` and in tests.
final settingsStoreProvider = Provider<JsonStore>((ref) => MemoryJsonStore());

/// Where the receive PIN is kept. Overridden in `main` and in tests.
final pinStoreProvider = Provider<ReceivePinStore>(
  (ref) => ReceivePinStore(MemorySecretStore()),
);

/// The settings the app started with. Overridden in `main` and in tests.
final initialSettingsProvider = Provider<AppSettings>(
  (ref) => const AppSettings(deviceName: 'This device', saveDir: ''),
);

/// A notice from startup, if any. Overridden in `main` and in tests.
final initialNoticeProvider = Provider<StartupNotice?>((ref) => null);

/// The startup notice until the user dismisses it.
class StartupNoticeNotifier extends Notifier<StartupNotice?> {
  @override
  StartupNotice? build() => ref.watch(initialNoticeProvider);

  void dismiss() => state = null;
}

final startupNoticeProvider =
    NotifierProvider<StartupNoticeNotifier, StartupNotice?>(
      StartupNoticeNotifier.new,
    );

/// The current settings. Changes go to the Rust core and to disk.
class SettingsNotifier extends Notifier<AppSettings> {
  @override
  AppSettings build() => ref.watch(initialSettingsProvider);

  /// Applies and saves `next`. Throws if the core cannot use it, for example when the save
  /// folder cannot be created, or the PIN cannot be stored; the old settings then stay.
  Future<void> apply(AppSettings next) async {
    final current = state;
    if (next == current) return;
    final backend = ref.read(backendProvider);
    final coreChanged =
        next.deviceName != current.deviceName ||
        next.saveDir != current.saveDir ||
        next.pin != current.pin;
    if (coreChanged) {
      await backend.updateSettings(
        deviceName: next.deviceName,
        saveDir: next.saveDir,
        pin: next.pin,
      );
    }
    if (next.pin != current.pin) {
      try {
        await ref.read(pinStoreProvider).write(next.pin);
      } on Object {
        // Keep the core and the stored PIN in step.
        await backend.updateSettings(
          deviceName: current.deviceName,
          saveDir: current.saveDir,
          pin: current.pin,
        );
        rethrow;
      }
    }
    if (next.receiving != current.receiving) {
      if (!next.receiving) _stopIncoming();
      await backend.setReceiving(on: next.receiving);
    }
    state = next;
    await ref.read(settingsStoreProvider).write(next.toJson());
  }

  /// Turning receiving off stops the server; cancel a transfer first so its partial files
  /// are deleted and the sender is told.
  void _stopIncoming() {
    final incoming = ref.read(incomingProvider);
    if (incoming == null) return;
    switch (incoming.status) {
      case IncomingStatus.asking:
        ref.read(incomingProvider.notifier).decline();
      case IncomingStatus.receiving:
        ref.read(incomingProvider.notifier).cancel();
      case IncomingStatus.finished || IncomingStatus.cancelled:
        break;
    }
  }
}

final settingsProvider = NotifierProvider<SettingsNotifier, AppSettings>(
  SettingsNotifier.new,
);

/// Turns the folder Android's folder picker returns (a `content://` tree URI) into a file
/// path Way2Go can write to, or null if it is not on the phone's storage.
///
/// `primaryRoot` is the phone's main storage, such as `/storage/emulated/0`, and `downloads`
/// its public Downloads folder.
String? androidTreeUriToPath(
  Uri uri, {
  required String primaryRoot,
  String? downloads,
}) {
  if (uri.scheme == 'file') return uri.toFilePath();
  final segments = uri.pathSegments;
  final at = segments.indexOf('tree');
  if (uri.scheme != 'content' || at < 0 || at + 1 >= segments.length) {
    return null;
  }
  final id = segments[at + 1];
  switch (uri.host) {
    case 'com.android.externalstorage.documents':
      final colon = id.indexOf(':');
      if (colon < 0) return null;
      final volume = id.substring(0, colon);
      final rest = id.substring(colon + 1);
      final root = volume == 'primary' ? primaryRoot : '/storage/$volume';
      return rest.isEmpty ? root : '$root/$rest';
    case 'com.android.providers.downloads.documents':
      if (id == 'downloads') return downloads ?? '$primaryRoot/Download';
      if (id.startsWith('raw:')) return id.substring(4);
      return null;
    default:
      return null;
  }
}
