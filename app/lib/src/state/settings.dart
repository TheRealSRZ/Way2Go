import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../json_store.dart';
import '../l10n.dart';
import '../secure_store.dart';
import 'hiding.dart';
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

/// What closing the window does on Windows.
enum WhenClosed {
  /// Ask, until the user has answered once.
  ask,

  /// Keep running in the notification area.
  keep,

  /// Quit.
  quit,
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
    this.hidden = false,
    this.whenClosed = WhenClosed.ask,
    this.notifications = true,
    this.guideSeen = true,
    this.checkUpdates = false,
    this.language = AppLanguage.system,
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

  /// Whether devices that are not trusted are turned away without asking.
  final bool onlyTrusted;

  /// Whether this device is hidden from others on the network: it announces nothing, and only those
  /// [HidingNotifier] lets in get an answer. Changed with [SettingsNotifier.setHidden] alone.
  final bool hidden;

  /// What closing the window does. Only used on Windows.
  final WhenClosed whenClosed;

  /// Whether Way2Go shows notifications. Only used on Windows: Android has its own switches.
  final bool notifications;

  /// Whether the first-time guide is done with. Only false on a new install: settings saved
  /// before the guide existed have no such entry, and count as seen.
  final bool guideSeen;

  /// Whether Way2Go may ask GitHub about once a day if there is a newer version. Off until the
  /// user turns it on: without it, Way2Go contacts nothing outside the local network.
  final bool checkUpdates;

  /// The language of the app.
  final AppLanguage language;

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
    bool? hidden,
    WhenClosed? whenClosed,
    bool? notifications,
    bool? guideSeen,
    bool? checkUpdates,
    AppLanguage? language,
  }) => AppSettings(
    deviceName: deviceName ?? this.deviceName,
    saveDir: saveDir ?? this.saveDir,
    pin: pin ?? this.pin,
    themeMode: themeMode ?? this.themeMode,
    keepHistory: keepHistory ?? this.keepHistory,
    historyRetention: historyRetention ?? this.historyRetention,
    receiving: receiving ?? this.receiving,
    onlyTrusted: onlyTrusted ?? this.onlyTrusted,
    hidden: hidden ?? this.hidden,
    whenClosed: whenClosed ?? this.whenClosed,
    notifications: notifications ?? this.notifications,
    guideSeen: guideSeen ?? this.guideSeen,
    checkUpdates: checkUpdates ?? this.checkUpdates,
    language: language ?? this.language,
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
    'hidden': hidden,
    'whenClosed': whenClosed.name,
    'notifications': notifications,
    'guideSeen': guideSeen,
    'checkUpdates': checkUpdates,
    'language': language.code,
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
    final whenClosed = text('whenClosed', defaults.whenClosed.name);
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
      // Anything there that is not a clear no hides this device.
      hidden: switch (json['hidden']) {
        null => defaults.hidden,
        final value => value != false,
      },
      whenClosed: WhenClosed.values.firstWhere(
        (w) => w.name == whenClosed,
        orElse: () => defaults.whenClosed,
      ),
      notifications: flag('notifications', defaults.notifications),
      guideSeen: flag('guideSeen', true),
      checkUpdates: flag('checkUpdates', defaults.checkUpdates),
      language: savedLanguage(json) ?? defaults.language,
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
      other.onlyTrusted == onlyTrusted &&
      other.hidden == hidden &&
      other.whenClosed == whenClosed &&
      other.notifications == notifications &&
      other.guideSeen == guideSeen &&
      other.checkUpdates == checkUpdates &&
      other.language == language;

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
    hidden,
    whenClosed,
    notifications,
    guideSeen,
    checkUpdates,
    language,
  );
}

/// The language in what was read from `settings.json`, or null if it says none. Also used on its
/// own, for the pages that show when the rest of the settings is not there yet.
AppLanguage? savedLanguage(Object? json) =>
    json is Map ? AppLanguage.byCode(json['language']) : null;

/// Something the user should know about from startup, shown once on the home screen.
enum StartupNotice {
  /// The receive PIN could not be read back, so receiving was turned off.
  pinLost,

  /// `settings.json` is there but could not be read, so the defaults count, and this device is
  /// hidden in case it was before.
  settingsLost,

  /// Both at once.
  settingsAndPinLost;

  /// Whether the settings are not those the user chose.
  bool get settingsUnread => this != pinLost;
}

/// Reads saved settings and the receive PIN.
///
/// Moves a PIN that an older version saved in plain text into secure storage, and removes it
/// from `settings.json`. If a PIN was set but cannot be read back, receiving is turned off
/// rather than left open without the PIN, and [StartupNotice.pinLost] is returned.
///
/// If the settings are there but cannot be read, nobody knows whether this device was hidden. It
/// then starts hidden, with [StartupNotice.settingsLost], or if the PIN cannot be read either, with
/// receiving off and [StartupNotice.settingsAndPinLost]. The file is left as it is: it may only be in
/// use by another program right now.
///
/// On a new install (`defaults` say the guide was not seen) that is noted straight away: from
/// the next start on, nothing else tells it from an older install that never saved settings.
Future<(AppSettings, StartupNotice?)> loadSettings(
  JsonStore store,
  ReceivePinStore pins,
  AppSettings defaults,
) async {
  final json = await store.read();
  if (store.damaged || json != null && json is! Map) {
    final settings = defaults.copyWith(hidden: true);
    try {
      return (
        settings.copyWith(pin: await pins.read()),
        StartupNotice.settingsLost,
      );
    } on Object {
      // There may have been a PIN.
      return (
        settings.copyWith(receiving: false),
        StartupNotice.settingsAndPinLost,
      );
    }
  }
  var settings = AppSettings.fromJson(json, defaults);
  if (json == null && !defaults.guideSeen) {
    await _tryWrite(store, const {'v': 2, 'guideSeen': false});
  }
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
    await _tryWrite(store, settings.toJson());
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
    await _tryWrite(store, settings.toJson());
    return (settings, StartupNotice.pinLost);
  }
  return (settings.copyWith(pin: pin), null);
}

/// Saves settings during startup, where a failed write must not stop the app opening.
Future<void> _tryWrite(JsonStore store, Map<String, Object?> json) async {
  try {
    await store.write(json);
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

  /// Applies and saves what `change` makes of the settings. Throws if the core cannot use it, for
  /// example when the save folder cannot be created, or the PIN cannot be stored; the old settings
  /// then stay.
  ///
  /// `change` gets the settings as they are when its turn comes, so that it cannot bring back what
  /// another change just did. Leaves [AppSettings.hidden] as it is, which only [setHidden] changes.
  Future<void> apply(AppSettings Function(AppSettings current) change) =>
      _queued(() => _apply(change(state)));

  /// The change before the next one.
  Future<void> _last = Future.value();

  /// Runs one change after another: each saves the settings as a whole, so one that is still under
  /// way could undo in the file what another just did.
  Future<void> _queued(Future<void> Function() change) {
    final done = _last.then((_) async {
      if (ref.mounted) await change();
    });
    _last = done.then((_) {}, onError: (_) {});
    return done;
  }

  Future<void> _apply(AppSettings next) async {
    final current = state;
    next = next.copyWith(hidden: current.hidden);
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
      // Stops the server too, but the sender is told sooner this way.
      if (!next.receiving) ref.read(incomingProvider.notifier).stopAll();
      await backend.setReceiving(on: next.receiving);
    }
    state = next;
    if (next.onlyTrusted != current.onlyTrusted) {
      ref.read(hidingProvider.notifier).onlyTrustedChanged();
    }
    await ref.read(settingsStoreProvider).write(next.toJson());
  }

  /// Hides this device, or shows it again. Throws if that does not work or cannot be saved; nothing
  /// has changed then, so that the app never says that this device is hidden when it is not, nor
  /// forgets it at the next start.
  Future<void> setHidden({required bool on}) =>
      _queued(() => on ? _hide() : _show());

  Future<void> _hide() async {
    if (state.hidden) return;
    final hiding = ref.read(hidingProvider.notifier);
    // Before it is saved: the sooner the better.
    try {
      hiding.hide();
    } finally {
      // Whether it is hidden is for the core to say, also if this failed.
      state = state.copyWith(
        hidden: ref.read(hidingProvider) != HidingStatus.off,
      );
    }
    try {
      await _save();
    } on Object {
      hiding.show();
      state = state.copyWith(hidden: false);
      rethrow;
    }
  }

  Future<void> _show() async {
    if (!state.hidden) return;
    final store = ref.read(settingsStoreProvider);
    // The other way around, so that nobody sees this device unless all of it worked.
    await store.write(state.copyWith(hidden: false).toJson());
    try {
      ref.read(hidingProvider.notifier).show();
    } on Object {
      await _tryWrite(store, state.toJson());
      rethrow;
    }
    state = state.copyWith(hidden: false);
  }

  Future<void> _save() => ref.read(settingsStoreProvider).write(state.toJson());

  /// Notes that the guide is done with. If that cannot be saved, it stays closed in this run.
  ///
  /// Adds only this to the saved file: the device name and folder keep following the
  /// system's until the user picks their own.
  Future<void> markGuideSeen() => _queued(_markGuideSeen);

  Future<void> _markGuideSeen() async {
    if (state.guideSeen) return;
    state = state.copyWith(guideSeen: true);
    final store = ref.read(settingsStoreProvider);
    try {
      final saved = await store.read();
      await store.write({
        if (saved is Map<String, Object?>) ...saved else 'v': 2,
        'guideSeen': true,
      });
    } on Object {
      // The guide is in Settings anyway; nothing the user needs to hear about.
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
