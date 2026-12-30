// Taps that come at the wrong moment, settings that change at the same time, and files that are damaged:
// none of them may trust a device, send files, or replace what the user chose.

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:way2go/src/identity_store.dart';
import 'package:way2go/src/json_store.dart';
import 'package:way2go/src/rust/api/types.dart';
import 'package:way2go/src/secure_store.dart';
import 'package:way2go/src/state/nearby.dart';
import 'package:way2go/src/state/providers.dart';
import 'package:way2go/src/state/settings.dart';
import 'package:way2go/src/state/trusted.dart';

import 'fake_backend.dart';
import 'helpers.dart';

ProviderContainer containerOf(WidgetTester tester) =>
    ProviderScope.containerOf(tester.element(find.byType(Scaffold).first));

NodeEvent offer(String session) => NodeEvent.incomingOffer(
  session: session,
  fingerprint: phoneFingerprint,
  senderName: 'Pixel',
  senderKind: DeviceKind.phone,
  verificationCode: 'QWER5678TYUI',
  files: [file('1', 'a.jpg', 1024)],
  totalSize: BigInt.from(1024),
  enoughSpace: true,
  ampleSpace: true,
);

/// Takes its time to switch receiving on or off.
class SlowBackend extends FakeBackend {
  SlowBackend() : super(fingerprint: myFingerprint);

  final gate = Completer<void>();

  @override
  Future<void> setReceiving({required bool on}) async {
    await gate.future;
    return super.setReceiving(on: on);
  }
}

/// Like Android's secure storage after its Keystore key is gone: nothing works until it is wiped.
class LostKeyStore extends MemorySecretStore {
  LostKeyStore() {
    failReads = failWrites = true;
  }
}

void main() {
  testWidgets('a stray tap does not trust the device of a new offer', (
    tester,
  ) async {
    final backend = await pumpApp(tester);
    await settle(tester);
    backend.emit(offer('s1'));
    for (var i = 0; i < 18; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    final trust = find.text('Codes match, trust this device');
    await tester.ensureVisible(trust);
    await tester.tap(trust, warnIfMissed: false);
    await tester.pump(const Duration(milliseconds: 50));
    expect(containerOf(tester).read(trustedProvider), isEmpty);

    await tester.pump(const Duration(seconds: 1));
    await tester.tap(trust);
    await settle(tester);
    expect(containerOf(tester).read(trustedProvider).keys, [phoneFingerprint]);
  });

  testWidgets('a tap on "Cancel transfer" does not confirm the code', (
    tester,
  ) async {
    final backend = await pumpApp(tester);
    backend.emit(NodeEvent.deviceFound(device: phone()));
    await settle(tester);
    await tester.tap(find.text('Pixel'));
    await settle(tester);
    final id = backend.sendCalls.last.id;
    final cancel = tester.getCenter(find.text('Cancel transfer'));
    backend.update(
      id,
      SendUpdate.confirmCode(
        fingerprint: phoneFingerprint,
        verificationCode: 'ABCD1234WXYZ',
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 16));
    await tester.tapAt(cancel);
    await tester.pump();
    expect(backend.confirmedSends, isEmpty);

    await tester.pump(const Duration(seconds: 1));
    await tester.tap(find.text('Codes match, send'));
    await tester.pump();
    expect(backend.confirmedSends, [id]);
  });

  testWidgets('a double click on "Accept" does not cancel', (tester) async {
    final backend = await pumpApp(tester);
    await settle(tester);
    backend.emit(offer('s1'));
    await settle(tester);
    final accept = tester.getCenter(find.text('Accept'));
    await tester.tapAt(accept);
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('Cancel transfer'), findsOneWidget);
    await tester.tapAt(accept);
    await tester.tapAt(tester.getCenter(find.text('Cancel transfer')));
    await tester.pump();
    expect(backend.cancelledIncoming, isEmpty);
    await tester.pump(const Duration(seconds: 1));
    await tester.tap(find.text('Cancel transfer'));
    await tester.pump();
    expect(backend.cancelledIncoming, ['s1']);
  });

  test('two settings changed at once both count', () async {
    final backend = SlowBackend();
    final container = ProviderContainer(
      overrides: [
        backendProvider.overrideWithValue(backend),
        initialSettingsProvider.overrideWithValue(testSettings),
      ],
    );
    addTearDown(container.dispose);
    final settings = container.read(settingsProvider.notifier);
    final both = [
      settings.apply((s) => s.copyWith(receiving: false)),
      settings.apply((s) => s.copyWith(onlyTrusted: true)),
    ].wait;
    backend.gate.complete();
    await both;
    expect(backend.receivingCalls, [false]);
    expect(container.read(settingsProvider).receiving, isFalse);
    expect(container.read(settingsProvider).onlyTrusted, isTrue);
  });

  testWidgets('only a few devices are listed as needing another version', (
    tester,
  ) async {
    final backend = await pumpApp(tester);
    await settle(tester);
    for (var i = 0; i < 300; i++) {
      backend.emit(
        NodeEvent.deviceIncompatible(
          ip: '10.0.${i ~/ 250}.${i % 250}',
          name: 'x$i',
          version: 9,
        ),
      );
    }
    await tester.pump();
    Map<String, String> listed() =>
        containerOf(tester).read(nearbyProvider).incompatible;
    expect(listed().values, ['x295', 'x296', 'x297', 'x298', 'x299']);
    // One that was updated is not listed any longer.
    final ip = phone().ip;
    backend
      ..emit(NodeEvent.deviceIncompatible(ip: ip, name: 'Pixel', version: 9))
      ..emit(NodeEvent.deviceFound(device: phone()));
    await tester.pump();
    expect(listed().containsKey(ip), isFalse);
    expect(listed(), hasLength(4));
  });

  group('identity', () {
    IdentityStore storeWith(SecretStore secrets, JsonStore record) =>
        IdentityStore(
          secrets: secrets,
          record: record,
          fingerprintOf: (_) async => 'ab' * 32,
          create: () async =>
              StoredIdentity(secret: Uint8List(4), fingerprint: 'ab' * 32),
        );

    test('is not replaced because its record is damaged too', () async {
      final dir = await Directory.systemTemp.createTemp('way2go');
      addTearDown(() => dir.delete(recursive: true));
      final file = File('${dir.path}/identity.json')
        ..writeAsStringSync('\u0000\u0000');
      final store = storeWith(MemorySecretStore(), FileJsonStore(file));
      await expectLater(store.load(), throwsA(isA<IdentityUnavailable>()));
    });

    test('can be reset after the key of secure storage is lost', () async {
      final record = MemoryJsonStore({'v': 1, 'fingerprint': 'cd' * 32});
      final store = storeWith(LostKeyStore(), record);
      await expectLater(store.load(), throwsA(isA<IdentityUnavailable>()));
      final made = await store.reset();
      expect(made.fingerprint, 'ab' * 32);
      expect((await store.load()).fingerprint, 'ab' * 32);
    });
  });

  test('a damaged file is kept when it is written again', () async {
    final dir = await Directory.systemTemp.createTemp('way2go');
    addTearDown(() => dir.delete(recursive: true));
    final file = File('${dir.path}/trusted.json')
      ..writeAsStringSync('{"v":1,"dev');
    final store = FileJsonStore(file);
    expect(await store.read(), isNull);
    await store.write({'v': 1});
    await store.write({'v': 2});
    expect(await store.read(), {'v': 2});
    expect(File('${file.path}.bak').readAsStringSync(), '{"v":1,"dev');
  });
}
