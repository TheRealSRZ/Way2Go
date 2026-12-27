import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:way2go/src/desktop/device_panels.dart';
import 'package:way2go/src/desktop/history_table.dart';
import 'package:way2go/src/desktop/transfers_pane.dart';
import 'package:way2go/src/network_help.dart';
import 'package:way2go/src/rust/api/network.dart';
import 'package:way2go/src/rust/api/types.dart';
import 'package:way2go/src/screens/history_screen.dart';
import 'package:way2go/src/screens/home_screen.dart';
import 'package:way2go/src/state/history.dart';
import 'package:way2go/src/state/outgoing.dart';
import 'package:way2go/src/state/settings.dart';
import 'package:way2go/src/state/updates.dart';

import 'desktop_test.dart' show FakeShell;
import 'fake_backend.dart';
import 'helpers.dart';

HistoryEntry _entry(
  String label, {
  TransferDirection direction = TransferDirection.sent,
  TransferOutcome outcome = TransferOutcome.completed,
  String peer = 'Pixel 9',
  int bytes = 1 << 20,
}) => HistoryEntry(
  time: DateTime(2026, 9, 30, 22, 45),
  direction: direction,
  peerName: peer,
  peerKind: DeviceKind.phone,
  label: label,
  fileCount: 1,
  totalBytes: bytes,
  outcome: outcome,
);

final _history = [
  _entry('photo.jpg', bytes: 3 << 20),
  _entry('film.mp4', peer: 'Work laptop', bytes: 5 << 20),
  _entry('notes.txt', direction: TransferDirection.received),
  _entry('setup.exe', outcome: TransferOutcome.declined),
];

const _virtual = NetworkInterfaceInfo(
  name: 'vEthernet (WSL)',
  ip: '172.27.144.1',
  prefixLen: 20,
  virtualAdapter: true,
);

/// Opens the app in a window of `size`, on Windows unless `shell` is false.
Future<FakeBackend> _open(
  WidgetTester tester, {
  Size size = const Size(1365, 695),
  bool shell = true,
  AppSettings settings = testSettings,
  List<HistoryEntry> history = const [],
  List<NetworkInterfaceInfo> interfaces = const [wifi, _virtual],
  WindowsFirewall firewall = WindowsFirewall.allows,
  List<Override> overrides = const [],
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final backend = await pumpApp(
    tester,
    shell: shell ? FakeShell() : null,
    settings: settings,
    history: history,
    overrides: [
      networkStatusReaderProvider.overrideWithValue(
        () async =>
            NetworkStatus(interfaces: interfaces, windowsFirewall: firewall),
      ),
      ...overrides,
    ],
  );
  await settle(tester);
  return backend;
}

Future<void> _openHistory(WidgetTester tester) async {
  await tester.tap(find.text(en.history));
  await settle(tester);
}

void main() {
  group('home', () {
    testWidgets('shows devices, transfers and facts next to each other', (
      tester,
    ) async {
      await _open(tester);
      final transfers = tester.getRect(find.byType(TransfersPane));
      final device = tester.getRect(find.byType(ThisDevicePanel));
      expect(
        tester.getRect(find.text(en.sendTo)).right,
        lessThan(transfers.left),
      );
      expect(transfers.right, lessThan(device.left));
      expect(find.byType(NetworkPanel), findsOneWidget);
      expect(find.byType(PrivacyPanel), findsOneWidget);
      // The window is used up to its edges.
      expect(device.right, 1365 - 16);
    });

    testWidgets('has two columns in a smaller window', (tester) async {
      await _open(tester, size: const Size(1000, 700));
      final transfers = tester.getRect(find.byType(TransfersPane));
      final device = tester.getRect(find.byType(ThisDevicePanel));
      expect(transfers.left, device.left);
      expect(transfers.bottom, lessThan(device.top));
    });

    testWidgets('keeps one column in a narrow window and away from Windows', (
      tester,
    ) async {
      await _open(tester, size: const Size(800, 700));
      expect(find.byType(TransfersPane), findsNothing);
      expect(find.byType(NetworkPanel), findsNothing);
    });

    testWidgets('keeps one column on a tablet', (tester) async {
      await _open(tester, shell: false);
      expect(find.byType(TransfersPane), findsNothing);
      expect(find.byType(NetworkPanel), findsNothing);
    });

    testWidgets('changes with the window', (tester) async {
      await _open(tester);
      tester.view.physicalSize = const Size(700, 700);
      await settle(tester);
      expect(find.byType(TransfersPane), findsNothing);
      tester.view.physicalSize = const Size(1300, 700);
      await settle(tester);
      expect(find.byType(TransfersPane), findsOneWidget);
    });

    testWidgets('shows a transfer that runs above the recent ones', (
      tester,
    ) async {
      final backend = await _open(tester, history: _history);
      Finder inPane(String text) => find.descendant(
        of: find.byType(TransfersPane),
        matching: find.textContaining(text),
      );
      expect(inPane('film.mp4'), findsOneWidget);
      expect(find.byType(LinearProgressIndicator), findsNothing);

      final device = NearbyDevice(
        fingerprint: phoneFingerprint,
        name: 'Pixel 9',
        kind: DeviceKind.phone,
        ip: '192.168.1.30',
        port: 52020,
      );
      ProviderScope.containerOf(tester.element(find.byType(HomeScreen)))
          .read(sendQueueProvider.notifier)
          .add(device, const ['/x/report.pdf']);
      await settle(tester);
      backend.update(
        backend.sendCalls.last.id,
        SendUpdate.prepared(
          files: [file('1', 'report.pdf', 1000)],
          totalSize: BigInt.from(1000),
        ),
      );
      await settle(tester);
      expect(
        tester.getTopLeft(inPane('report.pdf')).dy,
        lessThan(tester.getTopLeft(inPane('photo.jpg')).dy),
      );

      await tester.tap(inPane(en.seeAll(_history.length)));
      await settle(tester);
      expect(find.byType(HistoryScreen), findsOneWidget);
    });
  });

  group('facts', () {
    testWidgets('lists every network, and copies only the address', (
      tester,
    ) async {
      final copied = <String>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            copied.add((call.arguments as Map)['text'] as String);
          }
          return null;
        },
      );
      await _open(tester);
      expect(find.text('192.168.1.20/24'), findsOneWidget);
      expect(find.text('172.27.144.1/20'), findsOneWidget);
      expect(find.text(en.virtualAdapter), findsOneWidget);
      expect(find.text(en.portUse('52020')), findsOneWidget);
      expect(find.text(multicastGroup), findsOneWidget);
      await tester.tap(
        find
            .descendant(
              of: find.byType(NetworkPanel),
              matching: find.byIcon(Icons.copy),
            )
            .first,
      );
      await settle(tester);
      expect(copied, ['192.168.1.20']);
    });

    testWidgets('says so when there is no network', (tester) async {
      await _open(tester, interfaces: const []);
      expect(find.text(en.noNetworkFound), findsOneWidget);
    });

    testWidgets('says what Windows Firewall does', (tester) async {
      await _open(tester);
      expect(find.text(en.firewallAllows), findsOneWidget);
      expect(find.text(en.firewallBlocks), findsNothing);
    });

    testWidgets('says when Windows Firewall blocks', (tester) async {
      await _open(tester, firewall: WindowsFirewall.blocksOnPrivate);
      expect(find.text(en.firewallAllows), findsNothing);
      expect(find.text(en.firewallBlocks), findsOneWidget);
    });

    for (final (name, settings, text) in [
      ('anyone', testSettings, en.sendersAnyone),
      ('a PIN', testSettings.copyWith(pin: '1234'), en.sendersWithPin),
      ('trusted', testSettings.copyWith(onlyTrusted: true), en.sendersTrusted),
      (
        'trusted and a PIN',
        testSettings.copyWith(onlyTrusted: true, pin: '1234'),
        en.sendersTrustedWithPin,
      ),
      (
        'nobody',
        testSettings.copyWith(receiving: false, pin: '1234'),
        en.sendersNobody,
      ),
    ]) {
      testWidgets('says who can send: $name', (tester) async {
        await _open(tester, settings: settings);
        expect(find.text(text), findsOneWidget);
      });
    }

    for (final (checks, available, text) in [
      (true, true, en.internetOn),
      (false, true, en.internetOff),
      // Way2Go from a store never asks, whatever the setting says.
      (true, false, en.internetOff),
    ]) {
      testWidgets('says what the internet is for: $checks, $available', (
        tester,
      ) async {
        await _open(
          tester,
          settings: testSettings.copyWith(checkUpdates: checks),
          overrides: [
            updateCheckAvailableProvider.overrideWithValue(available),
          ],
        );
        expect(find.text(text), findsOneWidget);
      });
    }

    test('names the multicast group of the core', () {
      final core = File('../core/src/discovery.rs').readAsStringSync();
      expect(
        core,
        contains(
          'MULTICAST_GROUP: Ipv4Addr = '
          'Ipv4Addr::new(${multicastGroup.replaceAll('.', ', ')})',
        ),
      );
    });
  });

  group('history', () {
    testWidgets('finds by file and by device, and shows all again', (
      tester,
    ) async {
      await _open(tester, history: _history);
      await _openHistory(tester);
      Finder row(String text) => find.descendant(
        of: find.byType(HistoryTable),
        matching: find.text(text),
      );
      final search = find.byKey(const Key('history-search'));
      expect(row('photo.jpg'), findsOneWidget);

      await tester.enterText(search, 'FILM');
      await settle(tester);
      expect(row('film.mp4'), findsOneWidget);
      expect(row('photo.jpg'), findsNothing);

      await tester.enterText(search, 'work lap');
      await settle(tester);
      expect(row('film.mp4'), findsOneWidget);
      expect(row('photo.jpg'), findsNothing);

      await tester.enterText(search, 'nothing like it');
      await settle(tester);
      expect(row(en.nothingMatches), findsOneWidget);
      await tester.tap(row(en.showAllTransfers));
      await settle(tester);
      for (final e in _history) {
        expect(row(e.label), findsOneWidget);
      }
    });

    testWidgets('shows only one direction', (tester) async {
      await _open(tester, history: _history);
      await _openHistory(tester);
      final filter = find.byType(SegmentedButton<TransferDirection?>);
      await tester.tap(
        find.descendant(of: filter, matching: find.text(en.outcomeReceived)),
      );
      await settle(tester);
      expect(find.text('notes.txt'), findsOneWidget);
      expect(find.text('photo.jpg'), findsNothing);
    });

    testWidgets('adds up what was completed', (tester) async {
      await _open(tester, history: _history);
      await _openHistory(tester);
      // Two sent, one received, and the one that was declined counts apart.
      expect(find.text(en.totalOf(2, '8.0 MB')), findsOneWidget);
      expect(find.text(en.totalOf(1, '1.0 MB')), findsOneWidget);
      expect(find.text(en.transferCount(1)), findsOneWidget);
      // By device: the photo and the notes, and the film.
      expect(find.text(en.totalOf(2, '4.0 MB')), findsOneWidget);
      expect(find.text(en.totalOf(1, '5.0 MB')), findsOneWidget);
    });

    testWidgets('stays a list in a narrow window', (tester) async {
      await _open(tester, size: const Size(800, 700), history: _history);
      await tester.tap(find.byTooltip(en.history));
      await settle(tester);
      expect(find.byType(HistoryTable), findsNothing);
      expect(find.text('photo.jpg'), findsOneWidget);
    });
  });

  testWidgets('the settings are next to each other', (tester) async {
    await _open(tester);
    await tester.tap(find.text(en.settings));
    await settle(tester);
    double left(String text) => tester.getTopLeft(find.text(text)).dx;
    expect(left(en.language), lessThan(left(en.receiveFiles)));
    expect(left(en.receiveFiles), lessThan(left(en.keepTransferHistory)));
  });
}
