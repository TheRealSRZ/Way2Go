import 'dart:io';

import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

/// Small Android helpers written in Kotlin (see `MainActivity.kt`). Every call is a no-op on
/// other platforms.
class AndroidPlatform {
  const AndroidPlatform();

  static const _channel = MethodChannel('fyi.way2go.app/platform');

  /// Android drops incoming multicast unless an app holds a multicast lock, so discovery
  /// takes one while the app is in the foreground.
  Future<void> acquireMulticastLock() => _call('acquireMulticastLock');

  /// Releases the lock so the phone can save battery in the background.
  Future<void> releaseMulticastLock() => _call('releaseMulticastLock');

  /// The name the user gave the phone, or its model.
  Future<String?> deviceName() => _call<String>('deviceName');

  /// The public Downloads folder, on Android 11 and newer, where apps may create files
  /// without a storage permission.
  Future<String?> publicDownloadsDir() => _call<String>('publicDownloadsDir');

  /// Starts the foreground service that keeps a transfer running with the app in the
  /// background or the screen off, showing an ongoing notification with [title], [text] and a
  /// progress bar at [percent] (0 to 100; null for a moving bar). Call it while the app is on
  /// screen, because Android does not let apps start one from the background. Returns
  /// whether it started.
  Future<bool> startTransferService({
    required String title,
    required String text,
    int? percent,
  }) async =>
      await _call<bool>('startTransferService', {
        'title': title,
        'text': text,
        'percent': ?percent,
      }) ??
      false;

  /// Updates the running service's notification. Does nothing if it is not running.
  Future<void> updateTransferService({
    required String title,
    required String text,
    int? percent,
  }) => _call('updateTransferService', {
    'title': title,
    'text': text,
    'percent': ?percent,
  });

  /// Stops the service and removes its notification, once no transfer is running.
  Future<void> stopTransferService() => _call('stopTransferService');

  /// Tells the user about an incoming offer, but only while Way2Go is not on screen. Tapping
  /// it opens the app at the accept prompt; it cannot accept by itself, because the user
  /// must compare the verification code first. Returns whether it was shown.
  Future<bool> showIncomingOffer({
    required String title,
    required String text,
  }) async =>
      await _call<bool>('showIncomingOffer', {'title': title, 'text': text}) ??
      false;

  /// Removes the incoming-offer notification, once the offer is answered or gone.
  Future<void> cancelIncomingOffer() => _call('cancelIncomingOffer');

  /// Tells the user that a transfer ended, also while Way2Go is on screen. Never asks for the
  /// notification permission, but if Android is asking right now, waits for the answer.
  Future<void> showFinishedTransfer({
    required String title,
    required String text,
  }) => _call('showFinishedTransfer', {'title': title, 'text': text});

  /// On Android 13 and newer, asks once per run for permission to post notifications, if
  /// not granted yet. Returns whether notifications are allowed now.
  Future<bool> requestNotificationPermission() async =>
      await _call<bool>('requestNotificationPermission') ?? false;

  /// Whether Android shows Way2Go's notifications at all.
  Future<bool> notificationsAllowed() async =>
      await _call<bool>('notificationsAllowed') ?? true;

  /// Opens the page of the Android settings about Way2Go's notifications.
  Future<void> openNotificationSettings() => _call('openNotificationSettings');

  /// Asks Android to index a received file at [path] so galleries and file managers show it
  /// straight away. Call it after the file is complete and in its final place.
  Future<void> scanMediaFile(String path) =>
      _call('scanMediaFile', {'path': path});

  /// Gives the file picker's copies the dates of the files they were made from: [originals] has the
  /// `content://` address of each by the path of its copy. A copy whose original has no known date
  /// keeps its own. Ends within 8 seconds, see `FileDates.kt`.
  Future<void> keepFileDates(Map<String, String> originals) async {
    if (originals.isNotEmpty) {
      await _call<void>('keepFileDates', {'originals': originals});
    }
  }

  /// The language chosen for Way2Go in the Android settings, on Android 13 and newer: a language
  /// code, or "system" if there is no choice. Null where Android has no such setting.
  Future<String?> language() => _call<String>('language');

  /// Tells Android about the language: [choice] is the setting (a language code or "system"),
  /// which Android 13 and newer show in their own settings too, and [shown] is the language the
  /// app shows, for the texts Android itself displays, such as those on the lock screen.
  Future<void> setLanguage({required String choice, required String shown}) =>
      _call('setLanguage', {'choice': choice, 'shown': shown});

  Future<T?> _call<T>(String method, [Map<String, Object>? arguments]) async {
    if (!Platform.isAndroid) return null;
    try {
      return await _channel.invokeMethod<T>(method, arguments);
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    }
  }
}

/// The name other devices see for this one. `fallback` is for a phone that has none.
Future<String> defaultDeviceName({required String fallback}) async {
  if (Platform.isAndroid) {
    final name = await const AndroidPlatform().deviceName();
    if (name != null && name.trim().isNotEmpty) return name.trim();
    return fallback;
  }
  return Platform.localHostname;
}

/// Picks the folder received files go in: `Downloads/Way2Go` where the app can save (not if
/// Way2Go itself was unzipped there), else the documents folder. Creates it.
Future<String> defaultSaveDir() async {
  final candidates = <String>[];
  if (Platform.isAndroid) {
    final public = await const AndroidPlatform().publicDownloadsDir();
    if (public != null) candidates.add(public);
    final external = await getExternalStorageDirectory();
    if (external != null) candidates.add(external.path);
  } else {
    final downloads = await getDownloadsDirectory();
    if (downloads != null) candidates.add(downloads.path);
  }
  candidates.add((await getApplicationDocumentsDirectory()).path);

  for (final base in candidates) {
    final dir = Directory('$base${Platform.pathSeparator}Way2Go');
    if (await canSaveIn(dir)) return dir.path;
  }
  return candidates.last;
}

/// The folder `way2go.exe` runs from on Windows, where the user unzipped it. Null elsewhere: no
/// app can save files where Android keeps its programs.
String? get _programDir =>
    Platform.isWindows ? File(Platform.resolvedExecutable).parent.path : null;

/// Whether Way2Go can use `dir` as the folder for received files: it can create files there, and
/// it is not [programDir], the folder Way2Go itself runs from. Creates it if needed.
///
/// Windows loads libraries from a program's own folder, so a received file there could run the
/// next time Way2Go starts. The core refuses such files too (`protected_dirs`); this keeps the
/// user from choosing a folder in which every transfer would fail.
Future<bool> canSaveIn(Directory dir, {String? programDir}) async {
  try {
    await dir.create(recursive: true);
    final program = programDir ?? _programDir;
    if (program != null &&
        await FileSystemEntity.identical(dir.path, program)) {
      return false;
    }
    final probe = File(
      '${dir.path}${Platform.pathSeparator}.way2go-write-test',
    );
    await probe.writeAsString('');
    await probe.delete();
    return true;
  } on FileSystemException {
    return false;
  }
}
