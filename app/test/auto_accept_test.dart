import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:way2go/main.dart';
import 'package:way2go/src/android/background_transfers.dart';
import 'package:way2go/src/json_store.dart';
import 'package:way2go/src/rust/api/types.dart';
import 'package:way2go/src/screens/receive_screen.dart';
import 'package:way2go/src/state/incoming.dart';
import 'package:way2go/src/state/settings.dart';
import 'package:way2go/src/state/trusted.dart';

import 'background_transfers_test.dart' show FakeHost;
import 'fake_backend.dart';
import 'helpers.dart';

final otherFingerprint = 'bb' * 32;

TrustedDevice device({
  String? fingerprint,
  String name = 'Pixel',
  bool auto = true,
}) => TrustedDevice(
  fingerprint: fingerprint ?? phoneFingerprint,
  name: name,
  kind: DeviceKind.phone,
  verifiedAt: DateTime(2026, 12, 1, 10),
  autoAccept: auto,
);

NodeEvent offer({
  String session = 's1',
  String? fingerprint,
  String name = 'Pixel',
  List<TransferFile>? files,
  bool enoughSpace = true,
  bool ampleSpace = true,
  int? textChars,
}) => NodeEvent.incomingOffer(
  session: session,
  fingerprint: fingerprint ?? phoneFingerprint,
  senderName: name,
  senderKind: DeviceKind.phone,
  verificationCode: 'QWER5678TYUI',
  files: textChars != null
      ? const []
      : files ?? [file('1', 'a.jpg', 1000), file('2', 'b.jpg', 1000)],
  totalSize: BigInt.from(2000),
  enoughSpace: enoughSpace,
  ampleSpace: ampleSpace,
  textChars: textChars,
);

/// A store whose writes wait until the test lets them through.
class SlowStore extends MemoryJsonStore {
  Completer<void>? gate;

  @override
  Future<void> write(Object? value) async {
    await gate?.future;
    await super.write(value);
  }
}

class FailingStore extends MemoryJsonStore {
  @override
  Future<void> write(Object? value) async => throw Exception('disk full');
}

ProviderContainer containerOf(WidgetTester tester) =>
    ProviderScope.containerOf(tester.element(find.byType(Way2GoApp)));

IncomingTransfer? incoming(WidgetTester tester) =>
    containerOf(tester).read(incomingProvider);

Finder autoSwitch([String? fingerprint]) =>
    find.byKey(Key('auto-accept-${fingerprint ?? phoneFingerprint}'));

Future<void> openTrusted(WidgetTester tester) async {
  await tester.tap(find.byTooltip('Settings'));
  await settle(tester);
  await tapVisible(tester, find.text('Trusted devices'));
  await settle(tester);
}

void main() {
  group('files are accepted without asking', () {
    testWidgets('from a trusted device the user chose, and home says so', (
      tester,
    ) async {
      final backend = await pumpApp(tester, trusted: [device()]);
      backend.emit(offer());
      await settle(tester);
      expect(backend.responses, [('s1', true)]);
      expect(backend.trustedResponses, ['s1']);
      expect(find.byType(ReceiveScreen), findsNothing);
      expect(find.text(en.receivingPercent('Pixel', 0)), findsOneWidget);

      backend
        ..emit(
          const NodeEvent.fileReceived(
            session: 's1',
            fileId: '1',
            path: '/x/a.jpg',
            alreadyThere: false,
          ),
        )
        ..emit(
          const NodeEvent.fileReceived(
            session: 's1',
            fileId: '2',
            path: '/x/b.jpg',
            alreadyThere: false,
          ),
        )
        ..emit(const NodeEvent.incomingFinished(session: 's1'));
      await settle(tester);
      // Stays on the home screen until the user has seen it.
      expect(find.byType(ReceiveScreen), findsNothing);
      final news = find.textContaining('Received 2 files');
      expect(news, findsOneWidget);
      await tester.tap(news);
      await settle(tester);
      expect(find.text('Accepted automatically'), findsOneWidget);
      await tester.tap(find.text('Done'));
      await settle(tester);
      expect(find.textContaining('Received 2 files'), findsNothing);
    });

    testWidgets('also when it goes on with what it was sending', (
      tester,
    ) async {
      final backend = await pumpApp(tester, trusted: [device()]);
      backend
        ..emit(offer())
        ..emit(const NodeEvent.incomingInterrupted(session: 's1', fileId: '1'))
        ..emit(offer(session: 's2'));
      await settle(tester);
      expect(backend.responses, [('s1', true), ('s2', true)]);
      expect(find.byType(ReceiveScreen), findsNothing);
    });

    testWidgets('with a PIN and only trusted devices let in', (tester) async {
      final backend = await pumpApp(
        tester,
        settings: testSettings.copyWith(pin: '1234', onlyTrusted: true),
        trusted: [device()],
      );
      backend.emit(offer());
      await settle(tester);
      expect(backend.responses, [('s1', true)]);
      // The list for the core is as it was: accepting is a later step.
      expect(backend.allowedSenders, isEmpty);
    });

    testWidgets('a sender that is gone by then is told about at home', (
      tester,
    ) async {
      final backend = await pumpApp(tester, trusted: [device()]);
      backend.offerStillWaiting = false;
      backend.emit(offer());
      await settle(tester);
      expect(incoming(tester)?.status, IncomingStatus.cancelled);
      expect(incoming(tester)!.isNews, isTrue);
      expect(find.byType(ReceiveScreen), findsNothing);
      expect(find.text(en.cancelledBySender('Pixel')), findsOneWidget);
    });

    testWidgets('one that Way2Go itself has to end is told about too', (
      tester,
    ) async {
      final host = FakeHost();
      final backend = await pumpApp(
        tester,
        trusted: [device()],
        overrides: [backgroundHostProvider.overrideWithValue(host)],
      );
      backend.emit(offer());
      await settle(tester);
      backend.emit(
        const NodeEvent.incomingCancelled(session: 's1', byPeer: false),
      );
      await settle(tester);
      expect(find.byType(ReceiveScreen), findsNothing);
      expect(find.text(en.noticeStoppedEarly('Pixel')), findsOneWidget);
      expect(host.finished.single.title, en.noticeStoppedEarly('Pixel'));
    });

    testWidgets('one that the user cancels is not', (tester) async {
      final host = FakeHost();
      final backend = await pumpApp(
        tester,
        trusted: [device()],
        overrides: [backgroundHostProvider.overrideWithValue(host)],
      );
      backend.emit(offer());
      await settle(tester);
      await tester.tap(find.text(en.receivingPercent('Pixel', 0)));
      await settle(tester);
      await tester.tap(find.text('Cancel transfer'));
      backend.emit(
        const NodeEvent.incomingCancelled(session: 's1', byPeer: false),
      );
      await settle(tester);
      expect(incoming(tester)!.isNews, isFalse);
      expect(host.finished, isEmpty);
    });

    testWidgets('nor one that the same device replaces with another', (
      tester,
    ) async {
      final host = FakeHost();
      final backend = await pumpApp(
        tester,
        trusted: [device()],
        overrides: [backgroundHostProvider.overrideWithValue(host)],
      );
      backend
        ..emit(offer())
        ..emit(const NodeEvent.incomingInterrupted(session: 's1', fileId: '1'))
        ..emit(offer(session: 's2'))
        ..emit(const NodeEvent.incomingCancelled(session: 's1', byPeer: false));
      await settle(tester);
      expect(incoming(tester)!.session, 's2');
      expect(host.finished, isEmpty);
    });

    group('while a page of a finished transfer is open', () {
      Future<FakeBackend> finished(WidgetTester tester) async {
        final backend = await pumpApp(
          tester,
          trusted: [device(fingerprint: otherFingerprint, name: 'Laptop')],
        );
        backend.emit(offer());
        await settle(tester);
        await tester.tap(find.text('Accept'));
        backend.emit(const NodeEvent.incomingFinished(session: 's1'));
        await settle(tester);
        backend.emit(
          offer(session: 's2', fingerprint: otherFingerprint, name: 'Laptop'),
        );
        await settle(tester);
        expect(backend.responses.last, ('s2', true));
        return backend;
      }

      testWidgets('the page stays, and Done stays Done', (tester) async {
        final backend = await finished(tester);
        expect(find.text('From Pixel'), findsOneWidget);
        expect(find.text('Cancel transfer'), findsNothing);
        await tester.tap(find.text('Done'));
        await settle(tester);
        expect(find.byType(ReceiveScreen), findsNothing);
        expect(backend.cancelledIncoming, isEmpty);
        expect(incoming(tester)!.status, IncomingStatus.receiving);

        // Its own page opens from the home screen.
        await tester.tap(find.text(en.receivingPercent('Laptop', 0)));
        await settle(tester);
        expect(find.text('From Laptop'), findsOneWidget);
        expect(find.text('Cancel transfer'), findsOneWidget);
      });

      testWidgets('but a question takes its place', (tester) async {
        final backend = await finished(tester);
        backend
          ..emit(const NodeEvent.incomingFinished(session: 's2'))
          ..emit(offer(session: 's3', name: 'Tablet'));
        await settle(tester);
        expect(find.text('From Tablet'), findsOneWidget);
        expect(find.text('Accept'), findsOneWidget);
      });
    });

    testWidgets('a sender that stops early is told about on the home screen', (
      tester,
    ) async {
      final backend = await pumpApp(tester, trusted: [device()]);
      backend
        ..emit(offer())
        ..emit(const NodeEvent.incomingCancelled(session: 's1', byPeer: true));
      await settle(tester);
      expect(incoming(tester)!.isNews, isTrue);
      expect(find.byType(ReceiveScreen), findsNothing);
      expect(find.textContaining('Pixel'), findsWidgets);
    });
  });

  group('the user is asked all the same', () {
    Future<void> asks(
      WidgetTester tester, {
      required NodeEvent event,
      List<TrustedDevice>? trusted,
      StartupNotice? notice,
      void Function(FakeBackend backend)? before,
    }) async {
      final backend = await pumpApp(
        tester,
        trusted: trusted ?? [device()],
        notice: notice,
      );
      before?.call(backend);
      backend.emit(event);
      await settle(tester);
      expect(backend.responses, isEmpty);
      expect(incoming(tester)!.status, IncomingStatus.asking);
      expect(find.byType(ReceiveScreen), findsOneWidget);
    }

    testWidgets('if the switch is off', (tester) async {
      await asks(tester, event: offer(), trusted: [device(auto: false)]);
    });

    testWidgets('if the sender is another device, whatever its name', (
      tester,
    ) async {
      await asks(tester, event: offer(fingerprint: otherFingerprint));
    });

    testWidgets('about text', (tester) async {
      await asks(tester, event: offer(textChars: 12));
    });

    testWidgets('about an offer of nothing', (tester) async {
      await asks(tester, event: offer(files: const []));
    });

    for (final risk in FileRisk.values) {
      testWidgets('about one risky file among others: ${risk.name}', (
        tester,
      ) async {
        await asks(
          tester,
          event: offer(
            files: [
              file('1', 'a.jpg', 1),
              file('2', 'b', 1, risk: risk),
            ],
          ),
        );
      });
    }

    testWidgets('if there is not enough space', (tester) async {
      await asks(tester, event: offer(enoughSpace: false));
    });

    testWidgets('if storage space is getting low, and the user may accept', (
      tester,
    ) async {
      await asks(tester, event: offer(ampleSpace: false));
      expect(find.text('Accept'), findsOneWidget);
      expect(find.text(en.notEnoughSpaceTitle), findsNothing);
    });

    for (final notice in [
      StartupNotice.settingsLost,
      StartupNotice.settingsAndPinLost,
    ]) {
      testWidgets('if the settings could not be read: ${notice.name}', (
        tester,
      ) async {
        await asks(tester, event: offer(), notice: notice);
      });
    }

    testWidgets('if the core does not take the answer', (tester) async {
      await asks(
        tester,
        event: offer(),
        before: (backend) => backend.respondError = Exception('x'),
      );
    });

    testWidgets('if it would end what another device was sending', (
      tester,
    ) async {
      final backend = await pumpApp(
        tester,
        trusted: [
          device(),
          device(fingerprint: otherFingerprint, name: 'Laptop'),
        ],
      );
      backend
        ..emit(offer())
        ..emit(const NodeEvent.incomingInterrupted(session: 's1', fileId: '1'))
        ..emit(
          offer(session: 's2', fingerprint: otherFingerprint, name: 'Laptop'),
        );
      await settle(tester);
      expect(backend.responses, [('s1', true)]);
      expect(incoming(tester)!.status, IncomingStatus.asking);
      expect(incoming(tester)!.paused!.session, 's1');
      expect(find.byType(ReceiveScreen), findsOneWidget);
    });

    testWidgets('if another device waits for an answer', (tester) async {
      final backend = await pumpApp(tester, trusted: [device()]);
      backend
        ..emit(offer(fingerprint: otherFingerprint, name: 'Laptop'))
        ..emit(offer(session: 's2'));
      await settle(tester);
      expect(backend.responses, isEmpty);
      expect(incoming(tester)!.status, IncomingStatus.asking);
    });
  });

  group('trust that changes', () {
    testWidgets('while an offer waits counts when it is accepted', (
      tester,
    ) async {
      final backend = await pumpApp(tester);
      final trusted = containerOf(tester).read(trustedProvider.notifier);
      final offers = containerOf(tester).read(incomingProvider.notifier);
      backend.emit(offer());
      await settle(tester);
      await trusted.trust(
        fingerprint: phoneFingerprint,
        name: 'Pixel',
        kind: DeviceKind.phone,
      );
      offers.accept('s1');
      expect(backend.trustedResponses, ['s1']);

      backend.emit(const NodeEvent.incomingFinished(session: 's1'));
      await settle(tester);
      backend.emit(offer(session: 's2'));
      await settle(tester);
      expect(backend.responses, hasLength(1), reason: 'trust is not accepting');
      await trusted.remove(phoneFingerprint);
      offers.accept('s2');
      expect(backend.responses.last, ('s2', true));
      expect(backend.trustedResponses, ['s1']);
    });

    for (final (what, change) in <(String, _Change)>[
      ('removing the device', (t) => t.remove(phoneFingerprint)),
      (
        'turning the switch off',
        (t) => t.setAutoAccept(phoneFingerprint, on: false),
      ),
    ]) {
      testWidgets('$what counts at once, not once it is saved', (tester) async {
        final store = SlowStore()..gate = Completer();
        final backend = await pumpApp(
          tester,
          trusted: [device()],
          trustedStore: store,
        );
        final done = change(containerOf(tester).read(trustedProvider.notifier));
        backend.emit(offer());
        await settle(tester);
        expect(backend.responses, isEmpty);
        store.gate!.complete();
        await done;
        backend.emit(offer(session: 's2'));
        await settle(tester);
        expect(backend.responses, isEmpty);
      });
    }

    testWidgets('a new name during the removal does not bring it back', (
      tester,
    ) async {
      final store = SlowStore()..gate = Completer();
      final backend = await pumpApp(
        tester,
        trusted: [device()],
        trustedStore: store,
      );
      final done = containerOf(tester)
          .read(trustedProvider.notifier)
          .remove(phoneFingerprint);
      backend.emit(offer(name: 'Pixel 9'));
      await settle(tester);
      store.gate!.complete();
      await done;
      await settle(tester);
      expect(containerOf(tester).read(trustedProvider), isEmpty);
      expect(await loadTrusted(store), isEmpty);
    });

    testWidgets('trusting it again starts with asking', (tester) async {
      final store = MemoryJsonStore();
      await pumpApp(tester, trusted: [device()], trustedStore: store);
      final trusted = containerOf(tester).read(trustedProvider.notifier);
      await trusted.remove(phoneFingerprint);
      await trusted.trust(
        fingerprint: phoneFingerprint,
        name: 'Pixel',
        kind: DeviceKind.phone,
      );
      expect(trusted.mayAutoAccept(phoneFingerprint), isFalse);
      expect((await loadTrusted(store)).single.autoAccept, isFalse);
    });
  });

  group('the switch', () {
    testWidgets('explains itself before it goes on, and is saved', (
      tester,
    ) async {
      final handle = tester.ensureSemantics();
      final store = MemoryJsonStore();
      await pumpApp(
        tester,
        trusted: [device(auto: false)],
        trustedStore: store,
      );
      await openTrusted(tester);
      expect(
        find.bySemanticsLabel(RegExp('Accept files from Pixel automatically')),
        findsOneWidget,
      );
      expect(
        tester.getSize(autoSwitch()).height,
        greaterThanOrEqualTo(kMinInteractiveDimension),
      );

      await tester.tap(autoSwitch());
      await settle(tester);
      expect(
        find.text('Accept files from Pixel automatically?'),
        findsOneWidget,
      );
      await tester.tap(find.text('Keep asking'));
      await settle(tester);
      expect(store.value, isNull);
      expect(tester.widget<SwitchListTile>(autoSwitch()).value, isFalse);

      await tester.tap(autoSwitch());
      await settle(tester);
      await tester.tap(find.text('Accept automatically'));
      await settle(tester);
      expect(tester.widget<SwitchListTile>(autoSwitch()).value, isTrue);
      expect((await loadTrusted(store)).single.autoAccept, isTrue);

      // Going back to asking needs no question.
      await tester.tap(autoSwitch());
      await settle(tester);
      expect(tester.widget<SwitchListTile>(autoSwitch()).value, isFalse);
      expect((await loadTrusted(store)).single.autoAccept, isFalse);
      handle.dispose();
    });

    testWidgets('stays as it was if it cannot be saved', (tester) async {
      final backend = await pumpApp(
        tester,
        trusted: [device(auto: false)],
        trustedStore: FailingStore(),
      );
      await openTrusted(tester);
      await tester.tap(autoSwitch());
      await settle(tester);
      await tester.tap(find.text('Accept automatically'));
      await settle(tester);
      expect(tester.widget<SwitchListTile>(autoSwitch()).value, isFalse);
      expect(find.text(en.changeNotSaved), findsOneWidget);
      backend.emit(offer());
      await settle(tester);
      expect(backend.responses, isEmpty);
    });

    testWidgets('makes Android ask about notifications', (tester) async {
      final host = FakeHost();
      await pumpApp(
        tester,
        trusted: [device(auto: false)],
        overrides: [backgroundHostProvider.overrideWithValue(host)],
      );
      await openTrusted(tester);
      expect(host.calls, isNot(contains('permission')));
      await tester.tap(autoSwitch());
      await settle(tester);
      await tester.tap(find.text('Accept automatically'));
      await settle(tester);
      expect(host.calls, contains('permission'));
    });

    testWidgets('is for one device only', (tester) async {
      final store = MemoryJsonStore();
      await pumpApp(
        tester,
        trusted: [
          device(auto: false),
          device(fingerprint: otherFingerprint, name: 'Laptop', auto: false),
        ],
        trustedStore: store,
      );
      await openTrusted(tester);
      await tester.tap(autoSwitch(otherFingerprint));
      await settle(tester);
      await tester.tap(find.text('Accept automatically'));
      await settle(tester);
      expect(
        {for (final d in await loadTrusted(store)) d.name: d.autoAccept},
        {'Pixel': false, 'Laptop': true},
      );
    });
  });

  group('trusted.json', () {
    Map<String, Object?> saved(Object? auto) => {
      'v': 1,
      'devices': [
        {
          'fp': phoneFingerprint,
          'name': 'Pixel',
          'kind': 'phone',
          'at': '2026-12-01T10:00:00.000Z',
          'auto': ?auto,
        },
      ],
    };

    test('from before the switch means asking', () async {
      final devices = await loadTrusted(MemoryJsonStore(saved(null)));
      expect(devices.single.autoAccept, isFalse);
      // Nothing new in the file unless it is on.
      expect(devices.single.toJson().containsKey('auto'), isFalse);
    });

    test('only a clear yes counts', () async {
      for (final value in [false, 'true', 1, 'yes', <Object>[], '']) {
        final devices = await loadTrusted(MemoryJsonStore(saved(value)));
        expect(devices.single.autoAccept, isFalse, reason: '$value');
      }
      final devices = await loadTrusted(MemoryJsonStore(saved(true)));
      expect(devices.single.autoAccept, isTrue);
      expect(TrustedDevice.fromJson(devices.single.toJson()), devices.single);
    });
  });
}

typedef _Change = Future<void> Function(TrustedDevicesNotifier trusted);
