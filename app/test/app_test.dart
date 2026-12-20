import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:way2go/main.dart';
import 'package:way2go/src/identity_store.dart';
import 'package:way2go/src/rust/api/types.dart';
import 'package:way2go/src/screens/pairing_screen.dart';
import 'package:way2go/src/send_flow.dart';
import 'package:way2go/src/state/providers.dart';

import 'fake_backend.dart';

const myFingerprint =
    '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef';
final phoneFingerprint = 'aa' * 32;

NearbyDevice phone({String ip = '192.168.1.30'}) => NearbyDevice(
  fingerprint: phoneFingerprint,
  name: 'Pixel',
  kind: DeviceKind.phone,
  ip: ip,
  port: 52020,
);

TransferFile file(String id, String name, int size) =>
    TransferFile(id: id, name: name, size: BigInt.from(size));

Future<FakeBackend> pumpApp(
  WidgetTester tester, {
  List<String>? pick = const ['/tmp/photo.jpg'],
}) async {
  final backend = FakeBackend();
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        backendProvider.overrideWithValue(backend),
        thisDeviceProvider.overrideWithValue(
          const DeviceInfo(name: 'Test PC', fingerprint: myFingerprint),
        ),
        saveDirProvider.overrideWithValue(r'C:\Users\me\Downloads\Way2Go'),
        cryptoSummaryProvider.overrideWithValue('w2g-pq1: test'),
        autoScanDelayProvider.overrideWithValue(null),
        canScanProvider.overrideWithValue(false),
        pathPickerProvider.overrideWithValue((_) async => pick),
      ],
      child: const Way2GoApp(),
    ),
  );
  return backend;
}

/// Lets stream events arrive, widgets rebuild and route transitions finish. Not
/// `pumpAndSettle`, because the send screen's progress bar never settles.
Future<void> settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 500));
  await tester.pump(const Duration(milliseconds: 500));
}

void main() {
  testWidgets('home shows this device and an empty list', (tester) async {
    await pumpApp(tester);
    expect(find.text('Test PC'), findsOneWidget);
    expect(
      find.text('0123 4567 89AB CDEF 0123 4567 89AB CDEF'),
      findsOneWidget,
    );
    expect(find.text('No devices found yet'), findsOneWidget);
    expect(find.text(r'C:\Users\me\Downloads\Way2Go'), findsOneWidget);
  });

  testWidgets('discovered devices come and go', (tester) async {
    final backend = await pumpApp(tester);
    backend.emit(NodeEvent.deviceFound(device: phone()));
    await settle(tester);
    expect(find.text('Pixel'), findsOneWidget);
    expect(find.text('192.168.1.30 · AAAA AAAA'), findsOneWidget);

    backend.emit(NodeEvent.deviceLost(fingerprint: phoneFingerprint));
    await settle(tester);
    expect(find.text('Pixel'), findsNothing);
  });

  testWidgets('scanning adds devices that multicast missed', (tester) async {
    final backend = await pumpApp(tester);
    backend.scanResult = [phone()];
    await tester.tap(find.byTooltip('Scan the network'));
    await settle(tester);
    expect(backend.scans, 1);
    expect(find.text('Pixel'), findsOneWidget);
  });

  testWidgets('sending shows the code, progress and the result', (
    tester,
  ) async {
    final backend = await pumpApp(tester);
    backend.emit(NodeEvent.deviceFound(device: phone()));
    await settle(tester);
    await tester.tap(find.text('Pixel'));
    await settle(tester);

    final call = backend.sendCalls.single;
    expect(call.paths, ['/tmp/photo.jpg']);
    expect(call.target.ip, '192.168.1.30');
    expect(call.target.fingerprint, phoneFingerprint);

    backend.update(
      call.id,
      SendUpdate.prepared(
        files: [file('1', 'photo.jpg', 2048)],
        totalSize: BigInt.from(2048),
      ),
    );
    backend.update(
      call.id,
      SendUpdate.connected(
        fingerprint: phoneFingerprint,
        verificationCode: 'ABCD1234WXYZ',
      ),
    );
    await settle(tester);
    expect(find.text('Waiting for Pixel to accept…'), findsOneWidget);
    expect(find.text('ABCD 1234 WXYZ'), findsOneWidget);

    backend.update(call.id, const SendUpdate.accepted());
    backend.update(
      call.id,
      SendUpdate.progress(
        fileId: '1',
        sent: BigInt.from(1024),
        size: BigInt.from(2048),
      ),
    );
    await settle(tester);
    expect(find.text('Sending…'), findsOneWidget);
    expect(find.textContaining('1 KB of 2 KB'), findsOneWidget);

    backend.update(call.id, const SendUpdate.fileSent(fileId: '1'));
    backend.update(call.id, const SendUpdate.done());
    await settle(tester);
    expect(find.text('Sent 1 file (2 KB)'), findsOneWidget);

    await tester.tap(find.text('Done'));
    await settle(tester);
    expect(find.text('Send to'), findsOneWidget);
  });

  testWidgets('cancelling a send tells the core', (tester) async {
    final backend = await pumpApp(tester);
    backend.emit(NodeEvent.deviceFound(device: phone()));
    await settle(tester);
    await tester.tap(find.text('Pixel'));
    await settle(tester);
    await tester.tap(find.text('Cancel transfer'));
    await settle(tester);
    expect(backend.cancelledSends, [backend.sendCalls.single.id]);
    expect(find.text('Transfer cancelled'), findsOneWidget);
  });

  testWidgets('a receiver with a PIN asks for it and retries', (tester) async {
    final backend = await pumpApp(tester);
    backend.emit(NodeEvent.deviceFound(device: phone()));
    await settle(tester);
    await tester.tap(find.text('Pixel'));
    await settle(tester);
    backend.update(
      backend.sendCalls.single.id,
      const SendUpdate.failed(reason: SendFailure.pinRequired, message: 'pin'),
    );
    await settle(tester);
    expect(find.textContaining('needs a PIN'), findsOneWidget);

    await tester.tap(find.text('Enter PIN'));
    await settle(tester);
    await tester.enterText(find.byType(TextField), '4321');
    await tester.tap(find.text('Send with PIN'));
    await settle(tester);
    expect(backend.sendCalls, hasLength(2));
    expect(backend.sendCalls.last.pin, '4321');
  });

  testWidgets('picking nothing sends nothing', (tester) async {
    final backend = await pumpApp(tester, pick: null);
    backend.emit(NodeEvent.deviceFound(device: phone()));
    await settle(tester);
    await tester.tap(find.text('Pixel'));
    await settle(tester);
    expect(backend.sendCalls, isEmpty);
    expect(find.text('Send to'), findsOneWidget);
  });

  group('receiving', () {
    NodeEvent offer() => NodeEvent.incomingOffer(
      session: 's1',
      fingerprint: phoneFingerprint,
      senderName: 'Pixel',
      senderKind: DeviceKind.phone,
      verificationCode: 'QWER5678TYUI',
      files: [file('1', 'a.jpg', 1024), file('2', 'b.jpg', 1024)],
      totalSize: BigInt.from(2048),
    );

    testWidgets('an offer opens the prompt; accepting shows progress', (
      tester,
    ) async {
      final backend = await pumpApp(tester);
      backend.emit(offer());
      await settle(tester);
      expect(
        find.text('Pixel wants to send you 2 files (2 KB)'),
        findsOneWidget,
      );
      expect(find.text('QWER 5678 TYUI'), findsOneWidget);

      await tester.tap(find.text('Accept'));
      await settle(tester);
      expect(backend.responses, [('s1', true)]);

      backend.emit(
        NodeEvent.incomingProgress(
          session: 's1',
          fileId: '1',
          received: BigInt.from(1024),
          size: BigInt.from(1024),
        ),
      );
      await settle(tester);
      expect(find.text('Receiving 2 files (2 KB)'), findsOneWidget);

      backend
        ..emit(
          const NodeEvent.fileReceived(
            session: 's1',
            fileId: '1',
            path: '/in/a.jpg',
          ),
        )
        ..emit(
          const NodeEvent.fileReceived(
            session: 's1',
            fileId: '2',
            path: '/in/b.jpg',
          ),
        )
        ..emit(const NodeEvent.incomingFinished(session: 's1'));
      await settle(tester);
      expect(find.text('Received 2 files (2 KB)'), findsOneWidget);
      expect(find.text('Saved in'), findsOneWidget);

      await tester.tap(find.text('Done'));
      await settle(tester);
      expect(find.text('Send to'), findsOneWidget);
    });

    testWidgets('declining answers no and closes', (tester) async {
      final backend = await pumpApp(tester);
      backend.emit(offer());
      await settle(tester);
      await tester.tap(find.text('Decline'));
      await settle(tester);
      expect(backend.responses, [('s1', false)]);
      expect(find.text('Send to'), findsOneWidget);
    });

    testWidgets('the sender giving up is shown', (tester) async {
      final backend = await pumpApp(tester);
      backend.emit(offer());
      await settle(tester);
      backend.emit(
        const NodeEvent.incomingCancelled(session: 's1', byPeer: true),
      );
      await settle(tester);
      expect(find.text('Pixel cancelled the transfer'), findsOneWidget);
    });
  });

  group('pairing', () {
    testWidgets('shows a QR code with this device\'s link', (tester) async {
      final backend = await pumpApp(tester);
      backend.links = [
        PairingLink(
          interfaceName: 'Wi-Fi',
          ip: '192.168.1.20',
          link: 'way2go://192.168.1.20:52020/$myFingerprint',
        ),
      ];
      await tester.tap(find.byTooltip('Pair with a QR code'));
      await settle(tester);
      expect(find.byKey(const Key('pairing-qr')), findsOneWidget);
      expect(find.text('192.168.1.20'), findsOneWidget);
    });

    testWidgets('a pasted link finds the device and sends to it', (
      tester,
    ) async {
      final backend = await pumpApp(tester);
      final link = 'way2go://192.168.1.30:52020/$phoneFingerprint';
      backend.lookups[link] = phone();
      await tester.tap(find.byTooltip('Pair with a QR code'));
      await settle(tester);
      await tester.tap(find.text('Scan a code'));
      await settle(tester);
      await tester.enterText(find.byType(TextField), link);
      await tester.tap(find.text('Connect'));
      await settle(tester);
      expect(backend.sendCalls.single.target.fingerprint, phoneFingerprint);
      expect(find.text('Send to Pixel'), findsOneWidget);
    });

    testWidgets('a different device at the address is refused', (tester) async {
      final backend = await pumpApp(tester);
      final link = 'way2go://192.168.1.30:52020/${'bb' * 32}';
      backend.lookups[link] = phone();
      await tester.tap(find.byTooltip('Pair with a QR code'));
      await settle(tester);
      await tester.tap(find.text('Scan a code'));
      await settle(tester);
      await tester.enterText(find.byType(TextField), link);
      await tester.tap(find.text('Connect'));
      await settle(tester);
      expect(
        find.textContaining('A different device answered'),
        findsOneWidget,
      );
      expect(backend.sendCalls, isEmpty);
    });
  });

  testWidgets('a typed IP address is looked up', (tester) async {
    final backend = await pumpApp(tester);
    backend.lookups['192.168.1.30'] = phone();
    await tester.tap(find.text('Enter IP address'));
    await settle(tester);

    await tester.enterText(find.byType(TextField), '10.0.0.9');
    await tester.tap(find.text('Connect'));
    await settle(tester);
    expect(find.textContaining('No Way2Go device answered'), findsOneWidget);

    await tester.enterText(find.byType(TextField), '192.168.1.30');
    await tester.tap(find.text('Connect'));
    await settle(tester);
    expect(backend.sendCalls.single.target.ip, '192.168.1.30');
  });
}
