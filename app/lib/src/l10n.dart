/// The app's texts in English, Bahasa Melayu and Chinese, and which of them to show.
///
/// The texts are in `lib/l10n/*.arb`; how to change or add one is in `docs/translation.md`.
/// Widgets use `context.l10n`. Code without a [BuildContext], such as notifications while the
/// window is hidden, calls `stringsNow` (see `state/language.dart`) each time it needs a text, so
/// that a change of language counts from then on.
library;

import 'package:material_ui/material_ui.dart';

import '../l10n/app_localizations.dart';
import 'brand.dart';

export '../l10n/app_localizations.dart';

extension LocalizedContext on BuildContext {
  /// The texts in the language the app shows.
  AppLocalizations get l10n => AppLocalizations.of(this);
}

/// The language setting.
enum AppLanguage {
  /// Follow the phone or PC.
  system('system'),
  english('en', 'English'),
  malay('ms', 'Bahasa Melayu'),

  /// Mandarin, in simplified characters.
  chinese('zh', '简体中文');

  const AppLanguage(this.code, [this.ownName]);

  /// How it is saved, and for a language also its language code.
  final String code;

  /// The language's name in that language, so everyone can find their own. Null for [system],
  /// whose name is translated.
  final String? ownName;

  /// The one saved as `code`, or null if there is none.
  static AppLanguage? byCode(Object? code) =>
      values.where((l) => l.code == code).firstOrNull;
}

/// The locale to show, given the setting and the languages the user prefers, best first.
///
/// With [AppLanguage.system] that is the first of `preferred` that Way2Go speaks, else English.
/// Indonesian counts as another language: many everyday words differ (file is "berkas" there and
/// "fail" here), so Indonesian users get Malay only if they choose it or list it too.
///
/// Everyone who reads Chinese gets the simplified characters, also in Taiwan or Hong Kong: they are
/// closer to home there than English.
///
/// Keeps the user's country, because dates differ between countries that share a language.
Locale resolveLocale(AppLanguage language, List<Locale> preferred) {
  final spoken = {
    for (final l in AppLocalizations.supportedLocales) l.languageCode,
  };
  final code = language == AppLanguage.system
      ? preferred
            .map((l) => l.languageCode)
            .firstWhere(spoken.contains, orElse: () => 'en')
      : language.code;
  final country = [
    ...preferred.where((l) => l.languageCode == code),
    ...preferred,
  ].map((l) => l.countryCode).nonNulls.firstOrNull;
  return Locale.fromSubtags(
    languageCode: code,
    // So that Flutter's own texts and the letter shapes are simplified as well.
    scriptCode: code == 'zh' ? 'Hans' : null,
    countryCode: country,
  );
}

/// Shows the app in the locale [resolveLocale] chose, rather than one without its country.
Locale? keepLocale(List<Locale>? locales, Iterable<Locale> supported) =>
    locales?.firstOrNull;

/// The app around a page that shows when Way2Go cannot start, before there are any providers.
class EarlyApp extends StatelessWidget {
  const EarlyApp({required this.language, required this.home, super.key});

  /// The saved setting, or [AppLanguage.system] if that could not be read either.
  final AppLanguage language;

  final Widget home;

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'Way2Go',
    theme: way2goTheme(Brightness.light),
    darkTheme: way2goTheme(Brightness.dark),
    locale: resolveLocale(
      language,
      WidgetsBinding.instance.platformDispatcher.locales,
    ),
    localeListResolutionCallback: keepLocale,
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    home: home,
  );
}
