import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:way2go/src/notices.dart';
import 'package:way2go/src/rust/api/types.dart';
import 'package:way2go/src/screens/receive_screen.dart';
import 'package:way2go/src/state/history.dart';
import 'package:way2go/src/state/incoming.dart';
import 'package:way2go/src/state/name_key.dart';
import 'package:way2go/src/state/outgoing.dart';
import 'package:way2go/src/state/trusted.dart';

import 'fake_backend.dart';
import 'helpers.dart';

final laptopFingerprint = 'cc' * 32;

TrustedDevice trustedPixel() => TrustedDevice(
  fingerprint: phoneFingerprint,
  name: 'Pixel',
  kind: DeviceKind.phone,
  verifiedAt: DateTime(2026, 12, 1, 10),
);

NodeEvent verifying(String session, {String name = 'Pixel'}) =>
    NodeEvent.incomingVerifying(
      session: session,
      fingerprint: phoneFingerprint,
      senderName: name,
      senderKind: DeviceKind.phone,
      verificationCode: 'QWER5678TYUI',
    );

NodeEvent offer(
  String session, {
  String name = 'Pixel',
  String? fingerprint,
  bool enoughSpace = true,
}) => NodeEvent.incomingOffer(
  session: session,
  fingerprint: fingerprint ?? phoneFingerprint,
  senderName: name,
  senderKind: DeviceKind.phone,
  verificationCode: 'QWER5678TYUI',
  files: [file('1', 'a.jpg', 1024)],
  totalSize: BigInt.from(1024),
  enoughSpace: enoughSpace,
  ampleSpace: true,
);

ProviderContainer containerOf(WidgetTester tester) =>
    ProviderScope.containerOf(tester.element(find.byType(Scaffold).first));

/// Taps the Pixel in the list and brings the send to the point where the code is compared.
Future<int> startUnverified(WidgetTester tester, FakeBackend backend) async {
  backend.emit(NodeEvent.deviceFound(device: phone()));
  await settle(tester);
  await tester.tap(find.text('Pixel'));
  await settle(tester);
  final id = backend.sendCalls.last.id;
  backend
    ..update(
      id,
      SendUpdate.prepared(
        files: [file('1', 'photo.jpg', 2048)],
        totalSize: BigInt.from(2048),
      ),
    )
    ..update(
      id,
      SendUpdate.confirmCode(
        fingerprint: phoneFingerprint,
        verificationCode: 'ABCD1234WXYZ',
      ),
    );
  await settle(tester);
  return id;
}

void main() {
  group('sending to a device found nearby', () {
    testWidgets('waits for the user to confirm the code', (tester) async {
      final backend = await pumpApp(tester);
      final id = await startUnverified(tester, backend);
      expect(backend.sendCalls.single.target.verified, isFalse);
      expect(find.text('ABCD 1234 WXYZ'), findsOneWidget);
      expect(
        find.textContaining('Compare the code with the one on Pixel'),
        findsOneWidget,
      );
      expect(backend.confirmedSends, isEmpty);

      await tester.tap(find.text('Codes match, send'));
      await settle(tester);
      expect(backend.confirmedSends, [id]);
      expect(find.text('Waiting for Pixel to accept…'), findsOneWidget);
      expect(find.text('Codes match, send'), findsNothing);
    });

    testWidgets('can be cancelled instead', (tester) async {
      final backend = await pumpApp(tester);
      final id = await startUnverified(tester, backend);
      await tester.tap(find.text('Cancel transfer'));
      await settle(tester);
      expect(backend.cancelledSends, [id]);
      expect(backend.confirmedSends, isEmpty);
    });

    testWidgets('a PIN retry does not ask for the code again', (tester) async {
      final backend = await pumpApp(tester);
      final id = await startUnverified(tester, backend);
      await tester.tap(find.text('Codes match, send'));
      await settle(tester);
      backend.update(
        id,
        const SendUpdate.failed(
          reason: SendFailure.pinRequired,
          message: 'pin',
        ),
      );
      await settle(tester);
      await tester.tap(find.text('Enter PIN'));
      await settle(tester);
      await tester.enterText(find.byType(TextField), '4321');
      await tester.tap(find.text('Send with PIN'));
      await settle(tester);
      final retry = backend.sendCalls.last;
      expect(retry.pin, '4321');
      expect(retry.target.verified, isTrue);
      expect(retry.target.fingerprint, phoneFingerprint);
    });

    testWidgets('a retry before the code was confirmed still asks', (
      tester,
    ) async {
      final backend = await pumpApp(tester);
      final id = await startUnverified(tester, backend);
      backend.update(
        id,
        const SendUpdate.failed(
          reason: SendFailure.unreachable,
          message: 'gone',
        ),
      );
      await settle(tester);
      await tester.tap(find.text('Try again'));
      await settle(tester);
      expect(backend.sendCalls.last.target.verified, isFalse);
    });

    testWidgets('one that cannot compare codes points to the QR code', (
      tester,
    ) async {
      final backend = await pumpApp(tester);
      backend.emit(NodeEvent.deviceFound(device: phone()));
      await settle(tester);
      await tester.tap(find.text('Pixel'));
      await settle(tester);
      backend.update(
        backend.sendCalls.single.id,
        const SendUpdate.failed(
          reason: SendFailure.cannotVerify,
          message: 'old',
        ),
      );
      await settle(tester);
      expect(find.textContaining('pair with its QR code'), findsOneWidget);
      expect(find.text('Try again'), findsNothing);
    });
  });

  testWidgets('trusted and scanned devices need no code', (tester) async {
    final backend = await pumpApp(tester, trusted: [trustedPixel()]);
    backend.emit(NodeEvent.deviceFound(device: phone()));
    await settle(tester);
    await tester.tap(find.text('Pixel'));
    await settle(tester);
    expect(backend.sendCalls.single.target.verified, isTrue);

    backend.update(1, const SendUpdate.done());
    await settle(tester);

    final laptop = NearbyDevice(
      fingerprint: laptopFingerprint,
      name: 'Laptop',
      kind: DeviceKind.desktop,
      ip: '192.168.1.40',
      port: 52020,
    );
    containerOf(tester)
        .read(sendQueueProvider.notifier)
        .add(laptop, const ['/tmp/a'], verified: true);
    expect(backend.sendCalls.last.target.verified, isTrue);
    expect(backend.sendCalls.last.target.fingerprint, laptopFingerprint);
  });

  group('receiving while the sender compares codes', () {
    testWidgets('shows the code, then the offer on the same screen', (
      tester,
    ) async {
      final backend = await pumpApp(tester);
      backend.emit(verifying('s1'));
      await settle(tester);
      expect(find.text('Pixel wants to send you something'), findsOneWidget);
      expect(find.text('QWER 5678 TYUI'), findsOneWidget);
      expect(find.text('Accept'), findsNothing);

      backend.emit(offer('s1'));
      await settle(tester);
      expect(find.byType(ReceiveScreen, skipOffstage: false), findsOneWidget);
      await tester.tap(find.text('Accept'));
      await settle(tester);
      expect(backend.responses, [('s1', true)]);
    });

    testWidgets('shows a trusted sender the code too', (tester) async {
      // It may not trust this device back, so its user has a code to compare.
      final backend = await pumpApp(tester, trusted: [trustedPixel()]);
      backend.emit(verifying('s1'));
      await settle(tester);
      expect(find.text('QWER 5678 TYUI'), findsOneWidget);
    });

    testWidgets('declining leaves nothing in the history', (tester) async {
      final backend = await pumpApp(tester);
      backend.emit(verifying('s1'));
      await settle(tester);
      await tester.tap(find.text('Decline'));
      await settle(tester);
      expect(backend.responses, [('s1', false)]);
      expect(find.text('Send to'), findsOneWidget);
      expect(containerOf(tester).read(historyProvider), isEmpty);
    });
  });

  group('the accept screen', () {
    testWidgets('is one screen, whatever arrives', (tester) async {
      final backend = await pumpApp(tester);
      for (final session in ['s1', 's2', 's3']) {
        backend.emit(offer(session));
        await settle(tester);
        backend.emit(
          NodeEvent.incomingCancelled(session: session, byPeer: true),
        );
        await settle(tester);
      }
      expect(find.byType(ReceiveScreen, skipOffstage: false), findsOneWidget);
      await tester.tap(find.text('Done'));
      await settle(tester);
      expect(find.text('Send to'), findsOneWidget);
    });

    testWidgets('does not accept an offer that has only just appeared', (
      tester,
    ) async {
      final backend = await pumpApp(tester);
      backend.emit(offer('s1'));
      await settle(tester);
      backend
        ..emit(const NodeEvent.incomingCancelled(session: 's1', byPeer: true))
        ..emit(offer('s2', name: 'Mallory'));
      await tester.pump();
      await tester.pump();
      expect(find.textContaining('Mallory wants to send'), findsOneWidget);
      await tester.tap(find.text('Accept'));
      await tester.pump();
      expect(backend.responses, isEmpty);

      await settle(tester);
      await tester.tap(find.text('Accept'));
      await settle(tester);
      expect(backend.responses, [('s2', true)]);
    });

    testWidgets('accepts only the offer it was asked about', (tester) async {
      final backend = await pumpApp(tester);
      backend.emit(offer('s2'));
      await settle(tester);
      containerOf(tester).read(incomingProvider.notifier).accept('s1');
      expect(backend.responses, isEmpty);
    });

    testWidgets('says when the files do not fit', (tester) async {
      final backend = await pumpApp(tester);
      backend.emit(offer('s1', enoughSpace: false));
      await settle(tester);
      expect(find.byKey(const Key('no-space')), findsOneWidget);
      expect(find.text('Accept'), findsNothing);
      await tester.tap(find.text('Decline'));
      await settle(tester);
      expect(backend.responses, [('s1', false)]);
    });
  });

  group('an offer while a transfer waits for its sender', () {
    Future<FakeBackend> interrupted(WidgetTester tester) async {
      final backend = await pumpApp(tester);
      backend.emit(offer('old'));
      await settle(tester);
      await tester.tap(find.text('Accept'));
      await settle(tester);
      backend
        ..emit(const NodeEvent.incomingInterrupted(session: 'old', fileId: '1'))
        ..emit(offer('new', name: 'Laptop', fingerprint: laptopFingerprint));
      await settle(tester);
      expect(find.textContaining('Laptop wants to send'), findsOneWidget);
      return backend;
    }

    testWidgets('declined: the waiting transfer is still there', (
      tester,
    ) async {
      final backend = await interrupted(tester);
      final waiting = containerOf(tester).read(incomingProvider);
      expect(
        describeTransfers(en, waiting, null)?.title,
        'Waiting for Pixel to reconnect',
        reason: 'the background service keeps running for it',
      );
      await tester.tap(find.text('Decline'));
      await settle(tester);
      expect(find.text('Waiting for the sender to reconnect…'), findsOneWidget);

      backend
        ..emit(const NodeEvent.incomingResumed(session: 'old', fileId: '1'))
        ..emit(
          const NodeEvent.fileReceived(
            session: 'old',
            fileId: '1',
            path: '/in/a.jpg',
            alreadyThere: false,
          ),
        )
        ..emit(const NodeEvent.incomingFinished(session: 'old'));
      await settle(tester);
      expect(find.text('Received 1 file (1 KB)'), findsOneWidget);
      final outcomes = [
        for (final e in containerOf(tester).read(historyProvider))
          (e.peerName, e.outcome),
      ];
      expect(outcomes, [
        ('Pixel', TransferOutcome.completed),
        ('Laptop', TransferOutcome.declined),
      ]);
    });

    testWidgets('accepted: the waiting transfer ends', (tester) async {
      final backend = await interrupted(tester);
      await tester.tap(find.text('Accept'));
      backend
        ..emit(const NodeEvent.incomingCancelled(session: 'old', byPeer: true))
        ..emit(
          const NodeEvent.fileReceived(
            session: 'new',
            fileId: '1',
            path: '/in/b.jpg',
            alreadyThere: false,
          ),
        )
        ..emit(const NodeEvent.incomingFinished(session: 'new'));
      await settle(tester);
      expect(backend.responses.last, ('new', true));
      await tester.tap(find.text('Done'));
      await settle(tester);
      expect(find.text('Send to'), findsOneWidget);
      final outcomes = [
        for (final e in containerOf(tester).read(historyProvider))
          (e.peerName, e.outcome),
      ];
      expect(outcomes, [
        ('Laptop', TransferOutcome.completed),
        ('Pixel', TransferOutcome.cancelled),
      ]);
    });

    testWidgets('turning receiving off ends both', (tester) async {
      final backend = await interrupted(tester);
      containerOf(tester).read(incomingProvider.notifier).stopAll();
      await settle(tester);
      expect(backend.responses.last, ('new', false));
      expect(backend.cancelledIncoming, ['old']);
    });
  });

  testWidgets('the core is told who may send', (tester) async {
    final backend = await pumpApp(
      tester,
      trusted: [trustedPixel()],
      settings: testSettings.copyWith(onlyTrusted: true),
    );
    final container = containerOf(tester);
    expect(container.read(allowedSendersProvider), [phoneFingerprint]);
    await container.read(trustedProvider.notifier).remove(phoneFingerprint);
    await settle(tester);
    expect(backend.allowedSenders.last, isEmpty);
  });

  group('names that look the same', () {
    test('get the same key', () {
      for (final (a, b) in [
        ('Pixel', 'PIXEL'),
        ('Pixel', 'Рixеl'), // Cyrillic Р and е
        ('Pixel', 'Pixe1'),
        ('Pixel', 'PixeI'), // capital i
        ('Pixel', 'Pi\u200Dxel'),
        ('Pixel', 'Pixel\u3164'),
        ('Pixel', 'Ｐｉｘｅｌ'),
        ('My  PC', 'My\u00A0PC'),
        ('Mum', 'Μum'), // Greek Μ
      ]) {
        expect(nameKey(a), nameKey(b), reason: '$a / $b');
      }
    });

    test('different names keep different keys', () {
      final names = [
        'Pixel', 'Pixel 9', 'Laptop', 'PC', 'Zoë', '客厅', '寝室', 'محمد', //
      ];
      expect(names.map(nameKey).toSet(), hasLength(names.length));
    });

    testWidgets('a look-alike or a nickname is caught', (tester) async {
      await pumpApp(
        tester,
        trusted: [
          TrustedDevice(
            fingerprint: phoneFingerprint,
            name: 'Pixel',
            nickname: 'Dana',
            kind: DeviceKind.phone,
            verifiedAt: DateTime(2026, 12),
          ),
        ],
      );
      final trusted = containerOf(tester).read(trustedProvider.notifier);
      expect(trusted.impersonated(laptopFingerprint, 'Рixel'), isNotNull);
      expect(trusted.impersonated(laptopFingerprint, 'dana'), isNotNull);
      expect(trusted.impersonated(laptopFingerprint, 'Laptop'), isNull);
      expect(trusted.impersonated(phoneFingerprint, 'Pixel'), isNull);
    });
  });
}
