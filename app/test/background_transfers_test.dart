import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:way2go/src/android/background_transfers.dart';
import 'package:way2go/src/notices.dart';
import 'package:way2go/src/platform.dart';
import 'package:way2go/src/rust/api/types.dart';
import 'package:way2go/src/state/incoming.dart';
import 'package:way2go/src/state/outgoing.dart';
import 'package:way2go/src/state/providers.dart';

import 'fake_backend.dart';
import 'helpers.dart';

/// Records what the app asks of the Android side.
class FakeHost extends Fake implements AndroidPlatform {
  final calls = <String>[];
  final notices = <TransferNotice>[];
  final offers = <({String title, String text})>[];
  final finished = <({String title, String text})>[];
  final scanned = <String>[];
  bool startResult = true;

  @override
  Future<bool> startTransferService({
    required String title,
    required String text,
    int? percent,
  }) async {
    calls.add('start');
    notices.add(TransferNotice(title: title, text: text, percent: percent));
    return startResult;
  }

  @override
  Future<void> updateTransferService({
    required String title,
    required String text,
    int? percent,
  }) async {
    calls.add('update');
    notices.add(TransferNotice(title: title, text: text, percent: percent));
  }

  @override
  Future<void> stopTransferService() async => calls.add('stop');

  @override
  Future<bool> showIncomingOffer({
    required String title,
    required String text,
  }) async {
    calls.add('offer');
    offers.add((title: title, text: text));
    return true;
  }

  @override
  Future<void> cancelIncomingOffer() async => calls.add('cancelOffer');

  @override
  Future<void> showFinishedTransfer({
    required String title,
    required String text,
  }) async {
    calls.add('finished');
    finished.add((title: title, text: text));
  }

  bool allowed = true;

  @override
  Future<bool> notificationsAllowed() async => allowed;

  @override
  Future<void> openNotificationSettings() async => calls.add('settings');

  @override
  Future<bool> requestNotificationPermission() async {
    calls.add('permission');
    return true;
  }

  /// The language Android has for Way2Go, or null as before Android 13.
  String? androidLanguage;
  final languages = <({String choice, String shown})>[];

  @override
  Future<String?> language() async => androidLanguage;

  @override
  Future<void> setLanguage({
    required String choice,
    required String shown,
  }) async {
    languages.add((choice: choice, shown: shown));
    if (androidLanguage != null) androidLanguage = choice;
  }

  @override
  Future<void> scanMediaFile(String path) async => scanned.add(path);
}

IncomingTransfer incoming({
  IncomingStatus status = IncomingStatus.receiving,
  String sender = 'Pixel',
  Map<String, int> received = const {},
  Set<String> interrupted = const {},
}) => IncomingTransfer(
  session: 's1',
  senderName: sender,
  senderKind: DeviceKind.phone,
  fingerprint: phoneFingerprint,
  verificationCode: 'QWER5678TYUI',
  files: [file('1', 'a.jpg', 1000), file('2', 'b.jpg', 1000)],
  totalSize: 2000,
  status: status,
  received: received,
  interrupted: interrupted,
);

OutgoingTransfer outgoing(
  SendStatus status, {
  Map<String, int> sent = const {},
  Set<String> reconnecting = const {},
}) => OutgoingTransfer(
  id: 1,
  device: phone(),
  paths: const ['/tmp/photo.jpg'],
  status: status,
  files: [file('1', 'photo.jpg', 4000)],
  totalSize: 4000,
  sent: sent,
  reconnecting: reconnecting,
);

NodeEvent offerEvent({String sender = 'Pixel'}) => NodeEvent.incomingOffer(
  session: 's1',
  fingerprint: phoneFingerprint,
  senderName: sender,
  senderKind: DeviceKind.phone,
  verificationCode: 'QWER5678TYUI',
  files: [file('1', 'a.jpg', 1000), file('2', 'b.jpg', 1000)],
  totalSize: BigInt.from(2000),
  enoughSpace: true,
  ampleSpace: true,
);

void main() {
  group('noticeName', () {
    test('drops control and invisible formatting characters', () {
      // U+202E (right-to-left override) could make "exe.jpg" read as "gpj.exe".
      expect(noticeName(en, 'Evil\u202Egpj.exe'), 'Evilgpj.exe');
      expect(noticeName(en, 'Line\nbreak\r\tname'), 'Line break name');
      expect(noticeName(en, 'zero\u200Bwidth\u2066x\u2069'), 'zerowidthx');
      expect(noticeName(en, 'a\u0000b\u007Fc'), 'abc');
    });

    test('caps the length', () {
      final long = 'x' * 500;
      final name = noticeName(en, long);
      expect(name.runes.length, 40);
      expect(name.endsWith('\u2026'), isTrue);
      expect(noticeName(en, '😀' * 50).runes.length, 40);
    });

    test('names an empty or invisible name', () {
      expect(noticeName(en, ''), 'A nearby device');
      expect(noticeName(en, '\u202E\u200B  '), 'A nearby device');
    });
  });

  group('describeTransfers', () {
    test('is null with nothing running, and for an offer not answered yet', () {
      expect(describeTransfers(en, null, null), isNull);
      expect(
        describeTransfers(en, incoming(status: IncomingStatus.asking), null),
        isNull,
      );
      expect(
        describeTransfers(
          en,
          incoming(status: IncomingStatus.finished),
          outgoing(SendStatus.done),
        ),
        isNull,
      );
      expect(describeTransfers(en, null, outgoing(SendStatus.failed)), isNull);
      expect(
        describeTransfers(en, null, outgoing(SendStatus.cancelled)),
        isNull,
      );
    });

    test('shows receiving progress', () {
      expect(
        describeTransfers(en, incoming(received: {'1': 1000, '2': 500}), null),
        const TransferNotice(
          title: 'Receiving from Pixel',
          text: '2 files · 75%',
          percent: 75,
        ),
      );
    });

    test('follows a send from connecting to sending', () {
      expect(
        describeTransfers(en, null, outgoing(SendStatus.connecting)),
        const TransferNotice(title: 'Connecting to Pixel', text: '1 file'),
      );
      expect(
        describeTransfers(en, null, outgoing(SendStatus.waiting)),
        const TransferNotice(
          title: 'Waiting for Pixel to accept',
          text: '1 file',
        ),
      );
      expect(
        describeTransfers(
          en,
          null,
          outgoing(SendStatus.sending, sent: {'1': 1000}),
        ),
        const TransferNotice(
          title: 'Sending to Pixel',
          text: '1 file · 25%',
          percent: 25,
        ),
      );
    });

    test('keeps the service running while a connection comes back', () {
      expect(
        describeTransfers(
          en,
          incoming(received: {'1': 500}, interrupted: {'1'}),
          null,
        ),
        const TransferNotice(
          title: 'Waiting for Pixel to reconnect',
          text: '2 files · 25%',
          percent: 25,
        ),
      );
      expect(
        describeTransfers(
          en,
          null,
          outgoing(SendStatus.sending, sent: {'1': 1000}, reconnecting: {'1'}),
        ),
        const TransferNotice(
          title: 'Reconnecting to Pixel',
          text: '1 file · 25%',
          percent: 25,
        ),
      );
    });

    test('combines a send and a receive', () {
      expect(
        describeTransfers(
          en,
          incoming(received: {'1': 1000}),
          outgoing(SendStatus.sending, sent: {'1': 2000}),
        ),
        const TransferNotice(
          title: 'Sending and receiving files',
          text: '2 files in, 1 file out',
          percent: 50,
        ),
      );
    });

    test('cleans the sender name', () {
      final notice = describeTransfers(
        en,
        incoming(sender: 'Pixel\u202E\nfake'),
        null,
      );
      expect(notice!.title, 'Receiving from Pixel fake');
    });
  });

  group('describeOffer', () {
    test('only for an offer waiting for an answer', () {
      expect(describeOffer(en, null), isNull);
      expect(describeOffer(en, incoming()), isNull);
      final offer = describeOffer(en, incoming(status: IncomingStatus.asking))!;
      expect(offer.session, 's1');
      expect(offer.title, 'Pixel wants to send you files');
    });

    test('never shows the verification code', () {
      // Accepting needs the code, which must only be compared inside the app.
      final offer = describeOffer(en, incoming(status: IncomingStatus.asking))!;
      for (final text in [offer.title, offer.text]) {
        expect(text, isNot(contains('QWER')));
        expect(text, isNot(contains('5678')));
      }
    });
  });

  group('BackgroundTransferController', () {
    testWidgets(
      'throttles updates but sends title changes and the last state',
      (tester) async {
        final host = FakeHost();
        var now = DateTime(2026);
        final controller = BackgroundTransferController(host, clock: () => now);
        const sending1 = TransferNotice(title: 'Sending to Pixel', text: '1%');
        controller.onTransfers(sending1);
        await tester.pump();
        expect(host.calls, ['permission', 'start']);

        for (var i = 2; i <= 20; i++) {
          now = now.add(const Duration(milliseconds: 10));
          controller.onTransfers(
            TransferNotice(title: 'Sending to Pixel', text: '$i%'),
          );
        }
        await tester.pump();
        expect(host.calls, ['permission', 'start'], reason: 'throttled');

        await tester.pump(const Duration(seconds: 1));
        expect(host.calls, ['permission', 'start', 'update']);
        expect(host.notices.last.text, '20%', reason: 'the latest state wins');

        controller.onTransfers(const TransferNotice(title: 'Other', text: 'x'));
        await tester.pump();
        expect(
          host.calls.last,
          'update',
          reason: 'a new title goes out at once',
        );

        controller.onTransfers(null);
        await tester.pump();
        expect(host.calls.last, 'stop');
        controller.dispose();
        expect(host.calls.where((c) => c == 'stop'), hasLength(1));
      },
    );

    testWidgets('retries a refused start instead of updating', (tester) async {
      final host = FakeHost()..startResult = false;
      var now = DateTime(2026);
      final controller = BackgroundTransferController(host, clock: () => now);
      controller.onTransfers(const TransferNotice(title: 'A', text: '1'));
      await tester.pump();
      host.startResult = true;
      now = now.add(const Duration(seconds: 2));
      controller.onTransfers(const TransferNotice(title: 'A', text: '2'));
      await tester.pump();
      now = now.add(const Duration(seconds: 2));
      controller.onTransfers(const TransferNotice(title: 'A', text: '3'));
      await tester.pump();
      expect(host.calls, ['permission', 'start', 'start', 'update']);
      controller.dispose();
    });

    testWidgets('says once that the app must be open for files nobody was '
        'asked about', (tester) async {
      final host = FakeHost()..startResult = false;
      var now = DateTime(2026);
      final controller = BackgroundTransferController(host, clock: () => now);
      Future<void> update(IncomingTransfer? t) async {
        now = now.add(const Duration(seconds: 2));
        controller
          ..onUnprotected(describeUnprotected(en, t))
          ..onTransfers(describeOngoing(en, t, const []));
        await tester.pump();
      }

      // Accepted by hand: the app was on screen, and the notice is not about that.
      await update(incoming());
      expect(host.offers, isEmpty);
      await update(null);

      final automatic = incoming().copyWith(autoAccepted: true);
      await update(automatic);
      await update(automatic.copyWith(received: {'1': 500}));
      expect(host.offers, [
        (title: 'Receiving from Pixel', text: en.noticeOpenToKeepReceiving),
      ]);
      await update(null);
      expect(host.calls, contains('cancelOffer'));

      host
        ..startResult = true
        ..offers.clear();
      await update(automatic);
      expect(host.offers, isEmpty, reason: 'Android let the service start');
      controller.dispose();
    });

    testWidgets('asks for the notification permission once', (tester) async {
      final host = FakeHost();
      final controller = BackgroundTransferController(host);
      for (var i = 0; i < 3; i++) {
        controller
          ..onTransfers(const TransferNotice(title: 'A', text: '1'))
          ..onTransfers(null);
      }
      await tester.pump();
      expect(host.calls.where((c) => c == 'permission'), hasLength(1));
      expect(host.calls.where((c) => c == 'start'), hasLength(3));
      expect(host.calls.where((c) => c == 'stop'), hasLength(3));
    });
  });

  testWidgets('Settings says whether Android shows notifications', (
    tester,
  ) async {
    final host = FakeHost()..allowed = false;
    await pumpApp(
      tester,
      overrides: [backgroundHostProvider.overrideWithValue(host)],
    );
    await tester.tap(find.byTooltip('Settings'));
    await settle(tester);
    final row = find.byKey(const Key('android-notifications'));
    await tapVisible(tester, row);
    expect(host.calls, ['settings']);
    expect(find.text(en.notificationsAndroidOff), findsOneWidget);

    host.allowed = true;
    tester.binding
      ..handleAppLifecycleStateChanged(AppLifecycleState.inactive)
      ..handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await settle(tester);
    expect(find.text(en.notificationsAndroidHelp), findsOneWidget);
  });

  group('BackgroundTransfers widget', () {
    Future<(FakeBackend, FakeHost, ProviderContainer)> pump(
      WidgetTester tester,
    ) async {
      final backend = FakeBackend(fingerprint: myFingerprint);
      final host = FakeHost();
      final container = ProviderContainer(
        overrides: [
          backendProvider.overrideWithValue(backend),
          backgroundHostProvider.overrideWithValue(host),
        ],
      );
      addTearDown(container.dispose);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const BackgroundTransfers(child: SizedBox()),
        ),
      );
      return (backend, host, container);
    }

    testWidgets('an offer, accepted, received and finished', (tester) async {
      final (backend, host, container) = await pump(tester);
      expect(host.calls, isEmpty, reason: 'nothing runs while idle');

      backend.emit(offerEvent());
      await tester.pump();
      expect(host.calls, ['offer']);
      expect(host.offers.single.title, 'Pixel wants to send you files');

      container.read(incomingProvider.notifier).accept('s1');
      await tester.pump();
      expect(host.calls, ['offer', 'cancelOffer', 'permission', 'start']);
      expect(host.notices.last.title, 'Receiving from Pixel');

      backend
        ..emit(
          const NodeEvent.fileReceived(
            session: 's1',
            fileId: '1',
            path: '/storage/emulated/0/Download/Way2Go/a.jpg',
            alreadyThere: false,
          ),
        )
        ..emit(
          const NodeEvent.fileReceived(
            session: 's1',
            fileId: '2',
            path: '/storage/emulated/0/Download/Way2Go/b.jpg',
            alreadyThere: false,
          ),
        )
        ..emit(const NodeEvent.incomingFinished(session: 's1'));
      await tester.pump();
      expect(host.scanned, [
        '/storage/emulated/0/Download/Way2Go/a.jpg',
        '/storage/emulated/0/Download/Way2Go/b.jpg',
      ], reason: 'each file is indexed once');
      expect(host.calls.skip(4), [
        'finished',
        'stop',
      ], reason: 'announced once, while the service still keeps the app awake');
      expect(host.finished.single, (
        title: 'Received 2 files',
        text: 'From Pixel',
      ));

      await tester.pumpWidget(const SizedBox());
      expect(host.calls.where((c) => c == 'stop'), hasLength(1));
    });

    testWidgets('a declined offer only shows and removes the notification', (
      tester,
    ) async {
      final (backend, host, container) = await pump(tester);
      backend.emit(offerEvent());
      await tester.pump();
      container.read(incomingProvider.notifier).decline('s1');
      await tester.pump();
      expect(host.calls, ['offer', 'cancelOffer']);
    });

    testWidgets('the service keeps running while a send reconnects', (
      tester,
    ) async {
      final (backend, host, container) = await pump(tester);
      container.read(sendQueueProvider.notifier).add(phone(), const [
        '/tmp/photo.jpg',
      ]);
      final id = backend.sendCalls.single.id;
      backend
        ..update(id, const SendUpdate.accepted())
        ..update(id, const SendUpdate.reconnecting(fileId: '1', attempt: 1));
      await tester.pump();
      expect(host.calls, isNot(contains('stop')));
      expect(host.notices.last.title, 'Reconnecting to Pixel');

      backend.update(
        id,
        SendUpdate.progress(
          fileId: '1',
          sent: BigInt.from(1),
          size: BigInt.from(4000),
        ),
      );
      await tester.pump();
      expect(host.calls, isNot(contains('stop')));
      expect(host.notices.last.title, 'Sending to Pixel');
    });

    testWidgets('a failed send stops the service', (tester) async {
      final (backend, host, container) = await pump(tester);
      container.read(sendQueueProvider.notifier).add(phone(), const [
        '/tmp/photo.jpg',
      ]);
      await tester.pump();
      expect(host.calls, ['permission', 'start']);
      expect(host.notices.single.title, 'Connecting to Pixel');

      backend.update(
        backend.sendCalls.single.id,
        const SendUpdate.failed(
          reason: SendFailure.unreachable,
          message: 'no route',
        ),
      );
      await tester.pump();
      expect(host.calls.last, 'stop');
      expect(host.finished.single.title, 'The files were not sent to Pixel');
    });

    testWidgets('a cancelled send is not announced', (tester) async {
      final (_, host, container) = await pump(tester);
      final queue = container.read(sendQueueProvider.notifier);
      final id = queue.add(phone(), const ['/tmp/photo.jpg']);
      queue.cancel(id);
      await tester.pump();
      expect(host.calls, ['permission', 'start', 'stop']);
    });
  });
}
