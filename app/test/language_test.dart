import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:way2go/main.dart';
import 'package:way2go/src/android/background_transfers.dart';
import 'package:way2go/src/format.dart';
import 'package:way2go/src/json_store.dart';
import 'package:way2go/src/l10n.dart';
import 'package:way2go/src/notices.dart';
import 'package:way2go/src/screens/history_screen.dart';
import 'package:way2go/src/state/history.dart';
import 'package:way2go/src/state/incoming.dart';
import 'package:way2go/src/state/language.dart';
import 'package:way2go/src/state/outgoing.dart';
import 'package:way2go/src/state/settings.dart';

import 'background_transfers_test.dart'
    show FakeHost, incoming, offerEvent, outgoing;
import 'desktop_test.dart' show FakeShell, windowIs;
import 'helpers.dart';

/// The texts of one language: the entries of its ARB file without the notes.
Map<String, String> texts(String code) => {
  for (final MapEntry(:key, :value) in (jsonDecode(
    File('lib/l10n/app_$code.arb').readAsStringSync(),
  ) as Map).cast<String, Object?>().entries)
    if (!key.startsWith('@')) key: value! as String,
};

/// The placeholders of a text, plural ones included.
Set<String> placeholders(String text) => {
  for (final m in RegExp(r'\{(\w+)[,}]').allMatches(text)) m[1]!,
};

/// Sentences that name a button or another text on screen, and which.
const quoted = {
  'guideCodesSame': ['codesMatchSend'],
  'guideCodesDiffer': ['cancelTransfer'],
  'guideSkipCode': ['codesMatchTrust'],
  'guideNotFoundAndroid': ['pairWithQrCode', 'enterIpAddress'],
  'guideNotFoundPc': ['pairWithQrCode', 'enterIpAddress'],
  'guideReceive': ['accept', 'decline'],
  'guideOpenAgain': ['settings'],
  'noTrustedDevicesBody': ['codesMatchTrust'],
  'repairBody': ['codesMatchTrust'],
  'trustedExplained': ['trusted'],
  'receivingOffNoCode': ['receiveFiles', 'settings'],
  'showCodeHelp': ['scanACode'],
  'ownAddressError': ['pairWithQrCode'],
  'enterAddressHelp': ['pairWithQrCode'],
  'checkNowHelp': ['checkNow'],
  'pinLostBody': ['settings'],
  'hiddenOnlyTrusted': ['onlyTrusted', 'settings'],
  'historyOffBody': ['settings'],
  'internetOff': ['checkNow', 'settings'],
  'keepRunningBody': ['settings'],
};

void main() {
  final enTexts = texts('en');
  final translated = {
    for (final code in ['ms', 'zh']) code: texts(code),
  };

  group('the texts', () {
    test('are the same set in every language', () {
      for (final MapEntry(key: code, value: all) in translated.entries) {
        expect(all.keys.toSet(), enTexts.keys.toSet(), reason: code);
      }
    });

    test('have the same placeholders in every language', () {
      for (final MapEntry(key: code, value: all) in translated.entries) {
        for (final key in enTexts.keys) {
          expect(
            placeholders(all[key]!),
            placeholders(enTexts[key]!),
            reason: '$code $key',
          );
        }
      }
    });

    test('are all used', () {
      final code = [
        for (final f in Directory('lib').listSync(recursive: true))
          if (f is File &&
              f.path.endsWith('.dart') &&
              !f.path.contains(RegExp(r'[/\\]l10n[/\\]')))
            f.readAsStringSync(),
      ].join('\n');
      final used = {
        for (final m in RegExp(r'\.\s*(\w+)').allMatches(code)) m[1]!,
      };
      expect(enTexts.keys.where((k) => !used.contains(k)), isEmpty);
    });

    test('name buttons by the words that are on them', () {
      for (final all in [enTexts, ...translated.values]) {
        quoted.forEach((sentence, names) {
          for (final name in names) {
            expect(all[sentence], contains(all[name]), reason: sentence);
          }
        });
      }
    });

    test('have no long dashes or stray spaces', () {
      for (final text in [
        ...enTexts.values,
        for (final all in translated.values) ...all.values,
      ]) {
        expect(text, isNot(contains('\u2014')));
        expect(text, text.trim());
        expect(text, isNot(contains('  ')));
      }
    });

    // Simple on purpose: it only knows the usual places for a text. Names that are the same in
    // every language are fine.
    test('are not written into the widgets', () {
      final literal = RegExp(
        r'''(?:\bText\(|\b(?:tooltip|labelText|helperText|hintText|semanticLabel|semanticsLabel|label|title|message):)\s*(?:const\s+)?(?:Text\(\s*)?(['"])((?:(?!\1).)*)\1''',
      );
      final found = [
        for (final f in [
          File('lib/main.dart'),
          ...Directory('lib/src').listSync(recursive: true).whereType<File>(),
        ])
          if (f.path.endsWith('.dart') &&
              !f.path.contains(RegExp(r'[/\\]rust[/\\]')))
            for (final m in literal.allMatches(f.readAsStringSync()))
              // Without the app's own name and what is filled in, is a word left?
              if (m[2]!
                  .replaceAll(RegExp(r'\$\{[^}]*\}?|\$\w+|way2go://\S*'), '')
                  .replaceAll('Way2Go', '')
                  .contains(RegExp('[A-Za-z]{2}')))
                '${f.path}: ${m[2]}',
      ];
      expect(found, isEmpty);
    });
  });

  group('the language to show', () {
    Locale system(List<Locale> preferred) =>
        resolveLocale(AppLanguage.system, preferred);

    test('follows the system, and is English for other languages', () {
      expect(system(const [Locale('ms', 'MY')]), const Locale('ms', 'MY'));
      expect(system(const [Locale('en', 'MY')]), const Locale('en', 'MY'));
      expect(system(const [Locale('de', 'DE')]).languageCode, 'en');
      expect(system(const []), const Locale('en'));
    });

    test('is the first one the user lists that Way2Go speaks', () {
      const list = [Locale('ta', 'MY'), Locale('ms', 'MY'), Locale('en')];
      expect(system(list).languageCode, 'ms');
    });

    test('is Chinese in simplified characters for everyone who reads it', () {
      Locale simplified(String country) => Locale.fromSubtags(
        languageCode: 'zh',
        scriptCode: 'Hans',
        countryCode: country,
      );
      expect(system(const [Locale('zh', 'MY')]), simplified('MY'));
      expect(
        system(const [
          Locale.fromSubtags(
            languageCode: 'zh',
            scriptCode: 'Hant',
            countryCode: 'TW',
          ),
        ]),
        simplified('TW'),
      );
      expect(
        resolveLocale(AppLanguage.chinese, const [Locale('en', 'SG')]),
        simplified('SG'),
      );
    });

    test('is English on an Indonesian system unless Malay is chosen', () {
      const list = [Locale('id', 'ID')];
      expect(system(list).languageCode, 'en');
      expect(resolveLocale(AppLanguage.malay, list).languageCode, 'ms');
    });

    test('is the chosen one whatever the system says', () {
      expect(
        resolveLocale(AppLanguage.english, const [Locale('ms', 'MY')]),
        const Locale('en', 'MY'),
      );
    });

    test('is saved, and nonsense falls back to the system', () {
      final malay = testSettings.copyWith(language: AppLanguage.malay);
      expect(malay.toJson(), containsPair('language', 'ms'));
      expect(AppSettings.fromJson(malay.toJson(), testSettings), malay);
      for (final bad in ['klingon', 3, null]) {
        expect(
          AppSettings.fromJson({'language': bad}, testSettings).language,
          AppLanguage.system,
        );
      }
    });
  });

  group('choosing a language', () {
    Future<void> choose(WidgetTester tester, String from, String to) async {
      await tester.tap(find.byTooltip(from));
      await settle(tester);
      await tapVisible(tester, find.byKey(const Key('language')));
      await settle(tester);
      await tester.tap(find.text(to).last);
      await settle(tester);
    }

    testWidgets('changes the screens at once and is saved', (tester) async {
      final store = MemoryJsonStore();
      await pumpApp(tester, settingsStore: store);
      await choose(tester, 'Settings', 'Bahasa Melayu');
      expect(find.text('Tetapan'), findsOneWidget);
      expect((await store.read())! as Map, containsPair('language', 'ms'));
      // Flutter's own texts too.
      expect(find.byTooltip('Kembali'), findsOneWidget);
      await tester.tap(find.byTooltip('Kembali'));
      await settle(tester);
      expect(find.text('Hantar kepada'), findsOneWidget);

      await choose(tester, 'Tetapan', 'English');
      expect(find.text('Settings'), findsOneWidget);
      expect((await store.read())! as Map, containsPair('language', 'en'));
    });

    testWidgets('changes the notification area and later notifications', (
      tester,
    ) async {
      final shell = FakeShell();
      final backend = await pumpApp(tester, shell: shell);
      expect(shell.labels.open, en.trayOpen);
      await choose(tester, 'Settings', 'Bahasa Melayu');
      expect(shell.labels.open, ms.trayOpen);
      expect(shell.labels.quit, ms.trayQuit);

      windowIs(tester, visible: false);
      backend.emit(offerEvent());
      await tester.idle();
      expect(shell.notices.single.title, ms.wantsToSendFiles('Pixel'));
      windowIs(tester, visible: true);
      await settle(tester);
    });

    testWidgets('counts while the window is hidden and draws nothing', (
      tester,
    ) async {
      final shell = FakeShell();
      final backend = await pumpApp(tester, shell: shell);
      final container = ProviderScope.containerOf(
        tester.element(find.byType(Way2GoApp)),
      );
      // Read once, so that it has something old to remember.
      expect(container.read(localeProvider).languageCode, 'en');
      windowIs(tester, visible: false);
      tester.platformDispatcher.localesTestValue = const [Locale('ms', 'MY')];
      addTearDown(tester.platformDispatcher.clearLocalesTestValue);
      await tester.idle();
      expect(shell.labels.open, ms.trayOpen);
      backend.emit(offerEvent());
      await tester.idle();
      expect(shell.notices.single.title, ms.wantsToSendFiles('Pixel'));
      windowIs(tester, visible: true);
      await settle(tester);
      expect(find.text('Terima'), findsOneWidget);
    });

    testWidgets('keeps the names of the choices readable for everyone', (
      tester,
    ) async {
      await pumpApp(
        tester,
        settings: testSettings.copyWith(language: AppLanguage.malay),
      );
      await tester.tap(find.byTooltip('Tetapan'));
      await settle(tester);
      await tapVisible(tester, find.byKey(const Key('language')));
      await settle(tester);
      expect(find.text('Lalai sistem'), findsOneWidget);
      expect(find.text('English'), findsOneWidget);
    });
  });

  group('on Android', () {
    Future<FakeHost> open(WidgetTester tester, String? android) async {
      final host = FakeHost()..androidLanguage = android;
      await pumpApp(
        tester,
        overrides: [backgroundHostProvider.overrideWithValue(host)],
      );
      await settle(tester);
      return host;
    }

    Future<void> comeBack(WidgetTester tester) async {
      windowIs(tester, visible: false);
      windowIs(tester, visible: true);
      await settle(tester);
    }

    testWidgets('the choice is passed on, with the language shown', (
      tester,
    ) async {
      final host = await open(tester, 'system');
      expect(host.languages, [(choice: 'system', shown: 'en')]);
      await tester.tap(find.byTooltip('Settings'));
      await settle(tester);
      await tapVisible(tester, find.byKey(const Key('language')));
      await settle(tester);
      await tester.tap(find.text('Bahasa Melayu'));
      await settle(tester);
      expect(host.languages.last, (choice: 'ms', shown: 'ms'));
    });

    testWidgets("a choice in Android's settings counts on return", (
      tester,
    ) async {
      final host = await open(tester, 'system');
      host.androidLanguage = 'ms';
      await comeBack(tester);
      expect(find.text('Hantar kepada'), findsOneWidget);
    });

    testWidgets('before version 13 only the choice in the app counts', (
      tester,
    ) async {
      final host = await open(tester, null);
      await comeBack(tester);
      expect(find.text('Send to'), findsOneWidget);
      expect(host.languages, [(choice: 'system', shown: 'en')]);
    });
  });

  testWidgets('a start that fails is explained in Malay', (tester) async {
    await tester.pumpWidget(
      const StartupErrorApp(language: AppLanguage.malay, error: 'x'),
    );
    await tester.pump();
    expect(find.text(ms.startupError), findsOneWidget);
  });

  testWidgets('the licence page and the text menu are Malay', (tester) async {
    late MaterialLocalizations material;
    await tester.pumpWidget(
      EarlyApp(
        language: AppLanguage.malay,
        home: Builder(
          builder: (context) {
            material = MaterialLocalizations.of(context);
            return const SizedBox();
          },
        ),
      ),
    );
    await tester.pump();
    expect(material.licensesPageTitle, 'Lesen');
    expect(material.pasteButtonLabel, 'Tampal');
    expect(material.selectAllButtonLabel, 'Pilih semua');
  });

  testWidgets("Flutter's own texts are in simplified Chinese", (tester) async {
    late BuildContext context;
    await tester.pumpWidget(
      EarlyApp(
        language: AppLanguage.chinese,
        home: Builder(
          builder: (c) {
            context = c;
            return const SizedBox();
          },
        ),
      ),
    );
    await tester.pump();
    expect(MaterialLocalizations.of(context).pasteButtonLabel, '粘贴');
    expect(Localizations.localeOf(context).scriptCode, 'Hans');
    final time = DateTime(2025, 12, 3, 18, 40);
    expect(formatWhen(context, time), '2025年12月3日 下午6:40');
  });

  test('a choice of Chinese is saved', () {
    final chinese = testSettings.copyWith(language: AppLanguage.chinese);
    expect(chinese.toJson(), containsPair('language', 'zh'));
    expect(AppSettings.fromJson(chinese.toJson(), testSettings), chinese);
  });

  group('in Malay', () {
    test('sizes and durations', () {
      expect(formatBytes(ms, 1536 * 1024), '1.5 MB');
      expect(formatDuration(ms, const Duration(seconds: 8)), '8 saat');
      expect(ms.fileCount(1), '1 fail');
      expect(ms.fileCount(12), '12 fail');
      expect(ms.trustedCount(0), 'Belum ada');
    });

    // Windows cuts the title of a notification off at 63 characters.
    test('notification titles fit with the longest name', () {
      final name = 'x' * 100;
      final titles = [
        for (final l10n in [ms, zh]) ...[
          for (final incomingStatus in IncomingStatus.values)
            describeTransfers(
              l10n,
              incoming(status: incomingStatus, sender: name),
              null,
            )?.title,
          for (final status in SendStatus.values)
            describeTransfers(l10n, null, outgoing(status))?.title,
          l10n.wantsToSendFiles(noticeName(l10n, name)),
          l10n.compareCodeWith(noticeName(l10n, name)),
        ],
      ];
      for (final title in titles.nonNulls) {
        expect(title.length, lessThan(64), reason: title);
      }
    });

    test('a history entry of version 0.2 is shown in the new language', () {
      final entry = HistoryEntry.fromJson({
        't': '2026-01-02T03:04:05Z',
        'dir': 'sent',
        'peer': 'Pixel',
        'files': 4,
        'bytes': 10,
        'outcome': 'completed',
        'label': 'Trip and 3 more',
      });
      expect(entry?.items.text(ms), 'Trip dan 3 lagi');
      expect(entry?.items.text(en), 'Trip and 3 more');
    });
  });
}
