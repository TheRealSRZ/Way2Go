import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart' show immutable;

import '../json_store.dart';
import '../update_check.dart';
import 'history.dart' show clockProvider;
import 'settings.dart';

/// The version of Way2Go that is running. Overridden in `main` and in tests.
final appVersionProvider = Provider<AppVersion>(
  (ref) => const AppVersion(0, 0, 0),
);

/// Whether this build has the update check, see [updateCheckBuiltIn].
final updateCheckAvailableProvider = Provider<bool>(
  (ref) => updateCheckBuiltIn,
);

/// Where the time of the last check and its answer are kept. Overridden in `main`.
final updatesStoreProvider = Provider<JsonStore>((ref) => MemoryJsonStore());

/// How the newest version is looked up. The default knows nothing, so tests never use the
/// network; the app overrides it with [fetchLatestRelease].
final updateFetcherProvider = Provider<UpdateFetcher>(
  (ref) =>
      () async => null,
);

/// How the changelog is opened. The app overrides it with [openChangelog].
final changelogOpenerProvider = Provider<ChangelogOpener>(
  (ref) =>
      () async => false,
);

/// Shortest time between two automatic checks.
const updateCheckInterval = Duration(hours: 24);

/// What is known about newer versions.
@immutable
class UpdateInfo {
  const UpdateInfo({this.latest, this.dismissed});

  /// The newest release as of the last check that got an answer.
  final AppVersion? latest;

  /// The newest version whose card the user dismissed.
  final AppVersion? dismissed;
}

/// How a check the user asked for ended.
enum UpdateAnswer {
  /// There is a newer version, [UpdateInfo.latest].
  newer,

  /// This is the newest version.
  upToDate,

  /// GitHub gave no usable answer.
  unreachable,
}

/// Finds out about new versions. It only ever learns a version number: Way2Go downloads and
/// installs nothing.
///
/// There are two ways to a request, and no other. [checkIfDue] runs by itself, but does nothing
/// unless the user turned on [AppSettings.checkUpdates]. [checkNow] is the user pressing
/// **Check now**.
class UpdatesNotifier extends Notifier<UpdateInfo> {
  DateTime? _lastAttempt;
  Future<void>? _loading;
  Future<AppVersion?>? _asking;
  Future<void> _saving = Future.value();

  @override
  UpdateInfo build() => const UpdateInfo();

  bool get _available => ref.read(updateCheckAvailableProvider);

  bool get _mayCheckByItself =>
      _available && ref.read(settingsProvider).checkUpdates;

  /// Checks if the user turned that on and the last attempt, successful or not, is a day ago.
  /// Says nothing when it fails.
  Future<void> checkIfDue() async {
    if (!_mayCheckByItself) return;
    await _load();
    if (!ref.mounted || _asking != null || !_due) return;
    // Saved before asking. Without that, an app that is opened often could ask every time.
    if (!await _saveAttempt()) return;
    // The user may have turned the setting off in the meantime.
    if (!ref.mounted || !_mayCheckByItself) return;
    await _ask();
  }

  /// Checks right away, whatever the setting, because the user asked for it.
  Future<UpdateAnswer> checkNow() async {
    if (!_available) return UpdateAnswer.unreachable;
    await _load();
    if (!ref.mounted) return UpdateAnswer.unreachable;
    unawaited(_saveAttempt());
    final latest = await _ask();
    if (latest == null || !ref.mounted) return UpdateAnswer.unreachable;
    return latest > ref.read(appVersionProvider)
        ? UpdateAnswer.newer
        : UpdateAnswer.upToDate;
  }

  /// Hides the card for the version it shows. A newer one shows it again.
  Future<void> dismiss() async {
    state = UpdateInfo(latest: state.latest, dismissed: state.latest);
    await _save();
  }

  /// The difference is taken both ways, so that a clock that was wrong and then set back (even
  /// by years) does not stop the checks until it has caught up.
  bool get _due {
    final last = _lastAttempt;
    return last == null ||
        ref.read(clockProvider)().difference(last).abs() >= updateCheckInterval;
  }

  Future<AppVersion?> _ask() => _asking ??= () async {
    try {
      final latest = await ref.read(updateFetcherProvider)();
      if (latest != null && ref.mounted) {
        state = UpdateInfo(latest: latest, dismissed: state.dismissed);
        unawaited(_save());
      }
      return latest;
    } on Object {
      return null;
    } finally {
      _asking = null;
    }
  }();

  Future<bool> _saveAttempt() {
    _lastAttempt = ref.read(clockProvider)();
    return _save();
  }

  /// Saves after any save still running, because two at once would write the same file.
  /// Returns whether it worked.
  Future<bool> _save() {
    final store = ref.read(updatesStoreProvider);
    final json = {
      'v': 1,
      'lastAttempt': _lastAttempt?.toUtc().toIso8601String(),
      'latest': state.latest?.toString(),
      'dismissed': state.dismissed?.toString(),
    };
    final saved = _saving.then((_) async {
      try {
        await store.write(json);
        return true;
      } on Object {
        return false;
      }
    });
    _saving = saved;
    return saved;
  }

  /// Reads what was saved, once. Not done at startup, only when a check may follow.
  Future<void> _load() => _loading ??= () async {
    Object? json;
    try {
      json = await ref.read(updatesStoreProvider).read();
    } on Object {
      return;
    }
    if (json is! Map || !ref.mounted) return;
    final last = json['lastAttempt'];
    _lastAttempt = last is String ? DateTime.tryParse(last) : null;
    state = UpdateInfo(
      latest: AppVersion.tryParse(json['latest']),
      dismissed: AppVersion.tryParse(json['dismissed']),
    );
  }();
}

final updatesProvider = NotifierProvider<UpdatesNotifier, UpdateInfo>(
  UpdatesNotifier.new,
);

/// The newer version there is, or null when this one is the newest as far as Way2Go knows.
final newerVersionProvider = Provider<AppVersion?>((ref) {
  final latest = ref.watch(updatesProvider).latest;
  return latest != null && latest > ref.watch(appVersionProvider)
      ? latest
      : null;
});

/// The newer version the home screen should mention. Null while the setting is off, and once
/// the user dismissed that version.
final announcedVersionProvider = Provider<AppVersion?>((ref) {
  if (!ref.watch(updateCheckAvailableProvider) ||
      !ref.watch(settingsProvider.select((s) => s.checkUpdates))) {
    return null;
  }
  final newer = ref.watch(newerVersionProvider);
  final dismissed = ref.watch(updatesProvider).dismissed;
  return newer != null && (dismissed == null || newer > dismissed)
      ? newer
      : null;
});
