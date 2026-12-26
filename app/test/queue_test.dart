import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:way2go/src/handoff.dart';
import 'package:way2go/src/rust/api/types.dart';
import 'package:way2go/src/state/history.dart';
import 'package:way2go/src/state/outgoing.dart';

import 'fake_backend.dart';
import 'helpers.dart';

final laptop = NearbyDevice(
  fingerprint: 'cc' * 32,
  name: 'Laptop',
  kind: DeviceKind.desktop,
  ip: '192.168.1.40',
  port: 52020,
);

const unreachable = SendUpdate.failed(
  reason: SendFailure.unreachable,
  message: '',
);
const pinRequired = SendUpdate.failed(
  reason: SendFailure.pinRequired,
  message: '',
);

SendUpdate confirmCode(String fingerprint) => SendUpdate.confirmCode(
  fingerprint: fingerprint,
  verificationCode: 'ABCD1234EFGH',
);

void main() {
  late FakeBackend backend;
  late ProviderContainer container;

  SendQueueNotifier queue() => container.read(sendQueueProvider.notifier);
  List<SendStatus> statuses() => [
    for (final t in container.read(sendQueueProvider)) t.status,
  ];

  Future<void> pump(WidgetTester tester, {FileHandoff? handoff}) async {
    backend = await pumpApp(tester, handoff: handoff);
    container = ProviderScope.containerOf(
      tester.element(find.byType(MaterialApp)),
    );
    await settle(tester);
  }

  Future<void> update(WidgetTester tester, int run, SendUpdate u) async {
    backend.update(run, u);
    await settle(tester);
  }

  testWidgets('one transfer runs at a time, in order, past a failure', (
    tester,
  ) async {
    await pump(tester);
    queue()
      ..add(phone(), ['/a'])
      ..add(laptop, ['/b'])
      ..add(phone(), ['/c']);
    expect(backend.sendCalls, hasLength(1));
    expect(statuses(), [
      SendStatus.preparing,
      SendStatus.queued,
      SendStatus.queued,
    ]);

    await update(tester, 1, unreachable);
    expect(backend.sendCalls.last.paths, ['/b']);
    await update(tester, 2, const SendUpdate.done());
    expect(backend.sendCalls.last.paths, ['/c']);
    await update(tester, 3, const SendUpdate.done());
    expect(statuses(), [SendStatus.failed, SendStatus.done, SendStatus.done]);
    expect(container.read(historyProvider).map((e) => e.outcome), [
      TransferOutcome.completed,
      TransferOutcome.completed,
      TransferOutcome.failed,
    ]);
  });

  testWidgets('listeners never see a pause between two transfers', (
    tester,
  ) async {
    await pump(tester);
    queue()
      ..add(phone(), ['/a'])
      ..add(phone(), ['/b']);
    final active = <bool>[];
    container.listen(
      sendQueueProvider,
      (_, next) => active.add(next.any((t) => t.isActive)),
    );
    await update(tester, 1, const SendUpdate.done());
    expect(active, everyElement(isTrue));
  });

  testWidgets('a confirmed code covers what is in line for that device', (
    tester,
  ) async {
    await pump(tester);
    queue()
      ..add(phone(), ['/a'])
      ..add(laptop, ['/b'])
      ..add(phone(), ['/c']);
    await update(tester, 1, confirmCode(phoneFingerprint));
    queue().confirmCode(1);
    expect(backend.confirmedSends, [1]);
    await update(tester, 1, const SendUpdate.done());
    expect(backend.sendCalls[1].target.verified, isFalse, reason: 'laptop');
    await update(tester, 2, const SendUpdate.done());
    expect(backend.sendCalls[2].target.verified, isTrue);

    // A later transfer is compared again.
    await update(tester, 3, const SendUpdate.done());
    queue().add(phone(), ['/d']);
    expect(backend.sendCalls.last.target.verified, isFalse);
  });

  testWidgets('a PIN covers what is in line for that device', (tester) async {
    await pump(tester);
    queue()
      ..add(phone(), ['/a'])
      ..add(laptop, ['/b'])
      ..add(phone(), ['/c'])
      ..add(laptop, ['/d']);
    await update(tester, 1, pinRequired);
    queue().retry(1, pin: '4321');
    // It keeps its place, so it goes before the ones behind it.
    await update(tester, 2, const SendUpdate.done());
    expect(backend.sendCalls.last.paths, ['/a']);
    expect(backend.sendCalls.last.pin, '4321');
    await update(tester, 3, const SendUpdate.done());
    expect(backend.sendCalls.last.paths, ['/c']);
    expect(backend.sendCalls.last.pin, '4321');
    await update(tester, 4, const SendUpdate.done());
    expect(backend.sendCalls.last.paths, ['/d']);
    expect(backend.sendCalls.last.pin, isNull);
  });

  testWidgets('a retry goes to the address the device has now', (tester) async {
    await pump(tester);
    queue().add(phone(), ['/a']);
    await update(tester, 1, unreachable);
    backend.emit(
      NodeEvent.deviceFound(
        device: NearbyDevice(
          fingerprint: phoneFingerprint,
          name: 'Somebody else',
          kind: DeviceKind.phone,
          ip: '192.168.1.99',
          port: 52020,
        ),
      ),
    );
    await settle(tester);
    queue().retry(1);
    expect(backend.sendCalls.last.target.ip, '192.168.1.99');
    expect(backend.sendCalls.last.target.fingerprint, phoneFingerprint);
    expect(container.read(sendQueueProvider).single.device.name, 'Pixel');
  });

  testWidgets('a send that ends without a word does not hold up the line', (
    tester,
  ) async {
    await pump(tester);
    queue()
      ..add(phone(), ['/a'])
      ..add(laptop, ['/b']);
    await backend.sends[1]!.close();
    await settle(tester);
    expect(statuses(), [SendStatus.failed, SendStatus.preparing]);
  });

  testWidgets('the second transfer waits on the list of transfers', (
    tester,
  ) async {
    await pump(tester);
    backend
      ..emit(NodeEvent.deviceFound(device: phone()))
      ..emit(NodeEvent.deviceFound(device: laptop));
    await settle(tester);
    await tapVisible(tester, find.text('Pixel'));
    await settle(tester);
    await tester.pageBack();
    await settle(tester);
    await tapVisible(tester, find.text('Laptop'));
    await settle(tester);

    expect(backend.cancelledSends, isEmpty);
    expect(find.text('Sending'), findsOneWidget);
    expect(find.text('To Laptop'), findsOneWidget);
    expect(find.textContaining('Waiting for its turn'), findsOneWidget);

    await tester.pageBack();
    await settle(tester);
    // Back to the top: picking the laptop scrolled the page.
    await tester.drag(find.byType(ListView), const Offset(0, 1000));
    await settle(tester);
    expect(find.text('1 more waiting'), findsOneWidget);
    await tester.tap(find.text('1 more waiting'));
    await settle(tester);
    await tester.tap(find.byTooltip('Remove from queue'));
    await settle(tester);
    expect(find.textContaining('To Laptop'), findsNothing);
    expect(backend.cancelledSends, isEmpty);
    await tester.tap(find.byTooltip('Cancel transfer'));
    await settle(tester);
    expect(backend.cancelledSends, [1]);
  });

  testWidgets('failed transfers can be tried again together', (tester) async {
    await pump(tester);
    queue()
      ..add(phone(), ['/a'])
      ..add(laptop, ['/b'])
      ..add(laptop, ['/c']);
    await update(tester, 1, unreachable);
    await update(tester, 2, unreachable);
    await update(tester, 3, pinRequired);
    expect(find.text('3 transfers failed'), findsOneWidget);
    await tester.tap(find.text('3 transfers failed'));
    await settle(tester);
    await tester.scrollUntilVisible(find.text('Enter PIN'), 100);
    await tester.tap(find.text('Try 2 again'));
    await settle(tester);
    expect(backend.sendCalls, hasLength(4));
    expect(statuses(), [
      SendStatus.preparing,
      SendStatus.queued,
      SendStatus.failed,
    ]);

    await update(tester, 4, const SendUpdate.done());
    await tester.tap(find.byTooltip('Clear finished'));
    await settle(tester);
    expect(statuses(), [SendStatus.preparing, SendStatus.failed]);
  });
}
