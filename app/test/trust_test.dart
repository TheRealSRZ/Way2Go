import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:way2go/src/json_store.dart';
import 'package:way2go/src/rust/api/types.dart';
import 'package:way2go/src/state/trusted.dart';
import 'package:way2go/src/widgets/trust.dart';

import 'fake_backend.dart';
import 'helpers.dart';

const code = 'QWER5678TYUI';
final impostorFingerprint = 'bb' * 32;

TrustedDevice trustedPixel({String? nickname}) => TrustedDevice(
  fingerprint: phoneFingerprint,
  name: 'Pixel',
  nickname: nickname,
  kind: DeviceKind.phone,
  verifiedAt: DateTime(2026, 12, 1, 10),
);

NodeEvent offerFrom({String? fingerprint, String name = 'Pixel'}) =>
    NodeEvent.incomingOffer(
      session: 's1',
      fingerprint: fingerprint ?? phoneFingerprint,
      senderName: name,
      senderKind: DeviceKind.phone,
      verificationCode: code,
      files: [file('1', 'a.jpg', 1024)],
      totalSize: BigInt.from(1024),
      enoughSpace: true,
    );

/// Taps the Pixel in the list and reports the channel as up with [code].
Future<int> sendToPixel(
  WidgetTester tester,
  FakeBackend backend, {
  NearbyDevice? device,
}) async {
  backend.emit(NodeEvent.deviceFound(device: device ?? phone()));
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
  backend.update(
    id,
    SendUpdate.connected(
      fingerprint: (device ?? phone()).fingerprint,
      verificationCode: code,
    ),
  );
  await settle(tester);
  return id;
}

Future<void> openTrustedPage(WidgetTester tester) async {
  await tester.tap(find.byTooltip('Settings'));
  await settle(tester);
  await tapVisible(tester, find.text('Trusted devices'));
  await settle(tester);
}

void main() {
  group('trusting a device', () {
    testWidgets('after the codes match on the receive prompt', (tester) async {
      final store = MemoryJsonStore();
      final backend = await pumpApp(tester, trustedStore: store);
      backend.emit(offerFrom());
      await settle(tester);
      expect(find.text('QWER 5678 TYUI'), findsOneWidget);
      expect(find.byKey(const Key('trusted-badge')), findsNothing);

      await tester.tap(find.text('Codes match, trust this device'));
      await settle(tester);
      expect(find.byKey(const Key('trusted-badge')), findsWidgets);
      expect(find.text('Codes match, trust this device'), findsNothing);

      final saved = await loadTrusted(store);
      expect(saved.single.fingerprint, phoneFingerprint);
      expect(saved.single.name, 'Pixel');
      expect(saved.single.kind, DeviceKind.phone);
      // Codes belong to one connection and are never stored.
      expect(jsonEncode(store.value), isNot(contains(code)));
      // Trusting is not accepting.
      expect(backend.responses, isEmpty);
    });

    testWidgets('after the codes match on the send screen', (tester) async {
      final store = MemoryJsonStore();
      final backend = await pumpApp(tester, trustedStore: store);
      await sendToPixel(tester, backend);
      expect(find.text('QWER 5678 TYUI'), findsOneWidget);
      await tester.tap(find.text('Codes match, trust this device'));
      await settle(tester);
      expect((await loadTrusted(store)).single.fingerprint, phoneFingerprint);
    });

    testWidgets('never happens by itself', (tester) async {
      final store = MemoryJsonStore();
      final backend = await pumpApp(tester, trustedStore: store);
      backend.emit(offerFrom());
      await settle(tester);
      await tester.tap(find.text('Accept'));
      backend.emit(const NodeEvent.incomingFinished(session: 's1'));
      await settle(tester);
      await tester.tap(find.text('Done'));
      await settle(tester);
      final id = await sendToPixel(tester, backend);
      backend.update(id, const SendUpdate.done());
      await settle(tester);
      expect(store.value, isNull);
    });
  });

  group('trusted devices', () {
    testWidgets('are badged, pinned, and their code is still available', (
      tester,
    ) async {
      final backend = await pumpApp(tester, trusted: [trustedPixel()]);
      backend.emit(NodeEvent.deviceFound(device: phone()));
      await settle(tester);
      expect(find.byKey(const Key('trusted-badge')), findsOneWidget);

      await sendToPixel(tester, backend);
      expect(backend.sendCalls.single.target.fingerprint, phoneFingerprint);
      // No code to compare: Way2Go checked the identity.
      expect(find.text('QWER 5678 TYUI'), findsNothing);
      expect(find.text('Codes match, trust this device'), findsNothing);
      await tester.tap(find.text('Show verification code'));
      await settle(tester);
      expect(find.text('QWER 5678 TYUI'), findsOneWidget);
    });

    testWidgets('show Trusted on offers they send', (tester) async {
      final backend = await pumpApp(tester, trusted: [trustedPixel()]);
      backend.emit(offerFrom());
      await settle(tester);
      expect(find.byKey(const Key('trusted-badge')), findsWidgets);
      expect(find.text('QWER 5678 TYUI'), findsNothing);
      expect(find.text('Show verification code'), findsOneWidget);
    });

    testWidgets('a nickname is shown instead of the name', (tester) async {
      final store = MemoryJsonStore();
      final backend = await pumpApp(
        tester,
        trusted: [trustedPixel()],
        trustedStore: store,
      );
      await openTrustedPage(tester);
      await tester.tap(find.byTooltip('Options for Pixel'));
      await settle(tester);
      await tester.tap(find.text('Rename'));
      await settle(tester);
      await tester.enterText(find.byType(TextField), "Sam's phone");
      await tester.tap(find.text('Save nickname'));
      await settle(tester);
      expect(find.text("Sam's phone"), findsOneWidget);
      expect((await loadTrusted(store)).single.nickname, "Sam's phone");

      await tester.pageBack();
      await settle(tester);
      await tester.pageBack();
      await settle(tester);
      backend.emit(NodeEvent.deviceFound(device: phone()));
      await settle(tester);
      expect(find.text("Sam's phone"), findsOneWidget);
    });
  });

  group('identity change', () {
    testWidgets('a device using a trusted name with another key is flagged', (
      tester,
    ) async {
      final store = MemoryJsonStore();
      final backend = await pumpApp(
        tester,
        trusted: [trustedPixel()],
        trustedStore: store,
      );
      final impostor = NearbyDevice(
        fingerprint: impostorFingerprint,
        name: 'pixel ',
        kind: DeviceKind.phone,
        ip: '192.168.1.66',
        port: 52020,
      );
      backend.emit(NodeEvent.deviceFound(device: impostor));
      await settle(tester);
      expect(find.textContaining('Identity changed'), findsOneWidget);

      await tester.tap(find.text('pixel '));
      await settle(tester);
      expect(find.textContaining(identityChangedText), findsOneWidget);
      // Nothing is sent, and the trusted entry is left alone.
      expect(backend.sendCalls, isEmpty);
      await tester.tap(find.text('Close'));
      await settle(tester);
      expect(store.value, isNull);
    });

    testWidgets('a trusted device answering with another key is explained', (
      tester,
    ) async {
      final backend = await pumpApp(tester, trusted: [trustedPixel()]);
      backend.emit(NodeEvent.deviceFound(device: phone()));
      await settle(tester);
      await tester.tap(find.text('Pixel'));
      await settle(tester);
      backend.update(
        backend.sendCalls.single.id,
        const SendUpdate.failed(
          reason: SendFailure.wrongDevice,
          message: 'fingerprint mismatch',
        ),
      );
      await settle(tester);
      expect(find.byKey(const Key('identity-changed')), findsOneWidget);
      expect(find.textContaining(identityChangedText), findsOneWidget);
    });

    testWidgets('an offer from an impostor warns and cannot be trusted', (
      tester,
    ) async {
      final backend = await pumpApp(tester, trusted: [trustedPixel()]);
      backend.emit(offerFrom(fingerprint: impostorFingerprint));
      await settle(tester);
      expect(find.byKey(const Key('identity-changed')), findsOneWidget);
      expect(find.text('QWER 5678 TYUI'), findsOneWidget);
      expect(find.text('Codes match, trust this device'), findsNothing);
    });
  });

  group('managing trusted devices', () {
    testWidgets('removing one asks first, naming it', (tester) async {
      final store = MemoryJsonStore();
      await pumpApp(tester, trusted: [trustedPixel()], trustedStore: store);
      await openTrustedPage(tester);
      expect(find.text('Pixel'), findsOneWidget);

      await tester.tap(find.byTooltip('Options for Pixel'));
      await settle(tester);
      await tester.tap(find.text('Remove Pixel'));
      await settle(tester);
      expect(find.text('Remove Pixel?'), findsOneWidget);
      await tester.tap(find.text('Keep trusting'));
      await settle(tester);
      expect(find.text('Pixel'), findsOneWidget);

      await tester.tap(find.byTooltip('Options for Pixel'));
      await settle(tester);
      await tester.tap(find.text('Remove Pixel'));
      await settle(tester);
      await tester.tap(find.widgetWithText(FilledButton, 'Remove Pixel'));
      await settle(tester);
      expect(find.text('No trusted devices yet'), findsOneWidget);
      expect(await loadTrusted(store), isEmpty);
    });

    testWidgets('re-pairing removes it so it can be verified again', (
      tester,
    ) async {
      final store = MemoryJsonStore();
      await pumpApp(tester, trusted: [trustedPixel()], trustedStore: store);
      await openTrustedPage(tester);
      await tester.tap(find.byTooltip('Options for Pixel'));
      await settle(tester);
      await tester.tap(find.text('Re-pair'));
      await settle(tester);
      await tester.tap(find.text('Remove and re-pair Pixel'));
      await settle(tester);
      expect(await loadTrusted(store), isEmpty);
    });

    test('damaged and excess saved entries are dropped', () async {
      final good = trustedPixel().toJson();
      final store = MemoryJsonStore({
        'v': 1,
        'devices': [
          good,
          {...good, 'fp': 'not hex'},
          {...good, 'fp': 'AA' * 32},
          {...good, 'name': 7},
          'junk',
          good,
          for (var i = 0; i < 150; i++)
            {...good, 'fp': i.toRadixString(16).padLeft(64, '0')},
        ],
      });
      final loaded = await loadTrusted(store);
      expect(loaded.first.fingerprint, phoneFingerprint);
      expect(loaded, hasLength(TrustedDevicesNotifier.limit));
      expect(loaded.map((d) => d.fingerprint).toSet(), hasLength(100));
    });
  });

  group('only accepting from trusted devices', () {
    testWidgets('declines others without asking', (tester) async {
      final backend = await pumpApp(
        tester,
        settings: testSettings.copyWith(onlyTrusted: true),
        trusted: [trustedPixel()],
      );
      backend.emit(offerFrom(fingerprint: impostorFingerprint, name: 'Other'));
      await settle(tester);
      expect(backend.responses, [('s1', false)]);
      expect(find.text('Accept'), findsNothing);

      backend.emit(offerFrom());
      await settle(tester);
      expect(find.text('Accept'), findsOneWidget);
      expect(backend.responses, hasLength(1));
    });

    testWidgets('is off by default and can be turned on', (tester) async {
      final backend = await pumpApp(tester);
      await tester.tap(find.byTooltip('Settings'));
      await settle(tester);
      await tapVisible(tester, find.text('Only accept from trusted devices'));
      await settle(tester);
      await tester.pageBack();
      await settle(tester);
      backend.emit(offerFrom());
      await settle(tester);
      expect(backend.responses, [('s1', false)]);
    });
  });
}
