import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'rust/api/app.dart' as rust;
import 'rust/api/types.dart';

/// Longest text that can be sent, in bytes of UTF-8: `MAX_TEXT_BYTES` in the core, which has the
/// last word.
const maxTextBytes = 64 * 1024;

/// Whether `text` is longer than [maxTextBytes].
bool isTextTooLong(String text) =>
    // Every UTF-16 unit takes at least one byte, which spares encoding a huge text.
    text.length > maxTextBytes || utf8.encode(text).length > maxTextBytes;

/// What can be done with text from another device. Both only ever happen because the user pressed
/// a button for it. Tests override it.
abstract interface class TextTools {
  /// Puts `text` on the clipboard.
  Future<void> copy(String text);

  /// Opens a link in the browser. Returns whether one opened it.
  Future<bool> openLink(TextLink link);
}

final textToolsProvider = Provider<TextTools>(
  (ref) => const PlatformTextTools(),
);

/// [TextTools] of this platform. Android has its own way for both, in `TextTools.kt`.
class PlatformTextTools implements TextTools {
  const PlatformTextTools();

  static const _channel = MethodChannel('fyi.way2go.app/text');

  @override
  Future<void> copy(String text) async {
    if (Platform.isAndroid) {
      try {
        // Marked as sensitive, so that Android does not show it on screen: it may be a password.
        if (await _channel.invokeMethod<bool>('copy', text) ?? false) return;
      } on PlatformException {
        // Copied the usual way below.
      } on MissingPluginException {
        // As above.
      }
    }
    await Clipboard.setData(ClipboardData(text: text));
  }

  @override
  Future<bool> openLink(TextLink link) async {
    try {
      return Platform.isAndroid
          ? await _channel.invokeMethod<bool>('open', link.address) ?? false
          : await rust.openWebLink(address: link.address);
    } on Object {
      return false;
    }
  }
}
