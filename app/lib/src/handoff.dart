import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'text_tools.dart';

/// Files or text that reach Way2Go from outside: shared by another Android app, or dropped on the
/// Windows window (files only). The user still has to pick a device before anything is sent.
sealed class HandoffEvent {
  const HandoffEvent();
}

/// Files are being dragged over the window, or no longer are.
class HandoffDragging extends HandoffEvent {
  const HandoffDragging({required this.over});

  final bool over;
}

/// Android is copying shared files, which can take a while.
class HandoffPreparing extends HandoffEvent {
  const HandoffPreparing({required this.shareId, required this.count});

  final int shareId;
  final int count;
}

/// The files or the text can be sent.
class HandoffReady extends HandoffEvent {
  const HandoffReady({
    this.paths = const [],
    this.text,
    this.shareId,
    this.skipped = 0,
  });

  final List<String> paths;

  /// Shared text or a link, if there are no files.
  final String? text;

  /// Which Android share they came from. Its copies must be discarded after use.
  final int? shareId;

  /// Shared items that could not be read.
  final int skipped;
}

/// Why shared files could not be taken over.
enum HandoffProblem {
  /// The share held nothing Way2Go can send.
  noFiles,

  /// The shared text is longer than Way2Go sends.
  textTooLong,

  /// The other app did not let Way2Go read them.
  unreadable,

  /// The phone has no room for a copy.
  noSpace,
}

/// The share did not work out.
class HandoffFailed extends HandoffEvent {
  const HandoffFailed(this.problem);

  final HandoffProblem problem;
}

/// The platform side of [HandoffEvent]s.
abstract interface class FileHandoff {
  /// Starts reporting to `onEvent`, beginning with a share that started the app.
  Future<void> listen(void Function(HandoffEvent) onEvent);

  /// Deletes the copies made for an Android share.
  Future<void> discard(int shareId);
}

/// The handoff of this platform, or null where there is none. Tests override it.
final fileHandoffProvider = Provider<FileHandoff?>((ref) {
  if (Platform.isAndroid) return AndroidShares();
  if (Platform.isWindows) return WindowsDrops();
  return null;
});

/// Shares from other Android apps (see `ShareReceiver.kt`).
class AndroidShares implements FileHandoff {
  static const _channel = MethodChannel('fyi.way2go.app/share');

  @override
  Future<void> listen(void Function(HandoffEvent) onEvent) async {
    var heard = false;
    _channel.setMethodCallHandler((call) async {
      heard = true;
      final event = call.method == 'share' ? parseShare(call.arguments) : null;
      if (event != null) onEvent(event);
    });
    try {
      final current = parseShare(
        await _channel.invokeMethod<Object?>('current'),
      );
      // Anything heard meanwhile is newer.
      if (current != null && !heard) onEvent(current);
    } on PlatformException {
      // Shares that arrive later are still reported.
    } on MissingPluginException {
      // As above.
    }
  }

  @override
  Future<void> discard(int shareId) async {
    try {
      await _channel.invokeMethod<void>('discard', {'id': shareId});
    } on PlatformException {
      // The next start deletes them.
    } on MissingPluginException {
      // As above.
    }
  }
}

/// Reads a message from `ShareReceiver.kt`, or returns null if it makes no sense.
HandoffEvent? parseShare(Object? message) {
  if (message is! Map) return null;
  final id = message['id'];
  if (id is! int) return null;
  switch (message['status']) {
    case 'preparing':
      final count = message['count'];
      return HandoffPreparing(shareId: id, count: count is int ? count : 1);
    case 'ready':
      final paths = message['paths'];
      final skipped = message['skipped'];
      final text = message['text'];
      if (text is String) {
        return isTextTooLong(text)
            ? const HandoffFailed(HandoffProblem.textTooLong)
            : HandoffReady(text: text, shareId: id);
      }
      if (paths is! List || paths.isEmpty) return null;
      return HandoffReady(
        paths: paths.whereType<String>().toList(),
        shareId: id,
        skipped: skipped is int ? skipped : 0,
      );
    case 'failed':
      return HandoffFailed(switch (message['reason']) {
        'noFiles' => HandoffProblem.noFiles,
        'textTooLong' => HandoffProblem.textTooLong,
        'noSpace' => HandoffProblem.noSpace,
        _ => HandoffProblem.unreadable,
      });
  }
  return null;
}

/// Files dropped on the Windows window (see `drop_target.cpp`).
class WindowsDrops implements FileHandoff {
  static const _channel = MethodChannel('fyi.way2go.app/drop');

  @override
  Future<void> listen(void Function(HandoffEvent) onEvent) async {
    _channel.setMethodCallHandler((call) async {
      final arguments = call.arguments;
      switch (call.method) {
        case 'dragging' when arguments is bool:
          onEvent(HandoffDragging(over: arguments));
        case 'dropped' when arguments is List && arguments.isNotEmpty:
          onEvent(HandoffReady(paths: arguments.whereType<String>().toList()));
      }
    });
  }

  /// Dropped files are sent from where they are, so there is nothing to delete.
  @override
  Future<void> discard(int shareId) async {}
}
