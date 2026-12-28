import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:way2go/src/identity_store.dart';
import 'package:way2go/src/json_store.dart';
import 'package:way2go/src/platform.dart';
import 'package:way2go/src/rust/api/types.dart';
import 'package:way2go/src/screens/identity_problem_screen.dart';
import 'package:way2go/src/secure_store.dart';
import 'package:way2go/src/state/history.dart';
import 'package:way2go/src/state/settings.dart';

import 'helpers.dart';

const pinKey = 'way2go.receive-pin.v1';
const identityKey = 'way2go.identity.v1';

/// An [IdentityStore] whose "Rust" side derives the fingerprint from the secret bytes.
IdentityStore identityStore(SecretStore secrets, JsonStore record) {
  var made = 0;
  return IdentityStore(
    secrets: secrets,
    record: record,
    fingerprintOf: (secret) async {
      if (secret.length != 4) throw ArgumentError('not a key');
      return secret.first.toRadixString(16).padLeft(64, '0');
    },
    create: () async {
      made++;
      return StoredIdentity(
        secret: Uint8List.fromList([made, 0, 0, 0]),
        fingerprint: made.toRadixString(16).padLeft(64, '0'),
      );
    },
  );
}

HistoryEntry entry(DateTime time, {String label = 'photo.jpg'}) => HistoryEntry(
  time: time,
  direction: TransferDirection.sent,
  peerName: 'Pixel',
  peerKind: DeviceKind.phone,
  label: label,
  fileCount: 1,
  totalBytes: 2048,
  outcome: TransferOutcome.completed,
);

void main() {
  group('receive PIN', () {
    test('a plain-text PIN from 0.1 moves to secure storage', () async {
      final store = MemoryJsonStore({
        'v': 1,
        'deviceName': 'Old PC',
        'saveDir': '/tmp/in',
        'pin': '1234',
        'theme': 'dark',
        'keepHistory': true,
      });
      final secrets = MemorySecretStore();
      final (settings, notice) = await loadSettings(
        store,
        ReceivePinStore(secrets),
        testSettings,
      );
      expect(settings.pin, '1234');
      expect(settings.deviceName, 'Old PC');
      expect(notice, isNull);
      expect(secrets.values[pinKey], '1234');
      final saved = store.value! as Map;
      expect(saved.containsKey('pin'), isFalse);
      expect(saved['pinSet'], isTrue);
      expect(jsonEncode(saved), isNot(contains('1234')));

      // The next start reads it from secure storage.
      final (again, _) = await loadSettings(
        store,
        ReceivePinStore(secrets),
        testSettings,
      );
      expect(again.pin, '1234');
    });

    test('an empty 0.1 PIN is removed from the file too', () async {
      final store = MemoryJsonStore({'v': 1, 'pin': ''});
      final secrets = MemorySecretStore();
      final (settings, _) = await loadSettings(
        store,
        ReceivePinStore(secrets),
        testSettings,
      );
      expect(settings.pin, isEmpty);
      expect((store.value! as Map).containsKey('pin'), isFalse);
      expect(secrets.values, isEmpty);
    });

    test(
      'if secure storage fails, the old PIN still protects receiving',
      () async {
        final store = MemoryJsonStore({'v': 1, 'pin': '1234'});
        final secrets = MemorySecretStore()..failWrites = true;
        final (settings, _) = await loadSettings(
          store,
          ReceivePinStore(secrets),
          testSettings,
        );
        expect(settings.pin, '1234');
        // Left in place, to move next time.
        expect((store.value! as Map)['pin'], '1234');
      },
    );

    test('a PIN that cannot be read back turns receiving off', () async {
      final store = MemoryJsonStore(
        testSettings.copyWith(pin: '1234').toJson(),
      );
      final (settings, notice) = await loadSettings(
        store,
        ReceivePinStore(MemorySecretStore()),
        testSettings,
      );
      expect(settings.pin, isEmpty);
      expect(settings.receiving, isFalse);
      expect(notice, StartupNotice.pinLost);
      expect((store.value! as Map)['receiving'], isFalse);
    });

    testWidgets('the lost-PIN notice is shown on the home screen', (
      tester,
    ) async {
      await pumpApp(
        tester,
        settings: testSettings.copyWith(receiving: false),
        notice: StartupNotice.pinLost,
      );
      expect(find.text('Your receive PIN could not be read'), findsOneWidget);
      expect(find.text('Receiving is off'), findsOneWidget);
    });

    testWidgets('setting and removing a PIN uses secure storage only', (
      tester,
    ) async {
      final secrets = MemorySecretStore();
      final settingsStore = MemoryJsonStore();
      await pumpApp(
        tester,
        pinStore: ReceivePinStore(secrets),
        settingsStore: settingsStore,
      );
      await tester.tap(find.byTooltip('Settings'));
      await settle(tester);
      await tester.tap(find.text('Ask senders for a PIN'));
      await settle(tester);
      await tester.enterText(find.byType(TextField), '2468');
      await tester.tap(find.text('Save PIN'));
      await settle(tester);
      expect(secrets.values[pinKey], '2468');
      expect(jsonEncode(settingsStore.value), isNot(contains('2468')));

      await tester.tap(find.text('Ask senders for a PIN'));
      await settle(tester);
      expect(secrets.values.containsKey(pinKey), isFalse);
    });

    testWidgets('a PIN that cannot be stored is not applied', (tester) async {
      final secrets = MemorySecretStore()..failWrites = true;
      final backend = await pumpApp(tester, pinStore: ReceivePinStore(secrets));
      await tester.tap(find.byTooltip('Settings'));
      await settle(tester);
      await tester.tap(find.text('Ask senders for a PIN'));
      await settle(tester);
      await tester.enterText(find.byType(TextField), '2468');
      await tester.tap(find.text('Save PIN'));
      await settle(tester);
      expect(find.textContaining('could not save the PIN'), findsOneWidget);
      // The core was put back to no PIN.
      expect(backend.settingsCalls.last.pin, isEmpty);
      expect(find.text('Senders do not need a PIN'), findsOne);
    });
  });

  group('identity', () {
    test('is created once and recorded publicly by fingerprint', () async {
      final secrets = MemorySecretStore();
      final record = MemoryJsonStore();
      final first = await identityStore(secrets, record).load();
      final again = await identityStore(secrets, record).load();
      expect(again.fingerprint, first.fingerprint);
      expect((record.value! as Map)['fingerprint'], first.fingerprint);
      expect(
        jsonEncode(record.value),
        isNot(contains(secrets.values.values.first)),
      );
    });

    test('an identity from before the record is kept and recorded', () async {
      final secrets = MemorySecretStore({
        identityKey: base64Encode([9, 0, 0, 0]),
      });
      final record = MemoryJsonStore();
      final loaded = await identityStore(secrets, record).load();
      expect(loaded.fingerprint, '9'.padLeft(64, '0'));
      expect((record.value! as Map)['fingerprint'], loaded.fingerprint);
    });

    test('unreadable storage is reported, not replaced', () async {
      final secrets = MemorySecretStore({
        identityKey: base64Encode([9, 0, 0, 0]),
      })..failReads = true;
      await expectLater(
        identityStore(secrets, MemoryJsonStore()).load(),
        throwsA(
          isA<IdentityUnavailable>().having(
            (e) => e.problem,
            'problem',
            IdentityProblem.unreadable,
          ),
        ),
      );
      expect(secrets.values[identityKey], base64Encode([9, 0, 0, 0]));
    });

    test('a lost identity is reported, not replaced', () async {
      final secrets = MemorySecretStore();
      final record = MemoryJsonStore({'v': 1, 'fingerprint': 'ab' * 32});
      await expectLater(
        identityStore(secrets, record).load(),
        throwsA(
          isA<IdentityUnavailable>().having(
            (e) => e.problem,
            'problem',
            IdentityProblem.missing,
          ),
        ),
      );
      expect(secrets.values, isEmpty);
    });

    test('a damaged identity is reported', () async {
      final secrets = MemorySecretStore({identityKey: 'not base64!'});
      await expectLater(
        identityStore(secrets, MemoryJsonStore()).load(),
        throwsA(
          isA<IdentityUnavailable>().having(
            (e) => e.problem,
            'problem',
            IdentityProblem.damaged,
          ),
        ),
      );
    });

    test('reset replaces it only when asked', () async {
      final secrets = MemorySecretStore();
      final record = MemoryJsonStore({'v': 1, 'fingerprint': 'ab' * 32});
      final store = identityStore(secrets, record);
      final fresh = await store.reset();
      expect((record.value! as Map)['fingerprint'], fresh.fingerprint);
      expect((await store.load()).fingerprint, fresh.fingerprint);
    });

    testWidgets('the problem page retries, and resets only after asking', (
      tester,
    ) async {
      var retries = 0;
      var resets = 0;
      await tester.pumpWidget(
        IdentityProblemApp(
          problem: IdentityProblem.missing,
          onRetry: () async => retries++,
          onReset: () async => resets++,
        ),
      );
      expect(find.textContaining('missing from secure storage'), findsOne);
      await tester.tap(find.text('Try again'));
      await tester.pumpAndSettle();
      expect(retries, 1);

      await tester.tap(find.text('Reset identity'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Keep current identity'));
      await tester.pumpAndSettle();
      expect(resets, 0);

      await tester.tap(find.text('Reset identity'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Reset identity'));
      await tester.pumpAndSettle();
      expect(resets, 1);
    });
  });

  group('receiving switch', () {
    testWidgets('turns receiving off and on, and home says so', (tester) async {
      final store = MemoryJsonStore();
      final backend = await pumpApp(tester, settingsStore: store);
      expect(find.text('Receiving is off'), findsNothing);
      await tester.tap(find.byTooltip('Settings'));
      await settle(tester);
      await tester.tap(find.text('Receive files'));
      await settle(tester);
      expect(backend.receivingCalls, [false]);
      expect((store.value! as Map)['receiving'], isFalse);

      await tester.pageBack();
      await settle(tester);
      expect(find.text('Receiving is off'), findsOneWidget);
      await tester.tap(find.text('Turn on receiving'));
      await settle(tester);
      expect(backend.receivingCalls, [false, true]);
      expect(find.text('Receiving is off'), findsNothing);
    });

    testWidgets('turning it off declines a waiting offer first', (
      tester,
    ) async {
      final backend = await pumpApp(tester);
      backend.emit(
        NodeEvent.incomingOffer(
          session: 's1',
          fingerprint: phoneFingerprint,
          senderName: 'Pixel',
          senderKind: DeviceKind.phone,
          verificationCode: 'QWER5678TYUI',
          files: [file('1', 'a.jpg', 1)],
          totalSize: BigInt.one,
          enoughSpace: true,
          ampleSpace: true,
        ),
      );
      await settle(tester);
      await tester.tap(find.text('Decline'));
      await settle(tester);
      backend.responses.clear();

      backend.emit(
        NodeEvent.incomingOffer(
          session: 's2',
          fingerprint: phoneFingerprint,
          senderName: 'Pixel',
          senderKind: DeviceKind.phone,
          verificationCode: 'QWER5678TYUI',
          files: [file('1', 'a.jpg', 1)],
          totalSize: BigInt.one,
          enoughSpace: true,
          ampleSpace: true,
        ),
      );
      await settle(tester);
      // Leave the prompt open behind settings.
      await tester.pageBack();
      await settle(tester);
      await tester.tap(find.byTooltip('Settings'));
      await settle(tester);
      await tester.tap(find.text('Receive files'));
      await settle(tester);
      expect(backend.responses, [('s2', false)]);
      expect(backend.receivingCalls, [false]);
    });

    testWidgets('the pairing code explains that receiving is off', (
      tester,
    ) async {
      await pumpApp(tester, settings: testSettings.copyWith(receiving: false));
      await tester.tap(find.byTooltip('Pair with a QR code'));
      await settle(tester);
      expect(find.textContaining('Receiving is off'), findsOneWidget);
    });
  });

  group('history privacy', () {
    final now = DateTime(2026, 12, 21, 12);

    testWidgets('old entries go when the user keeps 7 days', (tester) async {
      final store = MemoryJsonStore();
      await pumpApp(
        tester,
        clock: () => now,
        historyStore: store,
        history: [
          entry(now.subtract(const Duration(days: 1)), label: 'recent.jpg'),
          entry(now.subtract(const Duration(days: 10)), label: 'older.jpg'),
          entry(now.subtract(const Duration(days: 40)), label: 'oldest.jpg'),
        ],
      );
      await tester.tap(find.byTooltip('Settings'));
      await settle(tester);
      await tapVisible(tester, find.text('30 days'));
      await settle(tester);
      var saved = await loadHistory(store);
      expect(saved.map((e) => e.label), ['recent.jpg', 'older.jpg']);

      await tapVisible(tester, find.text('7 days'));
      await settle(tester);
      saved = await loadHistory(store);
      expect(saved.map((e) => e.label), ['recent.jpg']);
    });

    testWidgets('the retention choice applies when the app starts', (
      tester,
    ) async {
      final store = MemoryJsonStore();
      await pumpApp(
        tester,
        clock: () => now,
        historyStore: store,
        settings: testSettings.copyWith(
          historyRetention: HistoryRetention.week,
        ),
        history: [
          entry(now.subtract(const Duration(days: 1)), label: 'recent.jpg'),
          entry(now.subtract(const Duration(days: 10)), label: 'older.jpg'),
        ],
      );
      await tester.tap(find.byTooltip('History'));
      await settle(tester);
      expect(find.text('recent.jpg'), findsOneWidget);
      expect(find.text('older.jpg'), findsNothing);
      expect((await loadHistory(store)).single.label, 'recent.jpg');
    });

    testWidgets('entries age out while the app stays open', (tester) async {
      var clock = now;
      await pumpApp(
        tester,
        clock: () => clock,
        settings: testSettings.copyWith(
          historyRetention: HistoryRetention.week,
        ),
        history: [entry(now.subtract(const Duration(days: 6)))],
      );
      clock = now.add(const Duration(days: 2));
      await tester.tap(find.byTooltip('History'));
      await settle(tester);
      expect(find.text('No transfers yet'), findsOneWidget);
    });

    testWidgets('entries hold no paths, addresses or fingerprints', (
      tester,
    ) async {
      final store = MemoryJsonStore();
      final backend = await pumpApp(
        tester,
        pick: const [r'C:\Users\me\Private\report.pdf', '/home/me/notes.txt'],
        historyStore: store,
      );
      backend.emit(NodeEvent.deviceFound(device: phone()));
      await settle(tester);
      await tester.tap(find.text('Pixel'));
      await settle(tester);
      final id = backend.sendCalls.single.id;
      backend.update(
        id,
        const SendUpdate.failed(reason: SendFailure.unreachable, message: 'x'),
      );
      await settle(tester);
      final saved = jsonEncode(store.value);
      expect(
        saved,
        allOf(contains('"label":"report.pdf"'), contains('"more":1')),
      );
      for (final secret in [
        r'C:\\Users',
        '/home/me',
        'Private',
        '192.168.1.30',
        phoneFingerprint,
        phoneFingerprint.substring(0, 8),
      ]) {
        expect(saved, isNot(contains(secret)));
      }
    });
  });

  test('the folder Way2Go runs from cannot be the save folder', () async {
    final root = await Directory.systemTemp.createTemp('way2go-save');
    addTearDown(() => root.delete(recursive: true));
    final program = await Directory('${root.path}/Way2Go').create();
    Future<bool> usable(String path) =>
        canSaveIn(Directory('${root.path}$path'), programDir: program.path);

    expect(await usable('/Way2Go'), isFalse);
    expect(await usable('/Way2Go/data/..'), isFalse);
    // The core keeps files out of the program's folder when the save folder holds it.
    expect(await usable(''), isTrue);
    expect(await usable('/Way2Go/Received'), isTrue);
    expect(await usable('/New'), isTrue);
    expect(Directory('${root.path}/New').existsSync(), isTrue);
  });
}
