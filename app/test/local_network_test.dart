import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:way2go/src/android/local_network.dart';
import 'package:way2go/src/handoff.dart';
import 'package:way2go/src/l10n.dart';
import 'package:way2go/src/network_help.dart';
import 'package:way2go/src/screens/guide_pages.dart';
import 'package:way2go/src/screens/home_screen.dart';
import 'package:way2go/src/state/nearby.dart';
import 'package:way2go/src/state/settings.dart';

import 'fake_backend.dart';
import 'handoff_test.dart' show FakeHandoff;
import 'helpers.dart';
import 'layout_test.dart' show loadRealFonts, screen, scrollThrough;

/// Android with a permission the test hands out.
class FakeNetworkHost implements LocalNetworkHost {
  FakeNetworkHost({
    this.access = LocalNetworkAccess.missing,
    this.answers = const [],
  });

  LocalNetworkAccess access;

  /// What the user, or Android on its own, answers to each question.
  List<LocalNetworkAnswer> answers;
  int questions = 0;
  int settingsOpened = 0;

  @override
  Future<LocalNetworkAccess> check() async => access;

  @override
  Future<LocalNetworkAnswer> request() async {
    final answer = answers[questions++];
    if (answer == LocalNetworkAnswer.granted) {
      access = LocalNetworkAccess.granted;
    }
    return answer;
  }

  @override
  Future<void> openSettings() async => settingsOpened++;
}

final card = find.byKey(const Key('local-network-blocked'));

Future<FakeBackend> start(
  WidgetTester tester,
  FakeNetworkHost? host, {
  AppSettings settings = testSettings,
  FileHandoff? handoff,
}) async {
  final backend = await pumpApp(
    tester,
    settings: settings,
    handoff: handoff,
    overrides: [
      localNetworkHostProvider.overrideWithValue(host),
      guideOnAndroidProvider.overrideWithValue(true),
    ],
  );
  await settle(tester);
  return backend;
}

/// Leaves Way2Go for another app, such as the settings, and comes back.
Future<void> leaveAndReturn(
  WidgetTester tester, {
  void Function()? inBetween,
}) async {
  void go(List<AppLifecycleState> states) =>
      states.forEach(tester.binding.handleAppLifecycleStateChanged);
  go(const [
    AppLifecycleState.inactive,
    AppLifecycleState.hidden,
    AppLifecycleState.paused,
  ]);
  inBetween?.call();
  go(const [
    AppLifecycleState.hidden,
    AppLifecycleState.inactive,
    AppLifecycleState.resumed,
  ]);
  await settle(tester);
}

void main() {
  final newInstall = testSettings.copyWith(guideSeen: false);

  group('where there is no such permission', () {
    for (final (name, host) in [
      ('Windows', null),
      (
        'Android 16 and older',
        FakeNetworkHost(access: LocalNetworkAccess.notNeeded),
      ),
    ]) {
      testWidgets('$name asks and says nothing', (tester) async {
        await start(tester, host, settings: newInstall);
        await tester.tap(find.byKey(const Key('guide-next')));
        await settle(tester);
        expect(find.text(en.guideLocalNetwork), findsNothing);
        await tester.tap(find.text(en.guideSkip));
        await settle(tester);
        expect(card, findsNothing);
        expect(host?.questions ?? 0, 0);
      });
    }
  });

  group('after the first-start guide', () {
    testWidgets('asks once, and Way2Go starts looking when allowed', (
      tester,
    ) async {
      final host = FakeNetworkHost(answers: [LocalNetworkAnswer.granted]);
      final backend = await start(tester, host, settings: newInstall);
      expect(host.questions, 0, reason: 'the guide has not explained it yet');
      await tester.tap(find.byKey(const Key('guide-next')));
      await settle(tester);
      expect(find.text(en.guideLocalNetwork), findsOneWidget);
      expect(backend.refreshes, 0);
      await tester.tap(find.text(en.guideSkip));
      await settle(tester);
      expect(host.questions, 1);
      expect(card, findsNothing);
      expect(backend.refreshes, 1);
    });

    testWidgets('a no leaves the card, and nothing nags', (tester) async {
      final host = FakeNetworkHost(answers: [LocalNetworkAnswer.denied]);
      await start(tester, host, settings: newInstall);
      await tester.tap(find.text(en.guideSkip));
      await settle(tester);
      expect(card, findsOneWidget);
      await leaveAndReturn(tester);
      expect(host.questions, 1);
      expect(host.settingsOpened, 0);
    });

    testWidgets('files that put the guide away leave the card', (tester) async {
      final host = FakeNetworkHost();
      final handoff = FakeHandoff();
      await start(tester, host, settings: newInstall, handoff: handoff);
      handoff.emit(const HandoffReady(paths: ['/x/a.jpg'], shareId: 1));
      await settle(tester);
      expect(card, findsOneWidget);
      expect(host.questions, 0, reason: 'nobody has explained it yet');
    });

    testWidgets('opened again later it never asks', (tester) async {
      final host = FakeNetworkHost();
      await start(tester, host);
      await tapVisible(tester, find.text(en.howWay2GoWorks));
      await settle(tester);
      await tester.tap(find.text(en.guideSkip));
      await settle(tester);
      expect(host.questions, 0);
    });
  });

  group('the card', () {
    testWidgets('shows after an update without asking by itself', (
      tester,
    ) async {
      final host = FakeNetworkHost();
      await start(tester, host);
      expect(card, findsOneWidget);
      expect(find.text(en.localNetworkBlocked), findsOneWidget);
      expect(host.questions, 0);
    });

    testWidgets('asks again, then leads to the settings', (tester) async {
      final host = FakeNetworkHost(
        answers: [LocalNetworkAnswer.denied, LocalNetworkAnswer.refused],
      );
      final backend = await start(tester, host);
      await tester.tap(find.text(en.allowLocalNetwork));
      await settle(tester);
      await tester.tap(find.text(en.allowLocalNetwork));
      await settle(tester);
      expect(host.questions, 2);
      expect(host.settingsOpened, 0, reason: 'they have just said no');
      expect(find.text(en.localNetworkSettingsHelp), findsOneWidget);

      await tester.tap(find.text(en.openSettings));
      await settle(tester);
      expect(host.questions, 2);
      expect(host.settingsOpened, 1);

      // Nothing changed there: the card stays, and still leads to the settings.
      await leaveAndReturn(tester);
      expect(find.text(en.openSettings), findsOneWidget);
      expect(backend.refreshes, 1, reason: 'only what every return does');

      await leaveAndReturn(
        tester,
        inBetween: () => host.access = LocalNetworkAccess.granted,
      );
      expect(card, findsNothing);
      expect(backend.refreshes, 3, reason: 'one more, for the new permission');
    });

    testWidgets('opens the settings at once when Android shows no question', (
      tester,
    ) async {
      final host = FakeNetworkHost(answers: [LocalNetworkAnswer.notAsked]);
      await start(tester, host);
      await tester.tap(find.text(en.allowLocalNetwork));
      await settle(tester);
      expect(host.settingsOpened, 1);
    });

    testWidgets('comes back when the permission is taken away', (tester) async {
      final host = FakeNetworkHost(access: LocalNetworkAccess.granted);
      await start(tester, host);
      expect(card, findsNothing);
      await leaveAndReturn(
        tester,
        inBetween: () => host.access = LocalNetworkAccess.missing,
      );
      expect(card, findsOneWidget);
    });

    testWidgets('takes the place of guesses about the network', (tester) async {
      final host = FakeNetworkHost(answers: [LocalNetworkAnswer.granted]);
      await start(tester, host);
      await tester.pump(const Duration(seconds: 25));
      expect(find.byType(NetworkHintCard), findsNothing);
      await tester.tap(find.text(en.allowLocalNetwork));
      await settle(tester);
      expect(
        find.byType(NetworkHintCard),
        findsNothing,
        reason: 'the 20 seconds start again',
      );
      await tester.pump(const Duration(seconds: 25));
      expect(find.text(en.hintClientIsolation), findsOneWidget);
    });
  });

  group('while Android blocks the network', () {
    testWidgets('no scan runs, and one does once it is allowed', (
      tester,
    ) async {
      final host = FakeNetworkHost(answers: [LocalNetworkAnswer.granted]);
      final backend = await pumpApp(
        tester,
        autoScanDelay: const Duration(seconds: 4),
        overrides: [localNetworkHostProvider.overrideWithValue(host)],
      );
      await settle(tester);
      await tester.pump(const Duration(seconds: 5));
      await tester.tap(find.byTooltip(en.scanNetwork));
      await settle(tester);
      expect(backend.scans, 0);
      await tester.tap(find.text(en.allowLocalNetwork));
      await settle(tester);
      await tester.pump(const Duration(seconds: 5));
      expect(backend.scans, 1);
    });

    testWidgets('a typed address asks first', (tester) async {
      final host = FakeNetworkHost(
        answers: [LocalNetworkAnswer.denied, LocalNetworkAnswer.granted],
      );
      final backend = await start(tester, host);
      backend.lookups = {'192.168.1.30': phone()};
      final container = ProviderScope.containerOf(
        tester.element(find.byType(HomeScreen)),
      );
      final nearby = container.read(nearbyProvider.notifier);
      await expectLater(
        nearby.lookup('192.168.1.30'),
        throwsA(isA<LocalNetworkBlocked>()),
      );
      expect((await nearby.lookup('192.168.1.30')).name, 'Pixel');
      await settle(tester);

      host
        ..access = LocalNetworkAccess.missing
        ..answers = [...host.answers, LocalNetworkAnswer.denied];
      await tapVisible(tester, find.text(en.enterIpAddress));
      await settle(tester);
      await tester.enterText(find.byType(TextField), '192.168.1.30');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await settle(tester);
      expect(host.questions, 3);
      expect(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.text(en.localNetworkBlocked),
        ),
        findsOneWidget,
      );
    });
  });

  test('answers from Android are read safely', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const channel = MethodChannel('fyi.way2go.app/local_network');
    Object? reply;
    messenger.setMockMethodCallHandler(channel, (_) async => reply);
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    const host = LocalNetworkHost();
    for (final (text, access, answer) in [
      ('granted', LocalNetworkAccess.granted, LocalNetworkAnswer.granted),
      ('missing', LocalNetworkAccess.missing, LocalNetworkAnswer.denied),
      ('refused', LocalNetworkAccess.notNeeded, LocalNetworkAnswer.refused),
      ('notAsked', LocalNetworkAccess.notNeeded, LocalNetworkAnswer.notAsked),
      (null, LocalNetworkAccess.notNeeded, LocalNetworkAnswer.denied),
    ]) {
      reply = text;
      expect(await host.check(), access);
      expect(await host.request(), answer);
    }
  });

  group('fits', () {
    setUpAll(loadRealFonts);
    for (final language in [AppLanguage.malay, AppLanguage.chinese]) {
      for (final (size, scale) in const [
        (Size(360, 780), 1.3),
        (Size(360, 780), 2.0),
        (Size(1280, 720), 1.3),
      ]) {
        testWidgets('${language.name} at ${size.width.round()} x$scale', (
          tester,
        ) async {
          screen(tester, size, scale);
          final host = FakeNetworkHost(answers: [LocalNetworkAnswer.refused]);
          final l10n = lookupAppLocalizations(Locale(language.code));
          await start(
            tester,
            host,
            settings: newInstall.copyWith(language: language),
          );
          await tester.tap(find.byKey(const Key('guide-next')));
          await settle(tester);
          await scrollThrough(tester);
          expect(find.text(l10n.guideLocalNetwork), findsOneWidget);
          await tester.tap(find.text(l10n.guideSkip));
          await settle(tester);
          expect(find.text(l10n.localNetworkSettingsHelp), findsOneWidget);
          await scrollThrough(tester);
        });
      }
    }
  });
}
