import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:way2go/src/desktop/desktop_shell.dart';
import 'package:way2go/src/json_store.dart';
import 'package:way2go/src/rust/api/types.dart';
import 'package:way2go/src/state/settings.dart';

import 'background_transfers_test.dart' show offerEvent;
import 'fake_backend.dart';
import 'helpers.dart';

/// Records what the app asks of the window, and lets tests close it.
class FakeShell implements DesktopShell {
  final calls = <String>[];
  final notices = <({String title, String text})>[];

  /// The notices that would also show while the window is in front.
  final evenInFront = <String>[];

  /// What the progress notification said, with null for each time it was removed.
  final progress = <String?>[];

  /// Titles of the notices, and when progress was removed, in order.
  final told = <String>[];
  late TrayLabels labels;
  late CloseAnswer Function() close;
  late void Function() pickQuit;

  @override
  Future<void> start({
    required TrayLabels labels,
    required CloseAnswer Function() onClose,
    required void Function() onQuit,
  }) async {
    calls.add('start');
    this.labels = labels;
    close = onClose;
    pickQuit = onQuit;
  }

  @override
  Future<void> setLabels(TrayLabels labels) async => this.labels = labels;

  @override
  Future<void> stop() async => calls.add('stop');

  @override
  Future<void> show() async => calls.add('show');

  @override
  Future<void> hide() async => calls.add('hide');

  @override
  Future<void> quit() async => calls.add('quit');

  @override
  Future<bool> notify({
    required String title,
    required String text,
    bool evenInFront = false,
  }) async {
    told.add(title);
    notices.add((title: title, text: text));
    if (evenInFront) this.evenInFront.add(title);
    return true;
  }

  @override
  Future<void> showProgress({
    required String title,
    required String text,
    required int percent,
  }) async {
    progress.add('$title, $text, $percent');
  }

  @override
  Future<void> endProgress() async {
    told.add('(progress removed)');
    progress.add(null);
  }
}

final keepRunning = find.byKey(const Key('keep-running'));
final quitWhileBusy = find.byKey(const Key('quit-while-busy'));

/// Starts the app and forgets the calls that took.
Future<(FakeBackend, FakeShell)> open(
  WidgetTester tester, {
  WhenClosed whenClosed = WhenClosed.ask,
  bool notifications = true,
  JsonStore? store,
}) async {
  final shell = FakeShell();
  final backend = await pumpApp(
    tester,
    shell: shell,
    settingsStore: store,
    settings: testSettings.copyWith(
      whenClosed: whenClosed,
      notifications: notifications,
    ),
  );
  expect(shell.calls, ['start']);
  shell.calls.clear();
  return (backend, shell);
}

/// Starts sending to the phone.
Future<int> startSend(WidgetTester tester, FakeBackend backend) async {
  backend.emit(NodeEvent.deviceFound(device: phone()));
  await settle(tester);
  await tester.tap(find.text('Pixel'));
  await settle(tester);
  return backend.sendCalls.last.id;
}

/// What Windows does to Flutter when the window is hidden or shown again.
void windowIs(WidgetTester tester, {required bool visible}) {
  final states = visible
      ? [
          AppLifecycleState.hidden,
          AppLifecycleState.inactive,
          AppLifecycleState.resumed,
        ]
      : [AppLifecycleState.inactive, AppLifecycleState.hidden];
  states.forEach(tester.binding.handleAppLifecycleStateChanged);
}

void main() {
  group('closing the window', () {
    testWidgets('asks the first time and remembers to keep running', (
      tester,
    ) async {
      final store = MemoryJsonStore();
      final (_, shell) = await open(tester, store: store);
      expect(shell.close(), CloseAnswer.stay);
      await settle(tester);
      expect(shell.calls, ['show']);
      expect(keepRunning, findsOneWidget);

      await tester.tap(find.text('Keep running'));
      await settle(tester);
      expect(shell.calls, ['show', 'hide']);
      expect((await store.read())! as Map, containsPair('whenClosed', 'keep'));

      expect(shell.close(), CloseAnswer.hide);
      await settle(tester);
      expect(keepRunning, findsNothing);
    });

    testWidgets('asks the first time and remembers to quit', (tester) async {
      final store = MemoryJsonStore();
      final (_, shell) = await open(tester, store: store);
      shell.close();
      await settle(tester);
      await tester.tap(find.text('Quit'));
      await settle(tester);
      expect(shell.calls, ['show', 'quit']);
      expect((await store.read())! as Map, containsPair('whenClosed', 'quit'));
      expect(shell.close(), CloseAnswer.quit);
    });

    testWidgets('a dismissed question changes nothing', (tester) async {
      final store = MemoryJsonStore();
      final (_, shell) = await open(tester, store: store);
      shell.close();
      await settle(tester);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await settle(tester);
      expect(keepRunning, findsNothing);
      expect(shell.calls, ['show']);
      expect(await store.read(), isNull);

      shell.close();
      await settle(tester);
      expect(keepRunning, findsOneWidget);
    });

    testWidgets('never asks twice at once', (tester) async {
      final (_, shell) = await open(tester);
      expect(shell.close(), CloseAnswer.stay);
      expect(shell.close(), CloseAnswer.stay, reason: 'before any frame');
      await settle(tester);
      expect(shell.close(), CloseAnswer.stay);
      await settle(tester);
      expect(keepRunning, findsOneWidget);
    });

    testWidgets('asks again in front of an offer that covered the question', (
      tester,
    ) async {
      final (backend, shell) = await open(tester);
      shell.close();
      await settle(tester);
      backend.emit(offerEvent());
      await settle(tester);
      expect(keepRunning, findsNothing);
      expect(find.text('Accept'), findsOneWidget);

      expect(shell.close(), CloseAnswer.stay);
      await settle(tester);
      expect(keepRunning, findsOneWidget);
      await tester.tap(find.text('Keep running'));
      await settle(tester);
      expect(keepRunning, findsNothing, reason: 'the covered one is gone too');
      expect(find.text('Accept'), findsOneWidget);
    });

    testWidgets('keeps a transfer running in the background', (tester) async {
      final (backend, shell) = await open(tester, whenClosed: WhenClosed.keep);
      await startSend(tester, backend);
      expect(shell.close(), CloseAnswer.hide);
      await settle(tester);
      expect(shell.calls, isEmpty);
      expect(backend.cancelledSends, isEmpty);
    });
  });

  group('quitting', () {
    testWidgets('from the menu ends the app at once when idle', (tester) async {
      final (_, shell) = await open(tester, whenClosed: WhenClosed.keep);
      shell.pickQuit();
      await tester.idle();
      expect(shell.calls, ['quit']);
    });

    testWidgets('asks before stopping a transfer', (tester) async {
      final (backend, shell) = await open(tester, whenClosed: WhenClosed.quit);
      final id = await startSend(tester, backend);
      expect(shell.close(), CloseAnswer.stay);
      await settle(tester);
      expect(shell.calls, ['show']);
      expect(quitWhileBusy, findsOneWidget);
      expect(shell.close(), CloseAnswer.stay);
      shell.pickQuit();
      await settle(tester);
      expect(quitWhileBusy, findsOneWidget, reason: 'one question only');

      await tester.tap(find.text('Keep Way2Go open'));
      await settle(tester);
      expect(shell.calls, isNot(contains('quit')));
      expect(backend.cancelledSends, isEmpty);

      shell.pickQuit();
      await settle(tester);
      await tester.tap(find.text('Quit and stop'));
      await tester.pump();
      expect(backend.cancelledSends, [id], reason: 'the other device is told');
      expect(shell.calls, isNot(contains('quit')));
      await tester.pump(const Duration(seconds: 1));
      expect(shell.calls.last, 'quit');
      expect(shell.notices, isEmpty);
    });

    testWidgets('stops the transfers in line without starting them', (
      tester,
    ) async {
      final (backend, shell) = await open(tester);
      await startSend(tester, backend);
      await tester.pageBack();
      await settle(tester);
      await tester.tap(find.text('Pixel').last);
      await settle(tester);
      expect(backend.sendCalls, hasLength(1), reason: 'the second waits');

      shell.close();
      await settle(tester);
      await tester.tap(find.text('Quit'));
      await settle(tester);
      expect(quitWhileBusy, findsOneWidget, reason: 'asked after the first');
      expect(keepRunning, findsNothing);
      await tester.tap(find.text('Quit and stop'));
      await settle(tester);
      await tester.pump(const Duration(seconds: 1));
      expect(shell.calls.last, 'quit');
      expect(backend.sendCalls, hasLength(1));
    });

    testWidgets('turns down an offer without asking', (tester) async {
      final (backend, shell) = await open(tester);
      backend.emit(offerEvent());
      await settle(tester);
      shell.pickQuit();
      await tester.pump(const Duration(seconds: 1));
      expect(backend.responses, [('s1', false)]);
      expect(shell.calls, ['quit']);
    });

    testWidgets('a removed app stops answering', (tester) async {
      final (_, shell) = await open(tester);
      await tester.pumpWidget(const SizedBox());
      expect(shell.calls, ['stop']);
    });
  });

  group('while the window is hidden', () {
    testWidgets('an offer is announced without a frame, and its prompt waits', (
      tester,
    ) async {
      final (backend, shell) = await open(tester);
      windowIs(tester, visible: false);
      backend.emit(offerEvent());
      await tester.idle();
      expect(shell.notices.single.title, 'Pixel wants to send you files');
      await tester.binding.delayed(const Duration(seconds: 5));

      windowIs(tester, visible: true);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      FilledButton accept() => tester.widget<FilledButton>(
        find.widgetWithText(FilledButton, 'Accept'),
      );
      expect(accept().onPressed, isNull, reason: 'a stray click does nothing');
      await tester.pump(const Duration(milliseconds: 200));
      expect(accept().onPressed, isNotNull);
    });

    testWidgets('a prompt that was already open waits again when shown', (
      tester,
    ) async {
      final (backend, _) = await open(tester);
      backend.emit(offerEvent());
      await settle(tester);
      windowIs(tester, visible: false);
      await tester.binding.delayed(const Duration(seconds: 5));
      windowIs(tester, visible: true);
      await tester.pump();
      await tester.tap(find.text('Accept'));
      await tester.pump();
      expect(backend.responses, isEmpty);
      await tester.pump(const Duration(milliseconds: 600));
      await tester.tap(find.text('Accept'));
      expect(backend.responses, [('s1', true)]);
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('a send tells about its code and its end, once each', (
      tester,
    ) async {
      final (backend, shell) = await open(tester);
      final id = await startSend(tester, backend);
      windowIs(tester, visible: false);
      backend
        ..update(
          id,
          SendUpdate.prepared(
            files: [file('1', 'photo.jpg', 10)],
            totalSize: BigInt.from(10),
          ),
        )
        ..update(
          id,
          SendUpdate.confirmCode(
            fingerprint: phoneFingerprint,
            verificationCode: 'QWER5678TYUI',
          ),
        );
      await tester.idle();
      expect(shell.notices.single.title, 'Compare the code with Pixel');
      backend
        ..update(id, const SendUpdate.accepted())
        ..update(id, const SendUpdate.done());
      await tester.idle();
      expect(
        [for (final n in shell.notices) n.title],
        ['Compare the code with Pixel', 'Sent 1 file'],
      );
      windowIs(tester, visible: true);
      await settle(tester);
    });

    testWidgets('quitting from the menu shows the window to ask', (
      tester,
    ) async {
      final (backend, shell) = await open(tester);
      await startSend(tester, backend);
      windowIs(tester, visible: false);
      shell.pickQuit();
      await tester.idle();
      expect(shell.calls, ['show']);
      windowIs(tester, visible: true);
      await settle(tester);
      expect(quitWhileBusy, findsOneWidget);
    });
  });

  group('during a transfer', () {
    SendUpdate sent(int bytes) => SendUpdate.progress(
      fileId: '1',
      sent: BigInt.from(bytes),
      size: BigInt.from(100),
    );

    Future<(FakeBackend, FakeShell, int)> sending(
      WidgetTester tester, {
      bool notifications = true,
    }) async {
      final (backend, shell) = await open(tester, notifications: notifications);
      final id = await startSend(tester, backend);
      backend.update(
        id,
        SendUpdate.prepared(
          files: [file('1', 'photo.jpg', 100)],
          totalSize: BigInt.from(100),
        ),
      );
      await tester.idle();
      expect(shell.progress, isEmpty, reason: 'no files move yet');
      backend.update(id, const SendUpdate.accepted());
      await tester.idle();
      return (backend, shell, id);
    }

    testWidgets('one notification follows it, and its end is always told', (
      tester,
    ) async {
      final (backend, shell, id) = await sending(tester);
      expect(shell.progress, ['Sending to Pixel, 1 file, 0']);
      for (var i = 1; i <= 50; i++) {
        backend.update(id, sent(i));
        await tester.pump(const Duration(milliseconds: 10));
      }
      expect(
        shell.progress,
        hasLength(1),
        reason: 'not more than one a second',
      );
      await tester.pump(const Duration(seconds: 1));
      expect(shell.progress.last, 'Sending to Pixel, 1 file, 50');

      backend
        ..update(id, sent(100))
        ..update(id, const SendUpdate.done());
      await tester.pump(const Duration(seconds: 2));
      expect(shell.told, [
        '(progress removed)',
        'Sent 1 file',
      ], reason: 'the end does not wait behind the progress, nor revive it');
      expect(shell.evenInFront, ['Sent 1 file']);
    });

    testWidgets('receiving shows it too', (tester) async {
      final (backend, shell) = await open(tester);
      backend.emit(offerEvent());
      await settle(tester);
      expect(shell.progress, isEmpty);
      expect(shell.evenInFront, isEmpty, reason: 'the prompt is on screen');
      await tester.pump(const Duration(seconds: 1));
      await tester.tap(find.text('Accept'));
      await tester.pump();
      expect(shell.progress, ['Receiving from Pixel, 2 files, 0']);
      backend.emit(const NodeEvent.incomingFinished(session: 's1'));
      await tester.pump(const Duration(seconds: 2));
      expect(shell.progress.last, isNull);
      expect(shell.evenInFront, hasLength(1));
    });

    testWidgets('it stays away with notifications off', (tester) async {
      final (backend, shell, id) = await sending(tester, notifications: false);
      backend.update(id, const SendUpdate.done());
      await tester.pump(const Duration(seconds: 2));
      expect(shell.progress, isEmpty);
      expect(shell.notices, isEmpty);
    });
  });

  testWidgets('notifications can be turned off in Settings', (tester) async {
    final (backend, shell) = await open(tester);
    await tester.tap(find.byTooltip('Settings'));
    await settle(tester);
    final toggle = find.byKey(const Key('notifications-switch'));
    await tester.scrollUntilVisible(
      toggle,
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pump();
    await tester.tap(toggle);
    await settle(tester);
    backend.emit(offerEvent());
    await settle(tester);
    expect(shell.notices, isEmpty);
  });

  testWidgets('Settings offers what closing does', (tester) async {
    final (_, shell) = await open(tester);
    await tester.tap(find.byTooltip('Settings'));
    await settle(tester);
    final keep = find.text('Keep running');
    await tester.scrollUntilVisible(
      keep,
      200,
      scrollable: find.byType(Scrollable).first,
    );
    // The wide test font stacks the choices, and only the edge of this one may show.
    await tester.ensureVisible(keep);
    await tester.pump();
    await tester.tap(keep);
    await settle(tester);
    expect(shell.close(), CloseAnswer.hide);
  });

  testWidgets('Settings has none of this where there is no desktop', (
    tester,
  ) async {
    await pumpApp(tester);
    await tester.tap(find.byTooltip('Settings'));
    await settle(tester);
    expect(find.byKey(const Key('when-closed')), findsNothing);
    expect(find.byKey(const Key('notifications-switch')), findsNothing);
  });

  test('the settings are saved, and nonsense falls back', () {
    final custom = testSettings.copyWith(
      whenClosed: WhenClosed.quit,
      notifications: false,
    );
    expect(AppSettings.fromJson(custom.toJson(), testSettings), custom);
    expect(
      AppSettings.fromJson({
        'whenClosed': 'explode',
        'notifications': 3,
      }, testSettings).whenClosed,
      WhenClosed.ask,
    );
  });

  testWidgets('answers the native side', (tester) async {
    const channel = MethodChannel('fyi.way2go.app/desktop');
    final messenger = tester.binding.defaultBinaryMessenger;
    final calls = <MethodCall>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return call.method == 'notify' ? true : null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    Future<Object?> ask(String method) async {
      ByteData? reply;
      await messenger.handlePlatformMessage(
        channel.name,
        channel.codec.encodeMethodCall(MethodCall(method)),
        (data) => reply = data,
      );
      return channel.codec.decodeEnvelope(reply!);
    }

    var quits = 0;
    final shell = WindowsShell();
    await shell.start(
      labels: const TrayLabels(tooltip: 'a', open: 'b', quit: 'c'),
      onClose: () => CloseAnswer.hide,
      onQuit: () => quits++,
    );
    expect(calls.single.arguments, {'tooltip': 'a', 'open': 'b', 'quit': 'c'});
    expect(await ask('closing'), 'hide');
    expect(await ask('quitting'), 'stay');
    expect(quits, 1);
    expect(await shell.notify(title: 't', text: 'x'), isTrue);
    await shell.showProgress(title: 't', text: 'x', percent: 7);
    expect(calls.last.method, 'showProgress');
    expect(calls.last.arguments, {'title': 't', 'text': 'x', 'percent': 7});
    await shell.endProgress();
    expect(calls.last.method, 'endProgress');
  });
}
