import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:way2go/src/l10n.dart';
import 'package:way2go/src/network_help.dart';
import 'package:way2go/src/rust/api/network.dart'
    show WindowsFirewall, WindowsSettingsPage;
import 'package:way2go/src/rust/api/types.dart';
import 'package:way2go/src/state/outgoing.dart';
import 'package:way2go/src/state/providers.dart';

import 'fake_backend.dart';
import 'helpers.dart' show en, wifi;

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

const publicWifi = NetworkStatus(
  interfaces: [wifi],
  windowsFirewall: WindowsFirewall.publicNetwork,
);

/// The portable exe on a phone hotspot, after the Windows prompt was cancelled.
const blockedOnHotspot = NetworkStatus(
  interfaces: [wifi],
  windowsFirewall: WindowsFirewall.blocksOnPublic,
);
const privateWifi = NetworkStatus(
  interfaces: [wifi],
  windowsFirewall: WindowsFirewall.allows,
);
const offline = NetworkStatus(interfaces: []);

final laptop = NearbyDevice(
  fingerprint: 'bb' * 32,
  name: 'Laptop',
  kind: DeviceKind.desktop,
  ip: '192.168.43.20',
  port: 52020,
);

String text(NetworkHint hint) => networkHintText(en, hint);

Future<(FakeBackend, ProviderContainer)> pumpHints(
  WidgetTester tester,
  FakeNetwork network, {
  Duration? isolationDelay = const Duration(seconds: 20),
  WindowsSettingsOpener? openSettings,
}) async {
  final backend = FakeBackend();
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        backendProvider.overrideWithValue(backend),
        autoScanDelayProvider.overrideWithValue(null),
        networkStatusReaderProvider.overrideWithValue(network.read),
        isolationHintDelayProvider.overrideWithValue(isolationDelay),
        if (openSettings != null)
          windowsSettingsOpenerProvider.overrideWithValue(openSettings),
      ],
      child: const MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(body: NetworkHints()),
      ),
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

    test('each firewall problem gets its own hint', () {
      List<NetworkHint> hints(
        WindowsFirewall? firewall, {
        int interfaces = 1,
      }) => chooseNetworkHints(
        status: NetworkStatus(
          interfaces: List.filled(interfaces, wifi),
          windowsFirewall: firewall,
        ),
        quietTooLong: false,
        sendCouldNotConnect: false,
      );
      expect(hints(null), isEmpty);
      expect(hints(WindowsFirewall.allows), isEmpty);
      expect(hints(WindowsFirewall.blocksOnPublic), [
        NetworkHint.firewallPublic,
      ]);
      expect(hints(WindowsFirewall.blocksOnPrivate), [
        NetworkHint.firewallPrivate,
      ]);
      expect(hints(WindowsFirewall.blocksOnDomain), [
        NetworkHint.firewallDomain,
      ]);
      expect(hints(WindowsFirewall.blocksEverything), [
        NetworkHint.firewallBlocksEverything,
      ]);
      // Offline, the firewall is not the problem.
      expect(hints(WindowsFirewall.blocksOnPublic, interfaces: 0), [
        NetworkHint.noNetwork,
      ]);
    });

    test('the steps name the box to tick for the network in use', () {
      String steps(NetworkHint hint) => networkHintSteps(en, hint).join('\n');
      expect(steps(NetworkHint.firewallPublic), contains('its Public box'));
      expect(steps(NetworkHint.firewallPrivate), contains('its Private box'));
      expect(steps(NetworkHint.windowsPublic), contains('Private network'));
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

    testWidgets('shows how to allow Way2Go until the firewall does', (
      tester,
    ) async {
      final opened = <WindowsSettingsPage>[];
      final network = FakeNetwork()..status = blockedOnHotspot;
      await pumpHints(
        tester,
        network,
        isolationDelay: null,
        openSettings: (page) async {
          opened.add(page);
          return true;
        },
      );
      expect(find.text(text(NetworkHint.firewallPublic)), findsOneWidget);
      expect(find.textContaining('its Public box'), findsOneWidget);
      expect(find.byTooltip('Hide this tip'), findsNothing);

      await tester.tap(find.text('Open Windows Security'));
      await tester.pump();
      expect(opened, [WindowsSettingsPage.windowsSecurity]);
      expect(find.byType(SnackBar), findsNothing);

      network.status = privateWifi;
      await tester.pump(networkRecheckInterval);
      await tester.pump();
      expect(find.byType(NetworkHintCard), findsNothing);
    });

    testWidgets('says so when Windows Settings does not open', (tester) async {
      for (final open in <WindowsSettingsOpener>[
        (_) async => false,
        (_) async => throw StateError('no native library'),
      ]) {
        await pumpHints(
          tester,
          FakeNetwork()..status = publicWifi,
          isolationDelay: null,
          openSettings: open,
        );
        await tester.tap(find.text('Open network settings'));
        await tester.pump();
        expect(find.textContaining('Could not open Settings'), findsOneWidget);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
      }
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
      container.read(sendQueueProvider.notifier).add(laptop, ['/tmp/a']);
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
