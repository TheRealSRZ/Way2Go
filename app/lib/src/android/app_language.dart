import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../l10n.dart';
import '../platform.dart';
import '../state/language.dart';
import '../state/settings.dart';
import 'background_transfers.dart' show backgroundHostProvider;

/// Keeps the language setting in step with Android.
///
/// Android 13 and newer have a language for each app in their own settings. There the two are
/// one setting that can be changed in two places: Way2Go passes its choice on, and takes over
/// what the user chose there whenever it comes back to the front (and when it starts, see
/// `main`). On every version this also tells the native side which language to use for the
/// texts it shows by itself: the notification settings and the lock screen.
///
/// Does nothing where [backgroundHostProvider] is null.
class AndroidLanguage extends ConsumerStatefulWidget {
  const AndroidLanguage({required this.child, super.key});

  final Widget child;

  @override
  ConsumerState<AndroidLanguage> createState() => _AndroidLanguageState();
}

class _AndroidLanguageState extends ConsumerState<AndroidLanguage> {
  AndroidPlatform? _host;
  AppLifecycleListener? _lifecycle;
  (String, String)? _told;

  /// The latest call to Android. Calls wait for it, so that an answer is never older than the
  /// choice made last.
  Future<void> _last = Future.value();

  @override
  void initState() {
    super.initState();
    _host = ref.read(backgroundHostProvider);
    if (_host == null) return;
    _lifecycle = AppLifecycleListener(onResume: _takeOver);
    ref
      ..listenManual(settingsProvider, (_, _) => _tell())
      ..listenManual(systemLocalesProvider, (_, _) => _tell());
    _tell();
  }

  @override
  void dispose() {
    _lifecycle?.dispose();
    super.dispose();
  }

  void _tell() {
    final now = (
      ref.read(settingsProvider).language.code,
      localeNow(ref.read).languageCode,
    );
    if (now == _told) return;
    _told = now;
    final (choice, shown) = now;
    _last = _last.then((_) => _host!.setLanguage(choice: choice, shown: shown));
  }

  void _takeOver() {
    _last = _last.then((_) async {
      if (!mounted) return;
      final before = ref.read(settingsProvider).language;
      final language = AppLanguage.byCode(await _host!.language());
      if (language == null || language == before || !mounted) return;
      final settings = ref.read(settingsProvider);
      // The user was quicker, here.
      if (settings.language != before) return;
      try {
        await ref
            .read(settingsProvider.notifier)
            .apply((settings) => settings.copyWith(language: language));
      } on Object {
        // Could not be saved; Android remembers it.
      }
    });
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
