import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:way2go/main.dart';
import 'package:way2go/src/json_store.dart';
import 'package:way2go/src/rust/api/types.dart';
import 'package:way2go/src/screens/pairing_screen.dart';
import 'package:way2go/src/screens/settings_screen.dart';
import 'package:way2go/src/secure_store.dart';
import 'package:way2go/src/state/hiding.dart';
import 'package:way2go/src/state/incoming.dart';
import 'package:way2go/src/state/settings.dart';
import 'package:way2go/src/state/trusted.dart';

import 'auto_accept_test.dart' show SlowStore;
import 'desktop_test.dart' show FakeShell;
import 'fake_backend.dart';
import 'helpers.dart';

final otherFingerprint = 'bb' * 32;
final hiddenSettings = testSettings.copyWith(hidden: true);

final pixel = TrustedDevice(
  fingerprint: phoneFingerprint,
  name: 'Pixel',
  kind: DeviceKind.phone,
  verifiedAt: DateTime(2026, 12, 1, 10),
);

ProviderContainer containerOf(WidgetTester tester) => ProviderScope.containerOf(
  tester.element(find.byType(Way2GoApp, skipOffstage: false)),
);

HidingStatus status(WidgetTester tester) =>
    containerOf(tester).read(hidingProvider);

AppSettings settingsOf(WidgetTester tester) =>
    containerOf(tester).read(settingsProvider);

Future<void> setHidden(WidgetTester tester, {required bool on}) =>
    containerOf(tester).read(settingsProvider.notifier).setHidden(on: on);

NodeEvent offer({String session = 's1', String? fingerprint}) =>
    NodeEvent.incomingOffer(
      session: session,
      fingerprint: fingerprint ?? otherFingerprint,
      senderName: 'Guest',
      senderKind: DeviceKind.phone,
      verificationCode: 'QWER5678TYUI',
      files: [file('1', 'a.jpg', 1000)],
      totalSize: BigInt.from(1000),
      enoughSpace: true,
      ampleSpace: true,
    );

/// Who the core was last told to answer; null for everyone.
List<String>? visibleTo(FakeBackend backend) {
  expect(backend.hiddenCalls.last.on, isTrue);
  return backend.hiddenCalls.last.visibleTo;
}

class FailingStore extends MemoryJsonStore {
  bool failing = true;

  @override
  Future<void> write(Object? value) async {
    if (failing) throw Exception('disk full');
    await super.write(value);
  }
}

class BrokenSecrets extends MemorySecretStore {
  @override
  Future<String?> read(String key) async => throw Exception('no key');
}

Future<void> openCode(WidgetTester tester, FakeBackend backend) async {
  backend.links = const [
    PairingLink(
      link: 'way2go://192.168.1.20:52020/$myFingerprint',
      interfaceName: 'Wi-Fi',
      ip: '192.168.1.20',
    ),
  ];
  await tester.tap(find.byTooltip(en.pairWithQrCode));
  await settle(tester);
  expect(find.byKey(const Key('pairing-qr')), findsOneWidget);
}

void main() {
  group('at the start', () {
    NodeConfig config(AppSettings settings) => nodeConfig(
      secret: Uint8List(32),
      deviceKind: DeviceKind.desktop,
      settings: settings,
      trusted: [pixel],
    );

    test('the core is hidden from its first moment', () {
      final hidden = config(hiddenSettings);
      expect(hidden.hidden, isTrue);
      expect(hidden.visibleTo, [phoneFingerprint]);
      expect(hidden.allowedSenders, isNull);

      final shown = config(testSettings);
      expect(shown.hidden, isFalse);
      expect(shown.visibleTo, isNull);
    });

    test('settings from before this one do not hide', () async {
      final store = MemoryJsonStore({'v': 2, 'deviceName': 'Old PC'});
      final (settings, notice) = await loadSettings(
        store,
        ReceivePinStore(MemorySecretStore()),
        testSettings,
      );
      expect(settings.deviceName, 'Old PC');
      expect(settings.hidden, isFalse);
      expect(notice, isNull);
    });

    test('anything but a clear no hides', () {
      for (final value in [true, 'false', 0, 1, <Object>[]]) {
        expect(
          AppSettings.fromJson({'hidden': value}, testSettings).hidden,
          isTrue,
          reason: '$value',
        );
      }
      for (final value in [false, null]) {
        expect(
          AppSettings.fromJson({'hidden': value}, testSettings).hidden,
          isFalse,
        );
      }
      expect(
        AppSettings.fromJson(hiddenSettings.toJson(), testSettings),
        hiddenSettings,
      );
    });

    group('settings that cannot be read hide this device', () {
      late Directory dir;
      late File saved;
      setUp(() {
        dir = Directory.systemTemp.createTempSync('w2g');
        saved = File('${dir.path}/settings.json');
      });
      tearDown(() => dir.deleteSync(recursive: true));

      for (final text in ['', '{"hidden": tr', '[true]', '"hidden"']) {
        test('$text, and the file stays as it is', () async {
          saved.writeAsStringSync(text);
          final (settings, notice) = await loadSettings(
            FileJsonStore(saved),
            ReceivePinStore(MemorySecretStore()),
            testSettings,
          );
          expect(settings.hidden, isTrue);
          expect(settings.receiving, isTrue);
          expect(notice, StartupNotice.settingsLost);
          expect(saved.readAsStringSync(), text);
        });
      }

      test('with a PIN that cannot be read either, both are told', () async {
        saved.writeAsStringSync('{');
        final (settings, notice) = await loadSettings(
          FileJsonStore(saved),
          ReceivePinStore(BrokenSecrets()),
          testSettings,
        );
        expect(settings.hidden, isTrue);
        expect(settings.receiving, isFalse);
        expect(notice, StartupNotice.settingsAndPinLost);
        expect(notice!.settingsUnread, isTrue);
      });

      test('a missing file is a new start', () async {
        final (settings, notice) = await loadSettings(
          FileJsonStore(saved),
          ReceivePinStore(MemorySecretStore()),
          testSettings,
        );
        expect(settings.hidden, isFalse);
        expect(notice, isNull);
      });
    });

    testWidgets('home explains that the settings were not read', (
      tester,
    ) async {
      await pumpApp(
        tester,
        settings: hiddenSettings,
        notice: StartupNotice.settingsLost,
      );
      await settle(tester);
      expect(find.text(en.settingsLostTitle), findsOneWidget);
      expect(find.text(en.hiddenTitle), findsOneWidget);
      await tester.tap(find.text(en.openSettings));
      await settle(tester);
      expect(find.byType(SettingsScreen), findsOneWidget);
    });
  });

  group('the settings file', () {
    late Directory dir;
    setUp(() => dir = Directory.systemTemp.createTempSync('w2g'));
    tearDown(() => dir.deleteSync(recursive: true));

    test('tells damaged from missing', () async {
      final store = FileJsonStore(File('${dir.path}/x.json'));
      expect(await store.read(), isNull);
      expect(store.damaged, isFalse);
      store.file.writeAsStringSync('{');
      expect(await store.read(), isNull);
      expect(store.damaged, isTrue);
      await store.write({'a': 1});
      expect(await store.read(), {'a': 1});
      expect(store.damaged, isFalse);
    });

    test('several writes at once end with the last one', () async {
      final store = FileJsonStore(File('${dir.path}/x.json'));
      await [
        for (var i = 0; i < 20; i++) store.write({'n': i, 'pad': 'x' * i * 99}),
      ].wait;
      expect((await store.read())! as Map, containsPair('n', 19));
      expect(dir.listSync(), hasLength(1));
    });
  });

  group('turning it on', () {
    testWidgets('in the settings tells the core and is saved', (tester) async {
      final store = MemoryJsonStore();
      final backend = await pumpApp(
        tester,
        settingsStore: store,
        trusted: [pixel],
      );
      await tester.tap(find.byTooltip('Settings'));
      await settle(tester);
      expect(find.text(en.hideThisDeviceOff), findsOneWidget);
      await tapVisible(tester, find.text(en.hideThisDevice));
      await settle(tester);
      expect(visibleTo(backend), [phoneFingerprint]);
      expect((store.value! as Map)['hidden'], isTrue);
      expect(find.text(en.hiddenBody), findsOneWidget);

      await tester.pageBack();
      await settle(tester);
      expect(find.byKey(const Key('hidden')), findsOneWidget);
      await tester.tap(find.text(en.showThisDevice));
      await settle(tester);
      expect(backend.hiddenCalls.last.on, isFalse);
      expect((store.value! as Map)['hidden'], isFalse);
      expect(find.byKey(const Key('hidden')), findsNothing);
    });

    testWidgets('says so if the core cannot, and shows this device again', (
      tester,
    ) async {
      final store = MemoryJsonStore();
      final backend = await pumpApp(tester, settingsStore: store);
      // The core then answers nobody, until it is told to show this device.
      backend.hiddenError = (on, _) => on ? Exception('x') : null;
      await tester.tap(find.byTooltip('Settings'));
      await settle(tester);
      await tapVisible(tester, find.text(en.hideThisDevice));
      await settle(tester);
      expect(backend.hiddenCalls.single.on, isFalse);
      expect(backend.answers, isNull);
      expect(find.text(en.hidingFailed), findsOneWidget);
      expect(find.text(en.hideThisDeviceOff), findsOneWidget);
      expect(settingsOf(tester).hidden, isFalse);
      expect(status(tester), HidingStatus.off);
      expect(store.value, isNull);
    });

    testWidgets('stays on, and unsure, if the core cannot go back either', (
      tester,
    ) async {
      final store = MemoryJsonStore();
      final backend = await pumpApp(
        tester,
        settingsStore: store,
        trusted: [pixel],
      );
      backend.hiddenError = (_, _) => Exception('x');
      await tester.tap(find.byTooltip('Settings'));
      await settle(tester);
      await tapVisible(tester, find.text(en.hideThisDevice));
      await settle(tester);
      expect(find.text(en.hidingUnsureTitle), findsOneWidget);
      expect(find.text(en.hidingFailed), findsNothing);
      expect(settingsOf(tester).hidden, isTrue);
      expect(status(tester), HidingStatus.unsure);
      expect((store.value! as Map)['hidden'], isTrue);

      // The way out works.
      backend.hiddenError = null;
      await tester.pageBack();
      await settle(tester);
      await tester.tap(find.text(en.tryAgain));
      await settle(tester);
      expect(backend.answers, [phoneFingerprint]);
      expect(status(tester), HidingStatus.hidden);
      await tester.tap(find.text(en.showThisDevice));
      await settle(tester);
      expect(backend.answers, isNull);
      expect(settingsOf(tester).hidden, isFalse);
    });

    testWidgets('is undone if it cannot be saved', (tester) async {
      final backend = await pumpApp(tester, settingsStore: FailingStore());
      await expectLater(setHidden(tester, on: true), throwsException);
      expect([for (final c in backend.hiddenCalls) c.on], [true, false]);
      expect(settingsOf(tester).hidden, isFalse);
      expect(status(tester), HidingStatus.off);
    });
  });

  group('turning it off', () {
    testWidgets('leaves it hidden if that cannot be saved', (tester) async {
      final backend = await pumpApp(
        tester,
        settings: hiddenSettings,
        settingsStore: FailingStore(),
      );
      await settle(tester);
      await tester.tap(find.text(en.showThisDevice));
      await settle(tester);
      expect(find.text(en.showingFailed), findsOneWidget);
      expect(find.byKey(const Key('hidden')), findsOneWidget);
      expect(backend.hiddenCalls, isEmpty);
    });

    testWidgets('leaves it hidden, also in the file, if the core cannot', (
      tester,
    ) async {
      final store = MemoryJsonStore();
      final backend = await pumpApp(
        tester,
        settings: hiddenSettings,
        settingsStore: store,
      );
      backend.hiddenError = (on, _) => on ? null : Exception('x');
      await expectLater(setHidden(tester, on: false), throwsException);
      expect(backend.answers, isEmpty);
      expect(status(tester), HidingStatus.hidden);
      expect(settingsOf(tester).hidden, isTrue);
      expect((store.value! as Map)['hidden'], isTrue);
    });

    testWidgets('is not done by another setting that was changed late', (
      tester,
    ) async {
      final store = MemoryJsonStore();
      final backend = await pumpApp(tester, settingsStore: store);
      final before = settingsOf(tester);
      await setHidden(tester, on: true);
      await containerOf(tester)
          .read(settingsProvider.notifier)
          .apply(before.copyWith(keepHistory: false));
      expect(settingsOf(tester).hidden, isTrue);
      expect(settingsOf(tester).keepHistory, isFalse);
      expect((store.value! as Map)['hidden'], isTrue);
      expect(backend.hiddenCalls, hasLength(1));
    });

    testWidgets('together with another change leaves the file right', (
      tester,
    ) async {
      final store = SlowStore();
      await pumpApp(tester, settings: hiddenSettings, settingsStore: store);
      final settings = containerOf(tester).read(settingsProvider.notifier);
      for (final hideFirst in [false, true]) {
        final change = settingsOf(tester).copyWith(keepHistory: hideFirst);
        final gate = store.gate = Completer();
        final both = [
          if (hideFirst) setHidden(tester, on: true),
          settings.apply(change),
          if (!hideFirst) setHidden(tester, on: false),
        ].wait;
        await tester.pump();
        gate.complete();
        await both;
        expect(settingsOf(tester).hidden, hideFirst);
        final saved = AppSettings.fromJson(store.value, testSettings);
        expect(saved, settingsOf(tester));
      }
    });

    testWidgets('quick changes end with the last one', (tester) async {
      final store = MemoryJsonStore();
      final backend = await pumpApp(tester, settingsStore: store);
      await [
        setHidden(tester, on: true),
        setHidden(tester, on: false),
        setHidden(tester, on: true),
      ].wait;
      expect([for (final c in backend.hiddenCalls) c.on], [true, false, true]);
      expect(settingsOf(tester).hidden, isTrue);
      expect((store.value! as Map)['hidden'], isTrue);
    });
  });

  group('who gets an answer', () {
    testWidgets('follows the trusted devices, whatever is on screen', (
      tester,
    ) async {
      final backend = await pumpApp(tester, settings: hiddenSettings);
      await tester.tap(find.byTooltip('Settings'));
      await settle(tester);
      final trusted = containerOf(tester).read(trustedProvider.notifier);
      await trusted.trust(
        fingerprint: phoneFingerprint,
        name: 'Pixel',
        kind: DeviceKind.phone,
      );
      // At once, not with the next frame: there may be none.
      expect(visibleTo(backend), [phoneFingerprint]);
      await trusted.rename(phoneFingerprint, 'Mine');
      expect(backend.hiddenCalls, hasLength(1), reason: 'same devices');
      await trusted.remove(phoneFingerprint);
      expect(visibleTo(backend), isEmpty);
    });

    testWidgets('nothing is told while this device is not hidden', (
      tester,
    ) async {
      final backend = await pumpApp(tester);
      await openCode(tester, backend);
      await containerOf(tester)
          .read(trustedProvider.notifier)
          .trust(
            fingerprint: phoneFingerprint,
            name: 'Pixel',
            kind: DeviceKind.phone,
          );
      await tester.pageBack();
      await settle(tester);
      expect(backend.hiddenCalls, isEmpty);
    });

    testWidgets('everyone while the QR code is on screen, and no longer', (
      tester,
    ) async {
      final backend = await pumpApp(
        tester,
        settings: hiddenSettings,
        trusted: [pixel],
      );
      await openCode(tester, backend);
      expect(find.text(en.hiddenKeepPageOpen), findsOneWidget);
      expect(backend.hiddenCalls, hasLength(1));
      expect(visibleTo(backend), isNull);
      await tester.pageBack();
      await settle(tester);
      expect(visibleTo(backend), [phoneFingerprint]);
      expect(backend.hiddenCalls, hasLength(2));
    });

    testWidgets('only trusted devices, code or not, if only those may send', (
      tester,
    ) async {
      final backend = await pumpApp(
        tester,
        settings: hiddenSettings.copyWith(onlyTrusted: true),
        trusted: [pixel],
      );
      await settle(tester);
      expect(find.text(en.hiddenBodyOnlyTrusted), findsOneWidget);
      await openCode(tester, backend);
      expect(find.text(en.hiddenOnlyTrusted), findsOneWidget);
      expect(find.text(en.hiddenKeepPageOpen), findsNothing);
      expect(backend.hiddenCalls, isEmpty, reason: 'as it was from the start');

      // Turned off and on while the code is there.
      final settings = containerOf(tester).read(settingsProvider.notifier);
      await settings.apply(settingsOf(tester).copyWith(onlyTrusted: false));
      expect(visibleTo(backend), isNull);
      await settings.apply(settingsOf(tester).copyWith(onlyTrusted: true));
      expect(visibleTo(backend), [phoneFingerprint]);
      await tester.pageBack();
      await settle(tester);

      await tester.tap(find.byTooltip('Settings'));
      await settle(tester);
      expect(find.text(en.hiddenBodyOnlyTrusted), findsOneWidget);
      expect(find.text(en.receiveFilesHiddenOnlyTrusted), findsOneWidget);
      expect(find.text(en.receiveFilesHidden), findsNothing);
    });

    testWidgets('not while Way2Go with the QR code is in the background', (
      tester,
    ) async {
      final backend = await pumpApp(
        tester,
        settings: hiddenSettings,
        trusted: [pixel],
      );
      await openCode(tester, backend);
      for (final state in [
        AppLifecycleState.inactive,
        AppLifecycleState.hidden,
        AppLifecycleState.paused,
      ]) {
        tester.binding.handleAppLifecycleStateChanged(state);
      }
      expect(visibleTo(backend), [phoneFingerprint]);
      for (final state in [
        AppLifecycleState.hidden,
        AppLifecycleState.inactive,
        AppLifecycleState.resumed,
      ]) {
        tester.binding.handleAppLifecycleStateChanged(state);
      }
      await tester.pump();
      expect(visibleTo(backend), isNull);
    });

    testWidgets('hiding while the QR code is on screen starts with everyone', (
      tester,
    ) async {
      final backend = await pumpApp(tester, trusted: [pixel]);
      await openCode(tester, backend);
      await setHidden(tester, on: true);
      expect(visibleTo(backend), isNull);
      await tester.pageBack();
      await settle(tester);
      expect(visibleTo(backend), [phoneFingerprint]);
    });

    testWidgets('nobody new on the pairing page without a code', (
      tester,
    ) async {
      final backend = await pumpApp(tester, settings: hiddenSettings);
      // No network.
      await tester.tap(find.byTooltip(en.pairWithQrCode));
      await settle(tester);
      expect(backend.hiddenCalls, isEmpty);
      await tester.pageBack();
      await settle(tester);

      await openCode(tester, backend);
      expect(visibleTo(backend), isNull);
      await tester.tap(find.text(en.scanACode));
      await settle(tester);
      expect(visibleTo(backend), isEmpty);
    });

    testWidgets('someone who scanned the code stays until it is over', (
      tester,
    ) async {
      final backend = await pumpApp(tester, settings: hiddenSettings);
      await openCode(tester, backend);
      backend.emit(offer());
      await settle(tester);
      // The question covers the page with the code.
      expect(find.byKey(const Key('pairing-qr')), findsNothing);
      expect(visibleTo(backend), [otherFingerprint]);
      final offers = containerOf(tester).read(incomingProvider.notifier);
      Navigator.of(
        tester.element(find.byType(PairingScreen, skipOffstage: false)),
      ).popUntil((route) => route.isFirst);
      await settle(tester);
      expect(visibleTo(backend), [otherFingerprint]);
      offers.accept('s1');
      await settle(tester);
      expect(visibleTo(backend), [otherFingerprint]);
      // It goes on with this after the question from another device.
      backend
        ..emit(const NodeEvent.incomingInterrupted(session: 's1', fileId: '1'))
        ..emit(offer(session: 's2', fingerprint: 'cc' * 32));
      await settle(tester);
      expect(visibleTo(backend), {'cc' * 32, otherFingerprint});
      offers.decline('s2');
      await settle(tester);
      expect(visibleTo(backend), [otherFingerprint]);
      backend.emit(const NodeEvent.incomingFinished(session: 's1'));
      await settle(tester);
      expect(visibleTo(backend), isEmpty);
    });
  });

  group('a change the core does not take', () {
    testWidgets('lets nobody in, and says so until it works', (tester) async {
      final backend = await pumpApp(
        tester,
        settings: hiddenSettings,
        trusted: [pixel],
      );
      await openCode(tester, backend);
      backend.hiddenError = (_, who) =>
          who?.isEmpty ?? false ? null : Exception('x');
      await tester.pageBack();
      await settle(tester);
      expect(visibleTo(backend), isEmpty);
      expect(status(tester), HidingStatus.unsure);
      expect(find.text(en.hidingUnsureTitle), findsOneWidget);
      expect(find.byKey(const Key('hidden')), findsNothing);

      await tester.tap(find.text(en.tryAgain));
      await settle(tester);
      expect(find.text(en.hidingUnsureTitle), findsOneWidget);

      backend.hiddenError = null;
      await tester.tap(find.text(en.tryAgain));
      await settle(tester);
      expect(visibleTo(backend), [phoneFingerprint]);
      expect(find.byKey(const Key('hidden')), findsOneWidget);
    });

    testWidgets('is shown on the page with the code too', (tester) async {
      final backend = await pumpApp(tester, settings: hiddenSettings);
      backend.hiddenError = (_, _) => Exception('x');
      await openCode(tester, backend);
      expect(find.text(en.hidingUnsureTitle), findsOneWidget);
      backend.hiddenError = null;
      await tester.tap(find.text(en.tryAgain));
      await settle(tester);
      expect(find.text(en.hiddenKeepPageOpen), findsOneWidget);
      expect(visibleTo(backend), isNull);
    });
  });

  group('while hidden', () {
    testWidgets('nothing is announced and nothing is scanned', (tester) async {
      final backend = await pumpApp(
        tester,
        settings: hiddenSettings,
        autoScanDelay: const Duration(seconds: 3),
      );
      await tester.pump(const Duration(seconds: 10));
      for (final state in [
        AppLifecycleState.inactive,
        AppLifecycleState.hidden,
        AppLifecycleState.paused,
        AppLifecycleState.hidden,
        AppLifecycleState.inactive,
        AppLifecycleState.resumed,
      ]) {
        tester.binding.handleAppLifecycleStateChanged(state);
      }
      await tester.tap(find.byTooltip(en.scanNetwork));
      await settle(tester);
      expect(find.text(en.hiddenNoScan), findsOneWidget);
      expect(backend.scans, 0);
      expect(backend.refreshes, 0);

      await setHidden(tester, on: false);
      await tester.pump();
      expect(backend.refreshes, 1);
      await tester.pump(const Duration(seconds: 4));
      expect(backend.scans, 1);
    });

    testWidgets('a wide window says who can send and what others see', (
      tester,
    ) async {
      tester.view
        ..physicalSize = const Size(1400, 900)
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await pumpApp(tester, settings: hiddenSettings, shell: FakeShell());
      await settle(tester);
      expect(find.text(en.sendersHidden), findsOneWidget);
      expect(find.text(en.othersSeeHidden), findsOneWidget);
      await setHidden(tester, on: false);
      await settle(tester);
      expect(find.text(en.sendersAnyone), findsOneWidget);
      expect(find.text(en.othersSeeWhat), findsOneWidget);
    });

    testWidgets('the banner does not promise what receiving off rules out', (
      tester,
    ) async {
      await pumpApp(
        tester,
        settings: hiddenSettings.copyWith(receiving: false),
      );
      await settle(tester);
      expect(find.text(en.hiddenBodyNotReceiving), findsOneWidget);
    });
  });
}
