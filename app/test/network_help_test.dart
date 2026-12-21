import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:way2go/src/network_help.dart';
import 'package:way2go/src/rust/api/types.dart';
import 'package:way2go/src/state/outgoing.dart';
import 'package:way2go/src/state/providers.dart';

import 'fake_backend.dart';

/// Answers whatever `status` holds when asked; counts the reads.
class FakeNetwork {
  NetworkStatus? status;
  Object? error;
  int reads = 0;

  Future<NetworkStatus?> read() async {
    reads++;
    if (error != null) throw error!;
    return status;
  }
}

const publicWifi = NetworkStatus(realInterfaces: 1, windowsPublicNetwork: true);
const privateWifi = NetworkStatus(
  realInterfaces: 1,
  windowsPublicNetwork: false,
);
const offline = NetworkStatus(realInterfaces: 0);

final laptop = NearbyDevice(
  fingerprint: 'bb' * 32,
  name: 'Laptop',
  kind: DeviceKind.desktop,
  ip: '192.168.43.20',
  port: 52020,
);

String text(NetworkHint hint) => networkHintText(hint);

Future<(FakeBackend, ProviderContainer)> pumpHints(
  WidgetTester tester,
  FakeNetwork network, {
  Duration? isolationDelay = const Duration(seconds: 20),
}) async {
  final backend = FakeBackend();
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        backendProvider.overrideWithValue(backend),
        autoScanDelayProvider.overrideWithValue(null),
        networkStatusReaderProvider.overrideWithValue(network.read),
        isolationHintDelayProvider.overrideWithValue(isolationDelay),
      ],
      child: const MaterialApp(home: Scaffold(body: NetworkHints())),
    ),
  );
  await tester.pump();
  final container = ProviderScope.containerOf(
    tester.element(find.byType(NetworkHints)),
  );
  return (backend, container);
}

void main() {
  group('chooseNetworkHints', () {
    test('shows nothing when all is well', () {
      expect(
        chooseNetworkHints(
          status: privateWifi,
          quietTooLong: false,
          sendCouldNotConnect: false,
        ),
        isEmpty,
      );
      expect(
        chooseNetworkHints(quietTooLong: false, sendCouldNotConnect: false),
        isEmpty,
      );
    });

    test('Public network comes first and adds to other hints', () {
      expect(
        chooseNetworkHints(
          status: publicWifi,
          quietTooLong: true,
          sendCouldNotConnect: false,
        ),
        [NetworkHint.windowsPublic, NetworkHint.clientIsolation],
      );
    });

    test('a failed connection replaces the generic isolation hint', () {
      expect(
        chooseNetworkHints(
          status: privateWifi,
          quietTooLong: true,
          sendCouldNotConnect: true,
        ),
        [NetworkHint.couldNotConnect],
      );
    });

    test('no network at all is not blamed on isolation', () {
      expect(
        chooseNetworkHints(
          status: offline,
          quietTooLong: true,
          sendCouldNotConnect: true,
        ),
        [NetworkHint.noNetwork],
      );
    });

    test('isolation is only ever suggested, never asserted', () {
      expect(text(NetworkHint.clientIsolation), contains('may block'));
      expect(text(NetworkHint.couldNotConnect), contains('may block'));
      expect(text(NetworkHint.windowsPublic), contains('Private'));
    });
  });

  group('sendCouldNotConnect', () {
    OutgoingTransfer transfer({
      SendStatus status = SendStatus.failed,
      SendFailure? failure = SendFailure.unreachable,
      String? code,
    }) => OutgoingTransfer(
      id: 1,
      device: laptop,
      paths: const ['/tmp/a'],
      status: status,
      failure: failure,
      verificationCode: code,
    );

    test('only for unreachable before the secure channel came up', () {
      expect(sendCouldNotConnect(transfer()), isTrue);
      expect(sendCouldNotConnect(null), isFalse);
      // Dropped mid-transfer: the network did let the devices meet.
      expect(sendCouldNotConnect(transfer(code: 'ABCD1234EFGH')), isFalse);
      expect(
        sendCouldNotConnect(transfer(failure: SendFailure.declined)),
        isFalse,
      );
      expect(
        sendCouldNotConnect(transfer(status: SendStatus.sending)),
        isFalse,
      );
    });
  });

  group('NetworkHints', () {
    testWidgets('shows the Public network hint until the network is Private', (
      tester,
    ) async {
      final network = FakeNetwork()..status = publicWifi;
      await pumpHints(tester, network, isolationDelay: null);
      expect(find.text(text(NetworkHint.windowsPublic)), findsOneWidget);
      // It cannot be hidden: receiving really is broken.
      expect(find.byTooltip('Hide this tip'), findsNothing);

      network.status = privateWifi;
      await tester.pump(networkRecheckInterval);
      await tester.pump();
      expect(find.text(text(NetworkHint.windowsPublic)), findsNothing);
      expect(network.reads, greaterThanOrEqualTo(2));
    });

    testWidgets('suggests client isolation after a quiet while', (
      tester,
    ) async {
      final network = FakeNetwork()..status = privateWifi;
      final (backend, _) = await pumpHints(tester, network);
      final hint = find.text(text(NetworkHint.clientIsolation));
      expect(hint, findsNothing);

      await tester.pump(const Duration(seconds: 19));
      expect(hint, findsNothing);
      await tester.pump(const Duration(seconds: 2));
      expect(hint, findsOneWidget);

      // A device turning up proves the network lets devices meet.
      backend.emit(NodeEvent.deviceFound(device: laptop));
      await tester.pump();
      await tester.pump();
      expect(hint, findsNothing);
    });

    testWidgets('the isolation hint can be hidden', (tester) async {
      await pumpHints(tester, FakeNetwork());
      await tester.pump(const Duration(seconds: 21));
      expect(find.text(text(NetworkHint.clientIsolation)), findsOneWidget);
      await tester.tap(find.byTooltip('Hide this tip'));
      await tester.pump();
      expect(find.text(text(NetworkHint.clientIsolation)), findsNothing);
    });

    testWidgets('explains a send that could not connect', (tester) async {
      final (backend, container) = await pumpHints(tester, FakeNetwork());
      container.read(outgoingProvider.notifier).start(laptop, ['/tmp/a']);
      final id = backend.sendCalls.last.id;
      backend.update(
        id,
        const SendUpdate.failed(
          reason: SendFailure.unreachable,
          message: 'connect timed out',
        ),
      );
      await tester.pump();
      await tester.pump();
      expect(find.text(text(NetworkHint.couldNotConnect)), findsOneWidget);
    });

    testWidgets('says so when there is no network at all', (tester) async {
      await pumpHints(tester, FakeNetwork()..status = offline);
      await tester.pump(const Duration(seconds: 30));
      expect(find.text(text(NetworkHint.noNetwork)), findsOneWidget);
      expect(find.text(text(NetworkHint.clientIsolation)), findsNothing);
    });

    testWidgets('a failing diagnostic shows no network hints', (tester) async {
      final network = FakeNetwork()..error = StateError('no native library');
      await pumpHints(tester, network, isolationDelay: null);
      expect(find.byType(NetworkHintCard), findsNothing);
      expect(tester.takeException(), isNull);
    });
  });
}
