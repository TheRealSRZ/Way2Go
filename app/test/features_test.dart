import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:way2go/src/json_store.dart';
import 'package:way2go/src/l10n.dart';
import 'package:way2go/src/rust/api/types.dart';
import 'package:way2go/src/screens/history_screen.dart';
import 'package:way2go/src/screens/settings_screen.dart';
import 'package:way2go/src/state/history.dart';
import 'package:way2go/src/state/settings.dart';

import 'fake_backend.dart';
import 'helpers.dart';

Future<void> openSettings(WidgetTester tester) async {
  await tester.tap(find.byTooltip('Settings'));
  await settle(tester);
}

Future<void> openHistory(WidgetTester tester) async {
  await tester.tap(find.byTooltip('History'));
  await settle(tester);
}

/// Sends one photo to the phone and ends the send with `last`.
Future<void> sendAndEnd(
  WidgetTester tester,
  FakeBackend backend,
  SendUpdate last,
) async {
  backend.emit(NodeEvent.deviceFound(device: phone()));
  await settle(tester);
  await tester.tap(find.text('Pixel'));
  await settle(tester);
  final id = backend.sendCalls.last.id;
  backend.update(
    id,
    SendUpdate.prepared(
      files: [file('1', 'photo.jpg', 2048)],
      totalSize: BigInt.from(2048),
    ),
  );
  backend.update(id, last);
  await settle(tester);
}

NodeEvent offer() => NodeEvent.incomingOffer(
  session: 's1',
  fingerprint: phoneFingerprint,
  senderName: 'Pixel',
  senderKind: DeviceKind.phone,
  verificationCode: 'QWER5678TYUI',
  files: [
    file('1', 'a.jpg', 1024, folder: 'Trip/Day 1/'),
    file('2', 'b.jpg', 1024, folder: 'Trip/'),
  ],
  totalSize: BigInt.from(2048),
  enoughSpace: true,
  ampleSpace: true,
);

void main() {
  group('this device', () {
    testWidgets('never appears in the list', (tester) async {
      final backend = await pumpApp(tester);
      backend.emit(NodeEvent.deviceFound(device: self()));
      await settle(tester);
      expect(find.text('192.168.56.1 · 0123 4567'), findsNothing);
      expect(find.text('No devices found yet'), findsOneWidget);

      backend.scanResult = [self(ip: '192.168.1.20'), phone()];
      await tester.tap(find.byTooltip('Scan the network'));
      await settle(tester);
      expect(find.text('Pixel'), findsOneWidget);
      expect(find.text('192.168.1.20 · 0123 4567'), findsNothing);
    });

    testWidgets('typing its own address says so', (tester) async {
      final backend = await pumpApp(tester);
      backend.lookups['192.168.1.20'] = self(ip: '192.168.1.20');
      await tester.tap(find.text('Enter IP address'));
      await settle(tester);
      await tester.enterText(find.byType(TextField), '192.168.1.20');
      await tester.tap(find.text('Connect'));
      await settle(tester);
      expect(find.textContaining('That is this device'), findsOneWidget);
      expect(backend.sendCalls, isEmpty);
    });

    testWidgets('its own pairing code is refused', (tester) async {
      final backend = await pumpApp(tester);
      await tester.tap(find.byTooltip('Pair with a QR code'));
      await settle(tester);
      await tester.tap(find.text('Scan a code'));
      await settle(tester);
      await tester.enterText(
        find.byType(TextField),
        'way2go://192.168.1.20:52020/$myFingerprint',
      );
      await tester.tap(find.text('Connect'));
      await settle(tester);
      expect(find.textContaining('this device\'s own code'), findsOneWidget);
      expect(backend.sendCalls, isEmpty);
    });
  });

  group('settings', () {
    testWidgets('renaming reaches the core, the home screen and disk', (
      tester,
    ) async {
      final store = MemoryJsonStore();
      final backend = await pumpApp(tester, settingsStore: store);
      await openSettings(tester);
      await tester.tap(find.text('Device name'));
      await settle(tester);
      await tester.enterText(find.byType(TextField), '  Living room PC ');
      await tester.tap(find.text('Rename'));
      await settle(tester);

      expect(backend.settingsCalls.single.deviceName, 'Living room PC');
      expect(backend.settingsCalls.single.saveDir, testSettings.saveDir);
      expect((store.value! as Map)['deviceName'], 'Living room PC');

      await tester.pageBack();
      await settle(tester);
      expect(find.text('Living room PC'), findsOneWidget);
    });

    testWidgets('an empty name is refused', (tester) async {
      final backend = await pumpApp(tester);
      await openSettings(tester);
      await tester.tap(find.text('Device name'));
      await settle(tester);
      await tester.enterText(find.byType(TextField), '   ');
      await tester.tap(find.text('Rename'));
      await settle(tester);
      expect(find.text('Enter a name for this device'), findsOneWidget);
      expect(backend.settingsCalls, isEmpty);
    });

    testWidgets('a new save folder is used and shown', (tester) async {
      final backend = await pumpApp(
        tester,
        folderPicker: () async => '/storage/emulated/0/Documents/Inbox',
      );
      await openSettings(tester);
      await tester.tap(find.text('Save received files to'));
      await settle(tester);
      expect(
        backend.settingsCalls.single.saveDir,
        '/storage/emulated/0/Documents/Inbox',
      );
      expect(find.text('/storage/emulated/0/Documents/Inbox'), findsOneWidget);
    });

    testWidgets('a folder Way2Go cannot write to is explained', (tester) async {
      final backend = await pumpApp(
        tester,
        folderPicker: () async => throw const FolderNotUsable(),
      );
      await openSettings(tester);
      await tester.tap(find.text('Save received files to'));
      await settle(tester);
      expect(
        find.textContaining('cannot save files in that folder'),
        findsOneWidget,
      );
      expect(backend.settingsCalls, isEmpty);
    });

    testWidgets('a PIN can be required and removed', (tester) async {
      final backend = await pumpApp(tester);
      await openSettings(tester);
      await tester.tap(find.text('Ask senders for a PIN'));
      await settle(tester);
      await tester.enterText(find.byType(TextField), '12');
      await tester.tap(find.text('Save PIN'));
      await settle(tester);
      expect(find.text('Enter 4 to 8 digits'), findsOneWidget);
      await tester.enterText(find.byType(TextField), '2468');
      await tester.tap(find.text('Save PIN'));
      await settle(tester);
      expect(backend.settingsCalls.last.pin, '2468');
      // The PIN itself is not shown, only that one is set.
      expect(find.textContaining('2468'), findsNothing);
      expect(find.textContaining('must enter your PIN'), findsOneWidget);

      await tester.tap(find.text('Ask senders for a PIN'));
      await settle(tester);
      expect(backend.settingsCalls.last.pin, '');
    });

    testWidgets('the theme can be forced dark', (tester) async {
      final backend = await pumpApp(tester);
      await openSettings(tester);
      await tapVisible(tester, find.text('Dark'));
      await settle(tester);
      final app = tester.widget<MaterialApp>(find.byType(MaterialApp));
      expect(app.themeMode, ThemeMode.dark);
      // Only appearance changed: nothing to tell the core.
      expect(backend.settingsCalls, isEmpty);
    });

    testWidgets('the core refusing a setting keeps the old one', (
      tester,
    ) async {
      final backend = await pumpApp(
        tester,
        folderPicker: () async => r'Z:\gone',
      );
      backend.settingsError = Exception('no such drive');
      await openSettings(tester);
      await tester.tap(find.text('Save received files to'));
      await settle(tester);
      expect(find.textContaining('could not use that setting'), findsOneWidget);
      expect(find.text(testSettings.saveDir), findsOneWidget);
    });
  });

  group('history', () {
    testWidgets('a finished send is recorded and listed', (tester) async {
      final store = MemoryJsonStore();
      final backend = await pumpApp(tester, historyStore: store);
      await sendAndEnd(tester, backend, const SendUpdate.done());
      await tester.tap(find.text('Done'));
      await settle(tester);

      await openHistory(tester);
      expect(find.text('photo.jpg'), findsOneWidget);
      expect(find.textContaining('To Pixel · 1 file · 2 KB'), findsOneWidget);
      expect(find.text('Sent'), findsOneWidget);
      final saved = (store.value! as List).single as Map;
      expect(saved['peer'], 'Pixel');
      expect(saved['outcome'], 'completed');
      // Nothing that identifies the device or where the file lives.
      expect(saved.keys, isNot(contains('ip')));
      expect(saved.values, isNot(contains(phoneFingerprint)));
    });

    testWidgets('a declined send is recorded as declined', (tester) async {
      final backend = await pumpApp(tester);
      await sendAndEnd(
        tester,
        backend,
        const SendUpdate.failed(reason: SendFailure.declined, message: 'no'),
      );
      await tester.pageBack();
      await settle(tester);
      await openHistory(tester);
      expect(find.text('Declined'), findsOneWidget);
    });

    testWidgets('a received folder is recorded by its name', (tester) async {
      final backend = await pumpApp(tester);
      backend.emit(offer());
      await settle(tester);
      await tester.tap(find.text('Accept'));
      await settle(tester);
      backend
        ..emit(
          const NodeEvent.fileReceived(
            session: 's1',
            fileId: '1',
            path: '/in/Trip/Day 1/a.jpg',
            alreadyThere: false,
          ),
        )
        ..emit(
          const NodeEvent.fileFailed(session: 's1', fileId: '2', error: 'x'),
        )
        ..emit(const NodeEvent.incomingFinished(session: 's1'));
      await settle(tester);
      await tester.tap(find.text('Done'));
      await settle(tester);

      await openHistory(tester);
      expect(find.text('Trip'), findsOneWidget);
      expect(find.textContaining('From Pixel · 2 files'), findsOneWidget);
      expect(find.text('Incomplete'), findsOneWidget);
    });

    testWidgets('declining an offer is recorded', (tester) async {
      final backend = await pumpApp(tester);
      backend.emit(offer());
      await settle(tester);
      await tester.tap(find.text('Decline'));
      await settle(tester);
      await openHistory(tester);
      expect(find.text('Declined'), findsOneWidget);
    });

    testWidgets('nothing is recorded when history is off', (tester) async {
      final backend = await pumpApp(
        tester,
        settings: testSettings.copyWith(keepHistory: false),
      );
      await sendAndEnd(tester, backend, const SendUpdate.done());
      await tester.tap(find.text('Done'));
      await settle(tester);
      await openHistory(tester);
      expect(find.textContaining('History is turned off'), findsOneWidget);
    });

    testWidgets('clearing asks first', (tester) async {
      final store = MemoryJsonStore();
      await pumpApp(
        tester,
        historyStore: store,
        history: [
          HistoryEntry(
            time: DateTime(2026, 12, 1, 9, 30),
            direction: TransferDirection.received,
            peerName: 'Pixel',
            peerKind: DeviceKind.phone,
            label: 'notes.txt',
            fileCount: 1,
            totalBytes: 10,
            outcome: TransferOutcome.completed,
          ),
        ],
      );
      await openHistory(tester);
      expect(find.text('notes.txt'), findsOneWidget);
      await tester.tap(find.byTooltip('Clear history'));
      await settle(tester);
      await tester.tap(find.text('Keep history'));
      await settle(tester);
      expect(find.text('notes.txt'), findsOneWidget);

      await tester.tap(find.byTooltip('Clear history'));
      await settle(tester);
      await tester.tap(find.text('Clear history').last);
      await settle(tester);
      expect(find.text('No transfers yet'), findsOneWidget);
      expect(store.value, isEmpty);
    });
  });

  group('helpers', () {
    test('Android folder picks become paths', () {
      Uri tree(String id) => Uri.parse(
        'content://com.android.externalstorage.documents/tree/'
        '${Uri.encodeComponent(id)}',
      );
      const root = '/storage/emulated/0';
      expect(
        androidTreeUriToPath(
          tree('primary:Download/Way2Go'),
          primaryRoot: root,
        ),
        '/storage/emulated/0/Download/Way2Go',
      );
      expect(
        androidTreeUriToPath(tree('primary:'), primaryRoot: root),
        '/storage/emulated/0',
      );
      expect(
        androidTreeUriToPath(tree('1A2B-3C4D:Inbox'), primaryRoot: root),
        '/storage/1A2B-3C4D/Inbox',
      );
      expect(
        androidTreeUriToPath(
          Uri.parse(
            'content://com.android.providers.downloads.documents/tree/downloads',
          ),
          primaryRoot: root,
        ),
        '/storage/emulated/0/Download',
      );
      expect(
        androidTreeUriToPath(
          Uri.parse('content://com.example.cloud/tree/abc'),
          primaryRoot: root,
        ),
        isNull,
      );
    });

    test('settings survive a save and tolerate damage', () {
      final custom = testSettings.copyWith(
        pin: '1234',
        themeMode: ThemeMode.light,
        keepHistory: false,
      );
      // The PIN never goes in settings.json; only whether one is set.
      expect(custom.toJson().containsKey('pin'), isFalse);
      expect(custom.toJson()['pinSet'], isTrue);
      expect(
        AppSettings.fromJson(custom.toJson(), testSettings),
        custom.copyWith(pin: ''),
      );
      expect(AppSettings.fromJson('garbage', testSettings), testSettings);
      expect(
        AppSettings.fromJson({'deviceName': '', 'theme': 'neon'}, testSettings),
        testSettings,
      );
    });

    test('history entries survive a save; damaged ones are dropped', () async {
      final entry = HistoryEntry(
        time: DateTime(2026, 12, 20, 14, 5),
        direction: TransferDirection.sent,
        peerName: 'Pixel',
        peerKind: DeviceKind.phone,
        label: 'Trip',
        fileCount: 12,
        totalBytes: 1 << 20,
        outcome: TransferOutcome.cancelled,
      );
      final store = MemoryJsonStore([
        entry.toJson(),
        'junk',
        <String, Object>{},
      ]);
      final loaded = await loadHistory(store);
      expect(loaded, hasLength(1));
      expect(loaded.single.time, entry.time);
      expect(loaded.single.outcome, TransferOutcome.cancelled);
      expect(loaded.single.peerKind, DeviceKind.phone);
    });

    test('items are described without listing them', () {
      String describe(ItemSummary items) => items.text(en);
      expect(describe(ItemSummary.ofFiles([file('1', 'a.pdf', 1)])), 'a.pdf');
      expect(
        describe(
          ItemSummary.ofFiles([
            file('1', 'x.jpg', 1, folder: 'Trip/Day 1/'),
            file('2', 'y.jpg', 1, folder: 'Trip/'),
          ]),
        ),
        'Trip',
      );
      expect(
        describe(
          ItemSummary.ofFiles([
            file('1', 'a.pdf', 1),
            file('2', 'b.pdf', 1),
            file('3', 'c.jpg', 1, folder: 'Pics/'),
          ]),
        ),
        'a.pdf and 2 more',
      );
      expect(
        describe(ItemSummary.ofPaths([r'C:\Users\me\Trip', '/tmp/a.txt'])),
        'Trip and 1 more',
      );
    });

    testWidgets('times read as today, yesterday or a date', (tester) async {
      late BuildContext context;
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Builder(
            builder: (c) {
              context = c;
              return const SizedBox();
            },
          ),
        ),
      );
      final now = DateTime(2026, 12, 20, 18);
      expect(
        formatWhen(context, DateTime(2026, 12, 20, 14, 5), now: now),
        'Today, 2:05 PM',
      );
      expect(
        formatWhen(context, DateTime(2026, 12, 19, 9, 0), now: now),
        'Yesterday, 9:00 AM',
      );
      expect(
        formatWhen(context, DateTime(2026, 12, 1, 9, 0), now: now),
        'Dec 1, 9:00 AM',
      );
      expect(
        formatWhen(context, DateTime(2025, 3, 4, 9, 0), now: now),
        'Mar 4, 2025, 9:00 AM',
      );
    });
  });
}
