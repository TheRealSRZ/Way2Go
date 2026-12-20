import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../json_store.dart';
import 'providers.dart';

/// What the user can change on the settings screen.
@immutable
class AppSettings {
  const AppSettings({
    required this.deviceName,
    required this.saveDir,
    this.pin = '',
    this.themeMode = ThemeMode.system,
    this.keepHistory = true,
  });

  /// The name other devices see.
  final String deviceName;

  /// Where received files go.
  final String saveDir;

  /// The PIN senders must know, or empty for none.
  final String pin;

  /// Light, dark or follow the system.
  final ThemeMode themeMode;

  /// Whether finished transfers are added to the history.
  final bool keepHistory;

  /// Longest device name, in characters. The core shortens longer names anyway.
  static const maxNameLength = 40;

  AppSettings copyWith({
    String? deviceName,
    String? saveDir,
    String? pin,
    ThemeMode? themeMode,
    bool? keepHistory,
  }) => AppSettings(
    deviceName: deviceName ?? this.deviceName,
    saveDir: saveDir ?? this.saveDir,
    pin: pin ?? this.pin,
    themeMode: themeMode ?? this.themeMode,
    keepHistory: keepHistory ?? this.keepHistory,
  );

  Map<String, Object?> toJson() => {
    'v': 1,
    'deviceName': deviceName,
    'saveDir': saveDir,
    'pin': pin,
    'theme': themeMode.name,
    'keepHistory': keepHistory,
  };

  /// Reads saved settings. Anything missing or unreadable falls back to `defaults`.
  static AppSettings fromJson(Object? json, AppSettings defaults) {
    if (json is! Map) return defaults;
    String text(String key, String fallback) {
      final value = json[key];
      return value is String ? value : fallback;
    }

    final name = text('deviceName', '').trim();
    final theme = text('theme', defaults.themeMode.name);
    final keep = json['keepHistory'];
    return AppSettings(
      deviceName: name.isEmpty ? defaults.deviceName : name,
      saveDir: text('saveDir', defaults.saveDir),
      pin: text('pin', defaults.pin),
      themeMode: ThemeMode.values.firstWhere(
        (m) => m.name == theme,
        orElse: () => defaults.themeMode,
      ),
      keepHistory: keep is bool ? keep : defaults.keepHistory,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is AppSettings &&
      other.deviceName == deviceName &&
      other.saveDir == saveDir &&
      other.pin == pin &&
      other.themeMode == themeMode &&
      other.keepHistory == keepHistory;

  @override
  int get hashCode =>
      Object.hash(deviceName, saveDir, pin, themeMode, keepHistory);
}

/// Where settings are saved. Overridden in `main` and in tests.
final settingsStoreProvider = Provider<JsonStore>((ref) => MemoryJsonStore());

/// The settings the app started with. Overridden in `main` and in tests.
final initialSettingsProvider = Provider<AppSettings>(
  (ref) => const AppSettings(deviceName: 'This device', saveDir: ''),
);

/// The current settings. Changes go to the Rust core and to disk.
class SettingsNotifier extends Notifier<AppSettings> {
  @override
  AppSettings build() => ref.watch(initialSettingsProvider);

  /// Applies and saves `next`. Throws if the core cannot use it, for example when the save
  /// folder cannot be created; the old settings then stay.
  Future<void> apply(AppSettings next) async {
    final current = state;
    if (next == current) return;
    if (next.deviceName != current.deviceName ||
        next.saveDir != current.saveDir ||
        next.pin != current.pin) {
      await ref
          .read(backendProvider)
          .updateSettings(
            deviceName: next.deviceName,
            saveDir: next.saveDir,
            pin: next.pin,
          );
    }
    state = next;
    await ref.read(settingsStoreProvider).write(next.toJson());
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
