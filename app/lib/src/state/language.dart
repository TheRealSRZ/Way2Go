import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show ProviderListenable;

import '../l10n.dart';
import 'settings.dart';

/// The languages the user prefers according to the phone or PC, best first.
class SystemLocales extends Notifier<List<Locale>> with WidgetsBindingObserver {
  @override
  List<Locale> build() {
    final binding = WidgetsBinding.instance..addObserver(this);
    ref.onDispose(() => binding.removeObserver(this));
    return binding.platformDispatcher.locales;
  }

  @override
  void didChangeLocales(List<Locale>? locales) => state = locales ?? const [];
}

final systemLocalesProvider = NotifierProvider<SystemLocales, List<Locale>>(
  SystemLocales.new,
);

/// The locale the app shows, for widgets to watch.
final localeProvider = Provider<Locale>(
  (ref) => resolveLocale(
    ref.watch(settingsProvider.select((s) => s.language)),
    ref.watch(systemLocalesProvider),
  ),
);

/// `ref.read`, of any kind of ref.
typedef Reader = T Function<T>(ProviderListenable<T> provider);

/// The locale the app shows as of now.
///
/// Reads the setting itself rather than [localeProvider], which can lag behind within a
/// listener and, while the window is hidden and draws no frames, does not tell its listeners.
Locale localeNow(Reader read) =>
    resolveLocale(read(settingsProvider).language, read(systemLocalesProvider));

/// The app's texts for code without a `BuildContext`, such as notifications and the menu in
/// the notification area. Call it each time a text is needed: `stringsNow(ref.read)`.
AppLocalizations stringsNow(Reader read) =>
    lookupAppLocalizations(localeNow(read));

/// Calls `onChange` when the language the app shows changes, also while the window is hidden.
/// For `initState`: it stops when the widget goes.
void listenToLanguage(WidgetRef ref, VoidCallback onChange) {
  var last = localeNow(ref.read);
  void check() {
    final next = localeNow(ref.read);
    if (next == last) return;
    last = next;
    onChange();
  }

  ref
    ..listenManual(settingsProvider, (_, _) => check())
    ..listenManual(systemLocalesProvider, (_, _) => check());
}
