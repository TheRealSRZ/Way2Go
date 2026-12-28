import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:way2go/src/json_store.dart';
import 'package:way2go/src/notices.dart';
import 'package:way2go/src/rust/api/types.dart';
import 'package:way2go/src/screens/home_screen.dart';
import 'package:way2go/src/screens/receive_screen.dart';
import 'package:way2go/src/screens/received_text_screen.dart';
import 'package:way2go/src/screens/send_screen.dart';
import 'package:way2go/src/send_flow.dart';
import 'package:way2go/src/state/history.dart';
import 'package:way2go/src/state/incoming.dart';
import 'package:way2go/src/state/outgoing.dart';
import 'package:way2go/src/state/received_texts.dart';
import 'package:way2go/src/text_tools.dart';

import 'fake_backend.dart';
import 'helpers.dart';

const _secret = 'correct horse battery staple';

class FakeTextTools implements TextTools {
  final copied = <String>[];
  final opened = <TextLink>[];
  bool browser = true;

  @override
  Future<void> copy(String text) async => copied.add(text);

  @override
  Future<bool> openLink(TextLink link) async {
    opened.add(link);
    return browser;
  }
}

NodeEvent offerText(String session, {int chars = 28}) =>
    NodeEvent.incomingOffer(
      session: session,
      fingerprint: phoneFingerprint,
      senderName: 'Pixel',
      senderKind: DeviceKind.phone,
      verificationCode: 'QWER5678TYUI',
      files: const [],
      totalSize: BigInt.zero,
      enoughSpace: true,
      ampleSpace: true,
      textChars: chars,
    );

void main() {
  late FakeTextTools tools;
  late MemoryJsonStore historyStore;

  setUp(() {
    tools = FakeTextTools();
    historyStore = MemoryJsonStore();
  });

  Future<FakeBackend> pump(
    WidgetTester tester, {
    KindChooser? chooser,
    bool found = true,
    DateTime Function()? clock,
  }) async {
    final backend = await pumpApp(
      tester,
      clock: clock,
      historyStore: historyStore,
      overrides: [
        textToolsProvider.overrideWithValue(tools),
        kindChooserProvider.overrideWithValue(chooser),
      ],
    );
    if (found) backend.emit(NodeEvent.deviceFound(device: phone()));
    await settle(tester);
    return backend;
  }

  ProviderContainer container(WidgetTester tester) => ProviderScope.containerOf(
    tester.element(find.byType(HomeScreen, skipOffstage: false)),
  );

  /// Accepts text on offer and lets it arrive.
  Future<void> receive(
    WidgetTester tester,
    FakeBackend backend, {
    String session = 's1',
    String text = _secret,
    int hidden = 0,
    TextLink? link,
  }) async {
    backend.emit(offerText(session));
    await settle(tester);
    await tester.tap(find.text('Accept'));
    backend.emit(
      NodeEvent.incomingText(
        session: session,
        text: ReceivedText(text: text, hidden: hidden, link: link),
      ),
    );
    await settle(tester);
  }

  test('the limit is the one of the core', () {
    final source = File('../core/src/transfer/protocol.rs').readAsStringSync();
    expect(maxTextBytes, 64 << 10);
    expect(source, contains('pub const MAX_TEXT_BYTES: usize = 64 << 10;'));
    expect(isTextTooLong('x' * maxTextBytes), isFalse);
    expect(isTextTooLong('x' * (maxTextBytes + 1)), isTrue);
    expect(isTextTooLong('\u00e9' * (maxTextBytes ~/ 2)), isFalse);
    expect(isTextTooLong('\u00e9' * (maxTextBytes ~/ 2 + 1)), isTrue);
  });

  group('writing', () {
    testWidgets('text first, then the device', (tester) async {
      final backend = await pump(tester);
      await tapVisible(tester, find.text('Write text'));
      await settle(tester);
      await tester.enterText(find.byType(TextField), _secret);
      await tester.tap(find.text('Choose a device'));
      await settle(tester);
      expect(find.text('Text ready to send'), findsOneWidget);
      expect(backend.textCalls, isEmpty);

      await tapVisible(tester, find.text('Pixel'));
      await settle(tester);
      expect(backend.textCalls.single.text, _secret);
      expect(find.byKey(const Key('ready-files')), findsNothing);
    });

    testWidgets('picking files takes as many taps as before', (tester) async {
      final backend = await pump(tester);
      await tapVisible(tester, find.text('Pixel'));
      await settle(tester);
      expect(backend.sendCalls.single.paths, ['/tmp/photo.jpg']);
    });

    testWidgets('on Windows, text is one of the choices', (tester) async {
      final backend = await pump(tester, chooser: chooseKind);
      await tapVisible(tester, find.text('Pixel'));
      await settle(tester);
      expect(find.text('Choose files'), findsOneWidget);
      expect(find.text('Choose a folder'), findsOneWidget);
      await tester.tap(find.text('Write text or paste a link'));
      await settle(tester);
      await tester.enterText(find.byType(TextField), _secret);
      await tester.tap(find.text('Send to Pixel'));
      await settle(tester);
      expect(backend.textCalls.single.text, _secret);
      expect(find.byType(SendScreen), findsOneWidget);
    });

    testWidgets('going back sends nothing', (tester) async {
      final backend = await pump(tester, chooser: chooseKind);
      await tapVisible(tester, find.text('Pixel'));
      await settle(tester);
      await tester.tap(find.text('Write text or paste a link'));
      await settle(tester);
      await tester.enterText(find.byType(TextField), _secret);
      await tester.pageBack();
      await settle(tester);
      expect(find.byType(SendScreen), findsNothing);
      expect(backend.textCalls, isEmpty);
      expect(backend.sendCalls, isEmpty);
    });

    testWidgets('text is still there after going back, until it is used', (
      tester,
    ) async {
      await pump(tester);
      Future<void> write() async {
        await tapVisible(tester, find.text(en.writeText));
        await settle(tester);
      }

      await write();
      await tester.enterText(find.byType(TextField), _secret);
      await tester.pageBack();
      await settle(tester);
      await write();
      expect(find.text(_secret), findsOneWidget);
      await tester.tap(find.text(en.chooseDevice));
      await settle(tester);
      await write();
      expect(find.text(_secret), findsNothing);
    });

    testWidgets('Paste, Ctrl+Enter, nothing and too much', (tester) async {
      String? clipboard;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async => call.method == 'Clipboard.getData' && clipboard != null
            ? {'text': clipboard}
            : null,
      );
      final backend = await pump(tester);
      await tapVisible(tester, find.text('Write text'));
      await settle(tester);
      await tester.tap(find.text('Choose a device'));
      await settle(tester);
      expect(find.text('Type or paste something first.'), findsOneWidget);
      // An empty clipboard changes nothing.
      await tester.tap(find.text('Paste'));
      await settle(tester);

      clipboard = 'https://way2go.fyi/';
      await tester.tap(find.text('Paste'));
      await settle(tester);
      expect(find.text('https://way2go.fyi/'), findsOneWidget);
      expect(find.text('Type or paste something first.'), findsNothing);

      clipboard = 'x' * (maxTextBytes + 1);
      await tester.tap(find.text('Paste'));
      await settle(tester);
      expect(find.textContaining('That text is too long.'), findsOneWidget);
      expect(find.text('https://way2go.fyi/'), findsOneWidget);

      await tester.sendKeyDownEvent(LogicalKeyboardKey.control);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.control);
      await settle(tester);
      expect(find.text('Text ready to send'), findsOneWidget);
      expect(backend.textCalls, isEmpty);
    });
  });

  group('sending', () {
    Future<(FakeBackend, int)> start(WidgetTester tester) async {
      final backend = await pump(tester);
      final id = container(tester)
          .read(sendQueueProvider.notifier)
          .add(phone(), const [], text: _secret);
      tester
          .state<NavigatorState>(find.byType(Navigator).first)
          .push(MaterialPageRoute<void>(builder: (_) => SendScreen(id: id)))
          .ignore();
      await settle(tester);
      return (backend, id);
    }

    OutgoingTransfer only(WidgetTester tester) =>
        container(tester).read(sendQueueProvider).single;

    testWidgets('waits for the code like files, then says it arrived', (
      tester,
    ) async {
      final (backend, _) = await start(tester);
      backend.update(
        1,
        SendUpdate.confirmCode(
          fingerprint: phoneFingerprint,
          verificationCode: 'QWER5678TYUI',
        ),
      );
      await settle(tester);
      await tester.tap(find.text('Codes match, send'));
      await settle(tester);
      expect(backend.confirmedSends, [1]);
      backend
        ..update(1, const SendUpdate.accepted())
        ..update(1, const SendUpdate.done());
      await settle(tester);
      expect(find.text('Text sent'), findsOneWidget);
      expect(find.textContaining('%'), findsNothing);
      // Nobody needs it any more.
      expect(only(tester).isText, isTrue);
      expect(only(tester).text, isNull);
    });

    testWidgets('a PIN and another try send the same text', (tester) async {
      final (backend, id) = await start(tester);
      Future<void> fail(int run, SendFailure reason) async {
        backend.update(run, SendUpdate.failed(reason: reason, message: 'x'));
        await settle(tester);
      }

      await fail(1, SendFailure.pinRequired);
      await tester.tap(find.text('Enter PIN'));
      await settle(tester);
      await tester.enterText(find.byType(TextField), '4821');
      await tester.tap(find.text('Send with PIN'));
      await settle(tester);
      expect(backend.textCalls.last.pin, '4821');
      expect(backend.textCalls.last.text, _secret);

      await fail(2, SendFailure.declined);
      await tester.tap(find.text('Try again'));
      await settle(tester);
      expect(backend.textCalls.length, 3);

      // Trying again cannot help here.
      await fail(3, SendFailure.textNotSupported);
      expect(
        find.textContaining('Pixel needs a newer Way2Go to receive text.'),
        findsOneWidget,
      );
      expect(find.text('Try again'), findsNothing);
      container(tester).read(sendQueueProvider.notifier).dismiss(id);
      expect(container(tester).read(sendQueueProvider), isEmpty);
    });
  });

  group('receiving', () {
    testWidgets('asks first and says only how long the text is', (
      tester,
    ) async {
      final backend = await pump(tester);
      backend.emit(offerText('s1'));
      await settle(tester);
      expect(find.text('Pixel wants to send you text'), findsOneWidget);
      expect(find.text('The text has 28 characters.'), findsOneWidget);
      expect(find.text('QWER 5678 TYUI'), findsOneWidget);
      await tester.tap(find.text('Decline'));
      await settle(tester);
      expect(backend.responses, [('s1', false)]);
      expect(find.byType(ReceiveScreen), findsNothing);
      expect(container(tester).read(receivedTextsProvider), isEmpty);
    });

    testWidgets('Accept does nothing for the first moment, as for files', (
      tester,
    ) async {
      final backend = await pump(tester);
      backend.emit(offerText('s1'));
      await tester.pump();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(find.text('Accept'), warnIfMissed: false);
      expect(backend.responses, isEmpty);
      await settle(tester);
    });

    testWidgets('shows the text, and copies only when told to', (tester) async {
      final backend = await pump(tester);
      await receive(tester, backend, text: 'two\nlines', hidden: 3);
      expect(find.text('two\nlines'), findsOneWidget);
      expect(find.text('3 hidden characters were left out.'), findsOneWidget);
      expect(find.text('Open link'), findsNothing);
      expect(tools.copied, isEmpty);
      expect(tools.opened, isEmpty);

      await tester.tap(find.text('Copy'));
      await tester.pump();
      expect(tools.copied, ['two\nlines']);
      expect(find.text('Copied'), findsOneWidget);
      await tester.pump(const Duration(seconds: 3));
      expect(find.text('Copy'), findsOneWidget);

      await tester.tap(find.text('Done'));
      await settle(tester);
      expect(find.byType(ReceivedTextScreen), findsNothing);
      expect(find.byType(ReceiveScreen), findsNothing);
      expect(container(tester).read(receivedTextsProvider), isEmpty);
    });

    testWidgets('a selection is copied the same way, and goes nowhere else', (
      tester,
    ) async {
      final backend = await pump(tester);
      await receive(tester, backend, text: 'password');
      await tester.longPress(find.text('password'));
      await settle(tester);
      await tester.tap(find.text('Select all'));
      await settle(tester);
      expect(find.text('Share'), findsNothing);
      expect(find.text('Search Web'), findsNothing);
      await tester.tap(
        find.descendant(
          of: find.byType(AdaptiveTextSelectionToolbar),
          matching: find.text('Copy'),
        ),
      );
      await tester.pump();
      expect(tools.copied, ['password']);
      await settle(tester);
    });

    testWidgets('a link opens only when told to, after showing its site', (
      tester,
    ) async {
      const link = TextLink(
        address: 'https://xn--pypal-4ve.example/login',
        host: 'xn--pypal-4ve.example',
      );
      final backend = await pump(tester);
      await receive(
        tester,
        backend,
        text: 'https://p\u0430ypal.example/login',
        link: link,
      );
      expect(find.text('xn--pypal-4ve.example'), findsOneWidget);
      // A tap on the text itself opens nothing.
      await tester.tap(find.byKey(const Key('received-text')));
      await settle(tester);
      expect(tools.opened, isEmpty);

      await tester.tap(find.text('Open link'));
      await settle(tester);
      expect(tools.opened, [link]);
      tools.browser = false;
      await tester.tap(find.text('Open link'));
      await settle(tester);
      expect(find.textContaining('No browser opened the link.'), findsOne);
    });

    testWidgets('the next offer cannot take unread text away', (tester) async {
      final backend = await pump(tester);
      await receive(tester, backend);
      backend.emit(offerText('s2'));
      await settle(tester);
      expect(find.byType(ReceiveScreen), findsOneWidget);
      await tester.tap(find.text('Decline'));
      await settle(tester);
      expect(find.text(_secret), findsOneWidget);

      // Going back keeps it on the home screen, which does not show what it says.
      await tester.pageBack();
      await settle(tester);
      expect(find.byKey(const Key('received-texts')), findsOneWidget);
      expect(find.text(_secret), findsNothing);
      await tapVisible(tester, find.text('Text from Pixel'));
      await settle(tester);
      expect(find.text(_secret), findsOneWidget);
      await tester.pageBack();
      await settle(tester);
      await tester.tap(find.byTooltip('Dismiss'));
      await settle(tester);
      expect(find.byKey(const Key('received-texts')), findsNothing);
    });

    testWidgets('many texts leave room for the devices', (tester) async {
      final backend = await pump(tester);
      for (final session in ['s1', 's2', 's3', 's4']) {
        await receive(tester, backend, session: session);
        await tester.pageBack();
        await settle(tester);
      }
      expect(find.text('Text from Pixel'), findsNWidgets(2));
      await tapVisible(tester, find.text(en.showAllTexts(4)));
      await settle(tester);
      expect(find.text('Text from Pixel'), findsNWidgets(4));
      expect(find.textContaining('Today, '), findsWidgets);
    });

    testWidgets('a transfer that waits for its sender goes on below it', (
      tester,
    ) async {
      final backend = await pump(tester);
      backend.emit(
        NodeEvent.incomingOffer(
          session: 'files',
          fingerprint: phoneFingerprint,
          senderName: 'Pixel',
          senderKind: DeviceKind.phone,
          verificationCode: 'QWER5678TYUI',
          files: [file('1', 'video.mp4', 1000)],
          totalSize: BigInt.from(1000),
          enoughSpace: true,
          ampleSpace: true,
        ),
      );
      await settle(tester);
      await tester.tap(find.text('Accept'));
      backend.emit(
        const NodeEvent.incomingInterrupted(session: 'files', fileId: '1'),
      );
      await settle(tester);
      await receive(tester, backend);
      expect(find.text(_secret), findsOneWidget);
      final current = container(tester).read(incomingProvider);
      expect((current?.session, current?.waitingForSender), ('files', true));
      await tester.tap(find.text('Done'));
      await settle(tester);
      expect(find.byType(ReceiveScreen), findsOneWidget);
      expect(find.textContaining('Waiting for the sender'), findsOneWidget);
    });

    testWidgets('text nobody accepted is not shown', (tester) async {
      final backend = await pump(tester);
      backend.emit(
        const NodeEvent.incomingText(
          session: 'unknown',
          text: ReceivedText(text: _secret, hidden: 0),
        ),
      );
      await settle(tester);
      expect(container(tester).read(receivedTextsProvider), isEmpty);
      expect(find.text(_secret), findsNothing);
    });
  });

  testWidgets('history says that it was text, never what or how long', (
    tester,
  ) async {
    // The real time has the length of the text in its digits now and then.
    final backend = await pump(
      tester,
      clock: () => DateTime.utc(2026, 9, 30, 12),
    );
    await receive(tester, backend);
    container(tester)
        .read(sendQueueProvider.notifier)
        .add(phone(), const [], text: _secret);
    await settle(tester);
    backend.update(1, const SendUpdate.done());
    await settle(tester);
    backend.emit(offerText('s2'));
    await settle(tester);
    await tester.tap(find.text('Decline'));
    await settle(tester);

    final entries = container(tester).read(historyProvider);
    expect(entries.map((e) => (e.isText, e.outcome, e.direction)), [
      (true, TransferOutcome.declined, TransferDirection.received),
      (true, TransferOutcome.completed, TransferDirection.sent),
      (true, TransferOutcome.completed, TransferDirection.received),
    ]);
    final saved = await historyStore.read();
    expect('$saved', isNot(contains('horse')));
    expect('$saved', isNot(contains('28')));
    expect(HistoryEntry.fromJson(entries.first.toJson())?.isText, isTrue);

    await tester.tap(find.text('Done'));
    await settle(tester);
    await tester.tap(find.byTooltip('History'));
    await settle(tester);
    expect(find.text('Text'), findsNWidgets(3));
  });

  test('notifications do not say what the text says or how long it is', () {
    IncomingTransfer incoming(IncomingStatus status) => IncomingTransfer(
      session: 's1',
      senderName: 'Pixel',
      senderKind: DeviceKind.phone,
      fingerprint: phoneFingerprint,
      verificationCode: 'QWER5678TYUI',
      files: const [],
      totalSize: 0,
      textChars: 28,
      status: status,
    );
    OutgoingTransfer outgoing(SendStatus status, [SendFailure? failure]) =>
        OutgoingTransfer(
          id: 1,
          run: status.index * 20 + (failure?.index ?? 0) + 1,
          device: phone(),
          paths: const [],
          text: _secret,
          status: status,
          failure: failure,
        );

    final asking = describeOffer(en, incoming(IncomingStatus.asking))!;
    expect(asking.title, 'Pixel wants to send you text');
    expect(asking.text, 'Open Way2Go to check the code and accept.');
    // Before the codes are compared, nobody knows.
    expect(
      describeOffer(en, incoming(IncomingStatus.verifying))?.title,
      'Pixel wants to send you something',
    );
    // It is on screen as soon as it is accepted: no service, no notification.
    for (final status in [IncomingStatus.receiving, IncomingStatus.finished]) {
      expect(describeTransfers(en, incoming(status), null), isNull);
      expect(describeReceived(en, incoming(status), accepted: true), isNull);
    }

    final all = [
      for (final l10n in [en, ms, zh]) ...[
        for (final status in SendStatus.values)
          describeTransfers(l10n, null, outgoing(status))?.toString(),
        for (final (status, failure) in [
          (SendStatus.done, null),
          (SendStatus.failed, SendFailure.declined),
          (SendStatus.failed, SendFailure.textNotSupported),
        ])
          describeSent(l10n, outgoing(status, failure)).toString(),
      ],
    ].nonNulls.toList();
    expect(all.where((s) => s.contains('horse') || s.contains('28')), isEmpty);
    expect(all, contains(contains('Text sent, To Pixel')));
    expect(all, contains(contains('Pixel did not accept the text')));
    expect(all, contains(contains('The text was not sent to Pixel')));
    // Nothing to measure.
    expect(
      describeTransfers(en, null, outgoing(SendStatus.sending))?.percent,
      isNull,
    );
  });

  group('the Android side', () {
    test('is asked to mark what is copied as sensitive', () {
      final source = File(
        'android/app/src/main/kotlin/fyi/way2go/app/TextTools.kt',
      ).readAsStringSync();
      expect(source, contains('putBoolean(IS_SENSITIVE, true)'));
      expect(source, contains('Intent.CATEGORY_BROWSABLE'));
    });
  });
}
