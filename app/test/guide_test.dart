import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:way2go/src/handoff.dart';
import 'package:way2go/src/identity_store.dart';
import 'package:way2go/src/json_store.dart';
import 'package:way2go/src/l10n.dart';
import 'package:way2go/src/network_help.dart';
import 'package:way2go/src/rust/api/network.dart'
    show WindowsFirewall, WindowsSettingsPage;
import 'package:way2go/src/rust/api/types.dart';
import 'package:way2go/src/screens/guide_pages.dart';
import 'package:way2go/src/screens/guide_screen.dart';
import 'package:way2go/src/secure_store.dart';
import 'package:way2go/src/state/settings.dart';

import 'fake_backend.dart';
import 'handoff_test.dart' show FakeHandoff;
import 'helpers.dart';

final newInstall = testSettings.copyWith(guideSeen: false);

class BrokenStore implements JsonStore {
  @override
  bool get damaged => false;

  @override
  Future<Object?> read() async => null;

  @override
  Future<void> write(Object? value) async => throw Exception('read-only');
}

final guide = find.byType(GuideScreen);
final next = find.byKey(const Key('guide-next'));

/// Starts the app and lets the guide open, if it wants to.
Future<FakeBackend> start(
  WidgetTester tester, {
  AppSettings? settings,
  JsonStore? store,
  FileHandoff? handoff,
  bool android = true,
  NetworkStatus? network,
  void Function(WindowsSettingsPage)? onOpenSettings,
}) async {
  final backend = await pumpApp(
    tester,
    settings: settings ?? newInstall,
    settingsStore: store,
    handoff: handoff,
    overrides: [
      guideOnAndroidProvider.overrideWithValue(android),
      networkStatusReaderProvider.overrideWithValue(() async => network),
      windowsSettingsOpenerProvider.overrideWithValue((page) async {
        onOpenSettings?.call(page);
        return true;
      }),
    ],
  );
  await settle(tester);
  return backend;
}

Future<void> offer(WidgetTester tester, FakeBackend backend) async {
  backend.emit(
    NodeEvent.incomingOffer(
      session: 's1',
      fingerprint: phoneFingerprint,
      senderName: 'Pixel',
      senderKind: DeviceKind.phone,
      verificationCode: 'QWER5678TYUI',
      files: [file('1', 'a.jpg', 1024)],
      totalSize: BigInt.from(1024),
      enoughSpace: true,
      ampleSpace: true,
    ),
  );
  await settle(tester);
}

Future<void> tapNext(WidgetTester tester) async {
  await tester.tap(next);
  await settle(tester);
}

Future<void> press(WidgetTester tester, LogicalKeyboardKey key) async {
  await tester.sendKeyEvent(key);
  await settle(tester);
}

Finder page(int number) => find.bySemanticsLabel('Page $number of 5');

void main() {
  group('who gets the guide', () {
    const defaults = AppSettings(deviceName: 'PC', saveDir: 'x');
    final pins = ReceivePinStore(MemorySecretStore());

    test('a new install does, until it is done with', () async {
      final store = MemoryJsonStore();
      final (first, _) = await loadSettings(
        store,
        pins,
        defaults.copyWith(guideSeen: false),
      );
      expect(first.guideSeen, isFalse);
      // Closed before the guide was done: the identity exists now, but it is still new. The
      // name and folder are not pinned down by this.
      expect(store.value, {'v': 2, 'guideSeen': false});
      final (second, _) = await loadSettings(store, pins, defaults);
      expect(second.guideSeen, isFalse);
      expect(second.deviceName, 'PC');
    });

    test('an update from 0.2 does not', () async {
      final saved = defaults.toJson()..remove('guideSeen');
      final (withSettings, _) = await loadSettings(
        MemoryJsonStore(saved),
        pins,
        defaults.copyWith(guideSeen: false),
      );
      expect(withSettings.guideSeen, isTrue);

      // Never changed a setting, so there is only the identity to go by.
      final store = MemoryJsonStore();
      final (without, _) = await loadSettings(store, pins, defaults);
      expect(without.guideSeen, isTrue);
      expect(store.value, isNull);
    });

    test('an identity is new only when it was made in this run', () async {
      IdentityStore identities(SecretStore secrets, JsonStore record) =>
          IdentityStore(
            secrets: secrets,
            record: record,
            fingerprintOf: (_) async => 'ab' * 32,
            create: () async => StoredIdentity(
              secret: base64Decode('AAAA'),
              fingerprint: 'ab' * 32,
            ),
          );
      final secrets = MemorySecretStore();
      final record = MemoryJsonStore();
      expect((await identities(secrets, record).load()).isNew, isTrue);
      expect((await identities(secrets, record).load()).isNew, isFalse);
      // From before the record existed.
      expect(
        (await identities(secrets, MemoryJsonStore()).load()).isNew,
        isFalse,
      );
    });
  });

  group('on a new install', () {
    testWidgets('opens once and can be skipped', (tester) async {
      final store = MemoryJsonStore({'v': 2, 'guideSeen': false});
      await start(tester, store: store);
      expect(guide, findsOneWidget);
      expect(find.text('Send files between your devices'), findsOneWidget);

      await tester.tap(find.text('Skip'));
      await settle(tester);
      expect(guide, findsNothing);
      expect(store.value, {'v': 2, 'guideSeen': true});

      // Coming back to the home screen does not bring it back.
      await tester.tap(find.byTooltip('Settings'));
      await settle(tester);
      await tester.pageBack();
      await settle(tester);
      expect(guide, findsNothing);
    });

    testWidgets('has Skip on every page and ends with a clear button', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      final store = MemoryJsonStore(newInstall.toJson());
      await start(tester, store: store);
      expect(find.text('Back'), findsNothing);
      for (var i = 1; i < 5; i++) {
        expect(page(i), findsOneWidget);
        expect(find.text('Skip'), findsOneWidget);
        await tapNext(tester);
      }
      expect(page(5), findsOneWidget);
      expect(find.text('Skip'), findsOneWidget);
      await tester.tap(find.text('Back'));
      await settle(tester);
      expect(page(4), findsOneWidget);
      await tapNext(tester);

      await tester.tap(find.text('Start using Way2Go'));
      await settle(tester);
      expect(guide, findsNothing);
      expect(store.value, testSettings.toJson());
      semantics.dispose();
    });

    testWidgets('can be swiped, and Android back goes back a page first', (
      tester,
    ) async {
      final store = MemoryJsonStore();
      await start(tester, store: store);
      await tester.fling(find.byType(PageView), const Offset(-300, 0), 1000);
      await settle(tester);
      expect(find.text('Connect your devices'), findsOneWidget);

      await tester.binding.handlePopRoute();
      await settle(tester);
      expect(find.text('Send files between your devices'), findsOneWidget);
      expect(store.value, isNull);
      await tester.binding.handlePopRoute();
      await settle(tester);
      expect(guide, findsNothing);
      expect((store.value! as Map)['guideSeen'], isTrue);
    });

    testWidgets('works with the keyboard alone', (tester) async {
      final store = MemoryJsonStore();
      await start(tester, store: store, android: false);
      await press(tester, LogicalKeyboardKey.arrowRight);
      expect(find.text('Connect your devices'), findsOneWidget);
      await press(tester, LogicalKeyboardKey.enter);
      expect(find.text('Check the code the first time'), findsOneWidget);
      await press(tester, LogicalKeyboardKey.arrowLeft);
      expect(find.text('Connect your devices'), findsOneWidget);
      await press(tester, LogicalKeyboardKey.arrowLeft);
      await press(tester, LogicalKeyboardKey.arrowLeft);
      expect(find.text('Send files between your devices'), findsOneWidget);
      for (var i = 0; i < 4; i++) {
        await press(tester, LogicalKeyboardKey.enter);
      }
      // The last page is not left by accident with an arrow.
      await press(tester, LogicalKeyboardKey.arrowRight);
      expect(find.text('Send your first files'), findsOneWidget);
      await press(tester, LogicalKeyboardKey.enter);
      expect(guide, findsNothing);
      expect((store.value! as Map)['guideSeen'], isTrue);
    });

    testWidgets('Esc skips it', (tester) async {
      final store = MemoryJsonStore();
      await start(tester, store: store);
      await press(tester, LogicalKeyboardKey.escape);
      expect(guide, findsNothing);
      expect((store.value! as Map)['guideSeen'], isTrue);
    });

    testWidgets('stays closed when settings cannot be saved', (tester) async {
      await start(tester, store: BrokenStore());
      await tester.tap(find.text('Skip'));
      await settle(tester);
      expect(guide, findsNothing);
      await tester.tap(find.byTooltip('Settings'));
      await settle(tester);
      await tester.pageBack();
      await settle(tester);
      expect(guide, findsNothing);
    });

    testWidgets('changes page at once without animations', (tester) async {
      tester.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(disableAnimations: true);
      addTearDown(
        tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
      );
      await start(tester);
      await tester.tap(next);
      await tester.pump();
      expect(find.text('Connect your devices'), findsOneWidget);
      expect(find.text('Send files between your devices'), findsNothing);
    });
  });

  testWidgets('an update opens straight at the home screen', (tester) async {
    await start(tester, settings: testSettings);
    expect(guide, findsNothing);
    expect(find.text('No devices found yet'), findsOneWidget);
  });

  testWidgets('can be opened again from the settings and the empty list', (
    tester,
  ) async {
    await start(tester, settings: testSettings);
    await tapVisible(tester, find.text('How Way2Go works'));
    await settle(tester);
    expect(guide, findsOneWidget);
    await press(tester, LogicalKeyboardKey.escape);
    expect(guide, findsNothing);

    await tester.tap(find.byTooltip('Settings'));
    await settle(tester);
    await tapVisible(tester, find.text('How Way2Go works'));
    await settle(tester);
    for (var i = 1; i < 5; i++) {
      await tapNext(tester);
    }
    await tester.tap(find.text('Done'));
    await settle(tester);
    expect(guide, findsNothing);
    expect(find.text('Settings'), findsOneWidget);
  });

  group('says what applies', () {
    testWidgets('on Android', (tester) async {
      await start(tester, network: const NetworkStatus(interfaces: [wifi]));
      await tapNext(tester);
      expect(
        find.textContaining('scan the code on the other device'),
        findsOneWidget,
      );
      await tapNext(tester);
      expect(find.textContaining('"Codes match, send"'), findsOneWidget);
      await tapNext(tester);
      expect(find.text('Two optional permissions'), findsOneWidget);
      expect(find.textContaining('Firewall'), findsNothing);
      await tapNext(tester);
      expect(
        find.textContaining('share files, text or a link to Way2Go'),
        findsOneWidget,
      );
      expect(find.textContaining('drag files'), findsNothing);
    });

    Future<void> toFirewallPage(
      WidgetTester tester,
      WindowsFirewall? firewall, {
      void Function(WindowsSettingsPage)? onOpenSettings,
    }) async {
      await start(
        tester,
        android: false,
        network: firewall == null
            ? null
            : NetworkStatus(interfaces: [wifi], windowsFirewall: firewall),
        onOpenSettings: onOpenSettings,
      );
      for (var i = 0; i < 3; i++) {
        await tapNext(tester);
      }
      expect(find.text('Let this PC receive files'), findsOneWidget);
    }

    testWidgets('on Windows', (tester) async {
      await toFirewallPage(tester, null);
      expect(find.textContaining('camera'), findsNothing);
      expect(find.textContaining('new networks as Public'), findsOneWidget);
      expect(find.textContaining('Right now'), findsNothing);
      expect(find.byType(NetworkHintCard), findsNothing);
      await tapNext(tester);
      expect(find.textContaining('drag files onto'), findsOneWidget);
      expect(find.textContaining('share files'), findsNothing);
    });

    testWidgets('on Windows with the firewall open', (tester) async {
      await toFirewallPage(tester, WindowsFirewall.allows);
      expect(find.textContaining('Right now'), findsOneWidget);
      expect(find.byType(NetworkHintCard), findsNothing);
    });

    testWidgets('on Windows with the firewall in the way', (tester) async {
      final opened = <WindowsSettingsPage>[];
      await toFirewallPage(
        tester,
        WindowsFirewall.blocksOnPublic,
        onOpenSettings: opened.add,
      );
      final hint = find.descendant(
        of: guide,
        matching: find.text(networkHintText(en, NetworkHint.firewallPublic)),
      );
      expect(hint, findsOneWidget);
      expect(find.textContaining('new networks as Public'), findsNothing);
      final button = find.text('Open Windows Security');
      await tester.ensureVisible(button);
      await tester.tap(button);
      await settle(tester);
      expect(opened, [WindowsSettingsPage.windowsSecurity]);
    });
  });

  group('gives way to', () {
    testWidgets('an offer, and is still there afterwards', (tester) async {
      final backend = await start(tester);
      await offer(tester, backend);
      expect(find.text('From Pixel'), findsOneWidget);
      expect(guide, findsNothing);
      // The keys of the guide below do nothing here.
      await press(tester, LogicalKeyboardKey.escape);
      expect(find.text('From Pixel'), findsOneWidget);
      await tester.tap(find.text('Decline'));
      await settle(tester);
      expect(backend.responses, hasLength(1));
      expect(guide, findsOneWidget);
    });

    testWidgets('a screen that was there first', (tester) async {
      final navigator = GlobalKey<NavigatorState>();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [initialSettingsProvider.overrideWithValue(newInstall)],
          child: MaterialApp(
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            navigatorKey: navigator,
            onGenerateInitialRoutes: (_) => [
              MaterialPageRoute<void>(
                builder: (_) => const GuideOnFirstStart(child: Text('Home')),
              ),
              MaterialPageRoute<void>(builder: (_) => const Text('Offer')),
            ],
            onGenerateRoute: (_) => null,
          ),
        ),
      );
      await settle(tester);
      expect(find.text('Offer'), findsOneWidget);
      expect(guide, findsNothing);
      navigator.currentState!.pop();
      await settle(tester);
      expect(guide, findsOneWidget);
    });

    testWidgets('files, until the next start', (tester) async {
      final handoff = FakeHandoff();
      final store = MemoryJsonStore({'v': 2, 'guideSeen': false});
      await start(tester, handoff: handoff, store: store);
      expect(guide, findsOneWidget);
      handoff.emit(const HandoffReady(paths: ['/x/a.jpg'], shareId: 1));
      await settle(tester);
      expect(guide, findsNothing);
      expect(find.text('1 item ready to send'), findsOneWidget);
      await tester.tap(find.text("Don't send"));
      await settle(tester);
      expect(guide, findsNothing);
      expect(store.value, {'v': 2, 'guideSeen': false});
    });

    testWidgets('files that arrive during an offer', (tester) async {
      final handoff = FakeHandoff();
      final backend = await start(tester, handoff: handoff);
      await offer(tester, backend);
      handoff.emit(const HandoffReady(paths: ['/x/a.jpg'], shareId: 1));
      await settle(tester);
      expect(find.text('From Pixel'), findsOneWidget);
      await tester.tap(find.text('Decline'));
      await settle(tester);
      expect(guide, findsNothing);
      expect(find.text('1 item ready to send'), findsOneWidget);
    });
  });

  for (final (size, scale) in [
    (const Size(360, 640), 1.5),
    (const Size(360, 640), 2.0),
    (const Size(640, 360), 1.5),
    (const Size(1280, 720), 1.5),
  ]) {
    for (final android in [true, false]) {
      final name =
          '${size.width.round()}x${size.height.round()} at ${scale}x, '
          '${android ? 'Android' : 'Windows'}';
      testWidgets('fits $name', (tester) async {
        tester.view
          ..physicalSize = size
          ..devicePixelRatio = 1;
        tester.platformDispatcher.textScaleFactorTestValue = scale;
        addTearDown(tester.view.reset);
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              initialSettingsProvider.overrideWithValue(newInstall),
              guideOnAndroidProvider.overrideWithValue(android),
              networkStatusReaderProvider.overrideWithValue(
                () async => const NetworkStatus(
                  interfaces: [wifi],
                  windowsFirewall: WindowsFirewall.blocksOnPublic,
                ),
              ),
            ],
            child: const MaterialApp(
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: GuideOnFirstStart(child: Scaffold()),
            ),
          ),
        );
        await settle(tester);
        for (var i = 1; i < 5; i++) {
          await tapNext(tester);
        }
        // Overflows fail the test by themselves. The end of the page can be reached, with
        // the keyboard too.
        final end = find.textContaining('open this guide again');
        for (var i = 0; i < 60; i++) {
          await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        }
        await tester.pump();
        expect(tester.getBottomLeft(end).dy, lessThan(size.height));
        await tester.tap(find.text('Start using Way2Go'));
        await settle(tester);
        expect(guide, findsNothing);
      });
    }
  }
}
