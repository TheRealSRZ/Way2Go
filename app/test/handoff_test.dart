import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:way2go/src/handoff.dart';
import 'package:way2go/src/rust/api/types.dart';
import 'package:way2go/src/text_tools.dart';

import 'fake_backend.dart';
import 'helpers.dart';

class FakeHandoff implements FileHandoff {
  late void Function(HandoffEvent) emit;
  final discarded = <int>[];

  @override
  Future<void> listen(void Function(HandoffEvent) onEvent) async =>
      emit = onEvent;

  @override
  Future<void> discard(int shareId) async => discarded.add(shareId);
}

void main() {
  late FakeHandoff handoff;

  Future<FakeBackend> pump(WidgetTester tester) async {
    handoff = FakeHandoff();
    final backend = await pumpApp(tester, handoff: handoff);
    backend.emit(NodeEvent.deviceFound(device: phone()));
    await settle(tester);
    return backend;
  }

  Future<void> emit(WidgetTester tester, HandoffEvent event) async {
    handoff.emit(event);
    await settle(tester);
  }

  const share = HandoffReady(
    paths: ['/cache/shared/1/a.jpg', '/cache/shared/1/b.jpg'],
    shareId: 1,
  );

  testWidgets('dropped files go to the device picked next, once', (
    tester,
  ) async {
    final backend = await pump(tester);
    await emit(
      tester,
      const HandoffReady(paths: [r'C:\Users\me\Trip', r'C:\a.txt']),
    );
    expect(find.text('2 items ready to send'), findsOneWidget);
    expect(find.textContaining('Trip, a.txt'), findsOneWidget);
    expect(backend.sendCalls, isEmpty);

    await tapVisible(tester, find.text('Pixel'));
    await settle(tester);
    expect(backend.sendCalls.single.paths, [r'C:\Users\me\Trip', r'C:\a.txt']);
    expect(backend.sendCalls.single.target.verified, isFalse);

    // The next send asks for files again.
    backend.update(1, const SendUpdate.done());
    await settle(tester);
    await tester.tap(find.text('Done'));
    await settle(tester);
    expect(find.byKey(const Key('ready-files')), findsNothing);
    await tapVisible(tester, find.text('Pixel'));
    await settle(tester);
    expect(backend.sendCalls.last.paths, ['/tmp/photo.jpg']);
  });

  testWidgets('a share waits for its copies, then can be sent', (tester) async {
    final backend = await pump(tester);
    await emit(tester, const HandoffPreparing(shareId: 1, count: 2));
    expect(find.text('Getting 2 items ready…'), findsOneWidget);
    await tapVisible(tester, find.text('Pixel'));
    await settle(tester);
    expect(find.textContaining('still being prepared'), findsOneWidget);
    expect(backend.sendCalls, isEmpty);

    await emit(tester, share);
    await tapVisible(tester, find.text('Pixel'));
    await settle(tester);
    expect(backend.sendCalls.single.paths, share.paths);
    expect(handoff.discarded, isEmpty);
  });

  testWidgets('copies are kept for a retry and deleted when sent', (
    tester,
  ) async {
    final backend = await pump(tester);
    await emit(tester, share);
    await tapVisible(tester, find.text('Pixel'));
    await settle(tester);
    backend.update(
      1,
      const SendUpdate.failed(reason: SendFailure.unreachable, message: ''),
    );
    await settle(tester);
    expect(handoff.discarded, isEmpty);

    await tester.tap(find.text('Try again'));
    await settle(tester);
    expect(backend.sendCalls.last.paths, share.paths);
    expect(handoff.discarded, isEmpty);

    backend.update(2, const SendUpdate.done());
    await settle(tester);
    expect(handoff.discarded, [1]);
  });

  testWidgets('copies are deleted when a failed send is closed', (
    tester,
  ) async {
    final backend = await pump(tester);
    await emit(tester, share);
    await tapVisible(tester, find.text('Pixel'));
    await settle(tester);
    backend.update(
      1,
      const SendUpdate.failed(reason: SendFailure.declined, message: ''),
    );
    await settle(tester);
    await tester.tap(find.text('Close'));
    await settle(tester);
    expect(handoff.discarded, [1]);
  });

  testWidgets('a share can be turned down or replaced', (tester) async {
    await pump(tester);
    await emit(tester, share);
    await emit(
      tester,
      const HandoffReady(paths: ['/cache/shared/2/c.jpg'], shareId: 2),
    );
    expect(handoff.discarded, [1]);
    expect(find.text('1 item ready to send'), findsOneWidget);
    await tester.tap(find.text("Don't send"));
    await settle(tester);
    expect(handoff.discarded, [1, 2]);
    expect(find.byKey(const Key('ready-files')), findsNothing);
  });

  testWidgets('says what went wrong with a share', (tester) async {
    await pump(tester);
    await emit(tester, const HandoffFailed(HandoffProblem.noFiles));
    expect(find.text('Nothing to send in that share'), findsOneWidget);
    await emit(tester, const HandoffFailed(HandoffProblem.textTooLong));
    expect(find.text('That text is too long'), findsOneWidget);
    await emit(tester, const HandoffFailed(HandoffProblem.noSpace));
    expect(find.textContaining('needs free space'), findsOneWidget);
    await tester.tap(find.text('Dismiss'));
    await settle(tester);
    expect(find.byKey(const Key('ready-files')), findsNothing);

    await emit(
      tester,
      const HandoffReady(paths: ['/cache/shared/3/a'], shareId: 3, skipped: 2),
    );
    expect(find.text('2 items could not be read and are left out.'), findsOne);
  });

  testWidgets('new files bring back the home screen, but not over an offer', (
    tester,
  ) async {
    final backend = await pump(tester);
    await tester.tap(find.byTooltip('Settings'));
    await settle(tester);
    expect(find.text('2 items ready to send'), findsNothing);
    await emit(tester, share);
    expect(find.text('2 items ready to send'), findsOneWidget);

    backend.emit(
      NodeEvent.incomingOffer(
        session: 's1',
        fingerprint: phoneFingerprint,
        senderName: 'Pixel',
        senderKind: DeviceKind.phone,
        verificationCode: 'QWER5678TYUI',
        files: [file('1', 'a.jpg', 1024)],
        totalSize: BigInt.from(1024),
        enoughSpace: true,
        ampleSpace: true,
      ),
    );
    await settle(tester);
    expect(find.text('From Pixel'), findsOneWidget);
    await emit(tester, const HandoffReady(paths: ['/x/c.jpg'], shareId: 2));
    expect(find.text('From Pixel'), findsOneWidget);
    expect(backend.responses, isEmpty);
  });

  testWidgets('dragging files over the window says what a drop does', (
    tester,
  ) async {
    await pump(tester);
    await emit(tester, const HandoffDragging(over: true));
    expect(find.text('Drop to send with Way2Go'), findsOneWidget);
    await emit(tester, const HandoffDragging(over: false));
    expect(find.text('Drop to send with Way2Go'), findsNothing);
  });

  testWidgets('shared text goes to the device picked next, once', (
    tester,
  ) async {
    final backend = await pump(tester);
    await emit(
      tester,
      const HandoffReady(text: 'https://way2go.fyi/', shareId: 4),
    );
    expect(find.text('Text ready to send'), findsOneWidget);
    // The user sees what the other app shared, before choosing who gets it.
    expect(find.text('https://way2go.fyi/'), findsOneWidget);
    expect(backend.textCalls, isEmpty);

    await tapVisible(tester, find.text('Pixel'));
    await settle(tester);
    expect(backend.textCalls.single.text, 'https://way2go.fyi/');
    expect(backend.textCalls.single.target.verified, isFalse);
    expect(backend.sendCalls, isEmpty);
    expect(handoff.discarded, isEmpty);
    backend.update(1, const SendUpdate.done());
    await settle(tester);
    expect(handoff.discarded, [4]);
  });

  testWidgets('shared text can be dropped, and cannot disguise itself', (
    tester,
  ) async {
    await pump(tester);
    await emit(
      tester,
      const HandoffReady(text: 'pay \u202eelgoog\u202c me', shareId: 5),
    );
    expect(find.text('pay elgoog me'), findsOneWidget);
    await tester.tap(find.text("Don't send"));
    await settle(tester);
    expect(find.byKey(const Key('ready-files')), findsNothing);
    expect(handoff.discarded, [5]);
  });

  group('messages from Android', () {
    test('text arrives like files do, unless it is too long', () {
      final ready = parseShare({
        'id': 2,
        'status': 'ready',
        'text': 'hello',
      }) as HandoffReady;
      expect((ready.text, ready.shareId), ('hello', 2));
      expect(ready.paths, isEmpty);
      for (final long in ['x' * (maxTextBytes + 1), '\u6587' * 22000]) {
        final failed = parseShare({
          'id': 3,
          'status': 'ready',
          'text': long,
        }) as HandoffFailed;
        expect(failed.problem, HandoffProblem.textTooLong);
      }
      expect(
        (parseShare({
          'id': 4,
          'status': 'failed',
          'reason': 'textTooLong',
        }) as HandoffFailed).problem,
        HandoffProblem.textTooLong,
      );
    });

    test('odd ones are ignored', () {
      expect(parseShare(null), isNull);
      expect(parseShare('x'), isNull);
      expect(parseShare({'status': 'ready'}), isNull);
      expect(
        parseShare({'id': 1, 'status': 'ready', 'paths': <Object>[]}),
        null,
      );
      expect(parseShare({'id': 1, 'status': 'surprise'}), isNull);
    });

    testWidgets('the share that started the app is picked up', (tester) async {
      const channel = MethodChannel('fyi.way2go.app/share');
      final calls = <MethodCall>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
        call,
      ) async {
        calls.add(call);
        return call.method == 'current'
            ? {
                'id': 7,
                'status': 'ready',
                'paths': ['/cache/shared/7/a.jpg'],
                'skipped': 1,
              }
            : null;
      });
      final events = <HandoffEvent>[];
      final shares = AndroidShares();
      await shares.listen(events.add);
      final ready = events.single as HandoffReady;
      expect((ready.shareId, ready.skipped), (7, 1));
      expect(ready.paths, ['/cache/shared/7/a.jpg']);
      await shares.discard(7);
      expect(calls.last.arguments, {'id': 7});
    });
  });
}
