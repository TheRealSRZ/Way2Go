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

  Future<T?> _call<T>(String method) async {
    if (!Platform.isAndroid) return null;
    try {
      return await _channel.invokeMethod<T>(method);
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    }
  }
}

/// The name other devices see for this one.
Future<String> defaultDeviceName() async {
  if (Platform.isAndroid) {
    final name = await const AndroidPlatform().deviceName();
    if (name != null && name.trim().isNotEmpty) return name.trim();
    return 'Android phone';
  }
  return Platform.localHostname;
}

/// Picks the folder received files go in: `Downloads/Way2Go` where the app can write, else
/// the app's own documents folder. Creates it.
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
    if (await isWritableDir(dir)) return dir.path;
  }
  return candidates.last;
}

/// Whether Way2Go can create files in `dir`, creating it if needed.
Future<bool> isWritableDir(Directory dir) async {
  try {
    await dir.create(recursive: true);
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
