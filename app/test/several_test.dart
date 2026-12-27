import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:way2go/src/handoff.dart';
import 'package:way2go/src/json_store.dart';
import 'package:way2go/src/notices.dart';
import 'package:way2go/src/picked_copies.dart';
import 'package:way2go/src/rust/api/types.dart';
import 'package:way2go/src/screens/groups_screen.dart';
import 'package:way2go/src/screens/send_group_screen.dart';
import 'package:way2go/src/state/device_groups.dart';
import 'package:way2go/src/state/history.dart';
import 'package:way2go/src/state/outgoing.dart';
import 'package:way2go/src/state/trusted.dart';

import 'fake_backend.dart';
import 'handoff_test.dart' show FakeHandoff;
import 'helpers.dart';

/// Device number `i`, from 1 to 9.
NearbyDevice device(int i) => NearbyDevice(
  fingerprint: '$i' * 64,
  name: 'Device $i',
  kind: DeviceKind.phone,
  ip: '192.168.1.10$i',
  port: 52020,
);

TrustedDevice trust(int i) => TrustedDevice(
  fingerprint: '$i' * 64,
  name: 'Device $i',
  kind: DeviceKind.phone,
  verifiedAt: DateTime(2026, 12),
);

GroupMember member(int i) => GroupMember.of(device(i));

final photo = [file('1', 'photo.jpg', 100)];
final prepared = SendUpdate.prepared(files: photo, totalSize: BigInt.from(100));

SendUpdate confirmCode(int i) => SendUpdate.confirmCode(
  fingerprint: '$i' * 64,
  verificationCode: 'ABCD1234EFG$i',
);

SendUpdate progress(int sent) => SendUpdate.progress(
  fileId: '1',
  sent: BigInt.from(sent),
  size: BigInt.from(100),
);

const declined = SendUpdate.failed(reason: SendFailure.declined, message: '');
const pinRequired = SendUpdate.failed(
  reason: SendFailure.pinRequired,
  message: '',
);

Future<void> tapLast(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder.last);
  await tester.pump();
  await tester.tap(finder.last);
}

void main() {
  late FakeBackend backend;
  late ProviderContainer container;
  late List<List<String>> discarded;

  SendQueueNotifier queue() => container.read(sendQueueProvider.notifier);
  List<OutgoingTransfer> transfers() => container.read(sendQueueProvider);
  List<SendStatus> statuses() => [for (final t in transfers()) t.status];

  /// The latest attempt to send to device `i`.
  int runTo(int i) =>
      backend.sendCalls.lastWhere((c) => c.target.fingerprint == '$i' * 64).id;

  Future<void> pump(
    WidgetTester tester, {
    List<int> trusted = const [],
    int nearby = 0,
    List<DeviceGroup> groups = const [],
    JsonStore? groupStore,
    FileHandoff? handoff,
  }) async {
    discarded = [];
    backend = await pumpApp(
      tester,
      trusted: [for (final i in trusted) trust(i)],
      groups: groups,
      groupStore: groupStore,
      handoff: handoff,
      overrides: [pickedCopiesProvider.overrideWithValue(discarded.add)],
    );
    container = ProviderScope.containerOf(
      tester.element(find.byType(MaterialApp)),
    );
    await settle(tester);
    for (var i = 1; i <= nearby; i++) {
      backend.emit(NodeEvent.deviceFound(device: device(i)));
    }
    await settle(tester);
  }

  Future<void> update(WidgetTester tester, int i, SendUpdate u) async {
    backend.update(runTo(i), u);
    await settle(tester);
  }

  group('The queue', () {
    testWidgets('sends to trusted devices side by side, up to a limit', (
      tester,
    ) async {
      await pump(tester, trusted: [1, 2, 3, 4, 5, 6]);
      queue().addAll([for (var i = 1; i <= 6; i++) device(i)], ['/a']);
      expect(backend.sendCalls, hasLength(SendQueueNotifier.maxActive));
      expect(statuses().where((s) => s == SendStatus.queued), hasLength(2));

      await update(tester, 3, declined);
      expect(backend.sendCalls.last.target.fingerprint, '5' * 64);
      await update(tester, 1, const SendUpdate.done());
      expect(backend.sendCalls.last.target.fingerprint, '6' * 64);
    });

    testWidgets('sends to one device one after another, in order', (
      tester,
    ) async {
      await pump(tester, trusted: [1, 2]);
      queue()
        ..add(device(1), ['/a'])
        ..add(device(1), ['/b'])
        ..add(device(2), ['/c'])
        ..add(device(1), ['/d']);
      expect([for (final c in backend.sendCalls) c.paths.single], ['/a', '/c']);
      await update(tester, 1, const SendUpdate.done());
      expect(backend.sendCalls.last.paths, ['/b']);
      await update(tester, 1, const SendUpdate.done());
      expect(backend.sendCalls.last.paths, ['/d']);
    });

    testWidgets('lets trusted devices go ahead of a code to compare', (
      tester,
    ) async {
      await pump(tester, trusted: [3]);
      queue().addAll([device(1), device(2), device(3)], ['/a']);
      expect(statuses(), [
        SendStatus.preparing,
        SendStatus.queued,
        SendStatus.preparing,
      ]);
      expect(
        [for (final c in backend.sendCalls) c.target.verified],
        [false, true],
      );
      await update(tester, 1, prepared);
      await update(tester, 1, confirmCode(1));
      expect(statuses()[1], SendStatus.queued);

      // It confirms one device, and no other.
      queue().confirmCode(transfers()[0].id);
      expect(backend.confirmedSends, [runTo(1)]);
      expect(statuses()[1], SendStatus.preparing);
      expect(backend.sendCalls.last.target.verified, isFalse);
    });

    testWidgets('keeps the progress of each device apart', (tester) async {
      await pump(tester, trusted: [1, 2]);
      queue().addAll([device(1), device(2)], ['/a']);
      for (final i in [1, 2]) {
        backend
          ..update(runTo(i), prepared)
          ..update(runTo(i), const SendUpdate.accepted())
          ..update(runTo(i), progress(i * 20));
      }
      await settle(tester);
      expect([for (final t in transfers()) t.sentBytes], [20, 40]);
      final group = TransferGroup(transfers());
      expect((group.sentBytes, group.totalBytes, group.percent), (60, 200, 30));

      await update(tester, 2, declined);
      expect(
        TransferGroup(transfers()).percent,
        20,
        reason: 'only what counts',
      );
    });

    testWidgets('has a history entry for each device, however they end', (
      tester,
    ) async {
      await pump(tester, trusted: [1, 2, 3]);
      queue().addAll([device(1), device(2), device(3)], ['/a']);
      await update(tester, 3, const SendUpdate.done());
      await update(tester, 1, const SendUpdate.done());
      await update(tester, 2, declined);
      expect(
        [for (final e in container.read(historyProvider)) e.peerName],
        ['Device 2', 'Device 1', 'Device 3'],
      );
    });

    testWidgets('keeps the copies until the last device has them', (
      tester,
    ) async {
      final handoff = FakeHandoff();
      await pump(tester, trusted: [1, 2, 3], handoff: handoff);
      queue().addAll([device(1), device(2), device(3)], ['/a'], shareId: 7);
      await update(tester, 1, const SendUpdate.done());
      await update(tester, 2, declined);
      await update(tester, 3, const SendUpdate.done());
      expect(discarded, isEmpty, reason: 'device 2 can be tried again');
      expect(handoff.discarded, isEmpty);

      queue().retry(transfers()[1].id);
      await update(tester, 2, const SendUpdate.done());
      expect(discarded, [
        ['/a'],
      ]);
      expect(handoff.discarded, [7]);
    });

    testWidgets('gives up the copies with the last failed one', (tester) async {
      await pump(tester, trusted: [1, 2]);
      final batch = queue().addAll([device(1), device(2)], ['/a']);
      await update(tester, 1, declined);
      await update(tester, 2, declined);
      expect(discarded, isEmpty);
      queue().dismissBatch(batch);
      expect(discarded, isNotEmpty);
      expect(discarded.expand((p) => p).toSet(), {'/a'});
      expect(transfers(), isEmpty);
    });

    testWidgets('cancels and tries again all of a batch, and nothing else', (
      tester,
    ) async {
      await pump(tester, trusted: [1, 2, 3]);
      queue().add(device(3), ['/other']);
      final batch = queue().addAll([device(1), device(2), device(3)], ['/a']);
      await update(tester, 1, declined);
      queue().retryBatch(batch);
      expect(statuses()[1], SendStatus.preparing);

      queue().cancelBatch(batch);
      await settle(tester);
      expect(statuses(), [
        SendStatus.preparing,
        SendStatus.cancelled,
        SendStatus.cancelled,
      ]);
      expect(backend.cancelledSends, unorderedEquals([runTo(1), runTo(2)]));
    });

    testWidgets('sends to a device once, however often it is named', (
      tester,
    ) async {
      await pump(tester, trusted: [1, 2]);
      queue().addAll([device(1), device(2), device(1)], ['/a']);
      expect(transfers(), hasLength(2));
    });
  });

  group('Notifications', () {
    testWidgets('are one for all devices', (tester) async {
      await pump(tester, trusted: [1, 2, 3]);
      final feed = NoticeFeed();
      List<Notice> next() => feed.next(en, null, transfers());
      queue().addAll([device(1), device(2), device(3)], ['/a']);
      for (final i in [1, 2, 3]) {
        backend.update(runTo(i), prepared);
      }
      await settle(tester);
      expect(
        describeOngoing(en, null, transfers()).toString(),
        'TransferNotice(Sending to 3 devices, Way2Go, null)',
      );
      await update(tester, 1, const SendUpdate.done());
      expect(next(), isEmpty);
      expect(
        describeOngoing(en, null, transfers()).toString(),
        'TransferNotice(Sending to 2 devices, 33%, 33)',
      );
      await update(tester, 2, pinRequired);
      expect(next().single.title, 'Device 2 asks for a PIN');
      await update(tester, 3, const SendUpdate.done());
      expect(next().single.title, 'Sent to 2 of 3 devices');
      expect(next(), isEmpty);

      queue().retry(transfers()[1].id, pin: '1234');
      await settle(tester);
      expect(next(), isEmpty);
      await update(tester, 2, prepared);
      await update(tester, 2, const SendUpdate.done());
      final last = next().single;
      expect((last.title, last.text), ('Sent to 3 devices', '1 file'));
      expect(describeOngoing(en, null, transfers()), isNull);
    });

    testWidgets('put a code to compare first', (tester) async {
      await pump(tester, trusted: [1, 2]);
      queue().addAll([device(1), device(2), device(3)], ['/a']);
      await update(tester, 3, prepared);
      await update(tester, 3, confirmCode(3));
      expect(
        describeOngoing(en, null, transfers())!.title,
        'Compare the code with Device 3',
      );
    });

    testWidgets('are none when the user cancels', (tester) async {
      await pump(tester, trusted: [1, 2]);
      final feed = NoticeFeed();
      final batch = queue().addAll([device(1), device(2)], ['/a']);
      queue().cancelBatch(batch);
      await settle(tester);
      expect(feed.next(en, null, transfers()), isEmpty);
    });
  });

  group('Ticking devices', () {
    testWidgets('sends the same to each, with codes one after another', (
      tester,
    ) async {
      await pump(tester, nearby: 3);
      await tapVisible(tester, find.text('Several devices'));
      await settle(tester);
      expect(find.byType(Checkbox), findsNWidgets(3));
      expect(
        tester.widget<FilledButton>(find.widgetWithText(FilledButton, 'Send')),
        isA<FilledButton>().having((b) => b.onPressed, 'onPressed', isNull),
      );
      for (final i in [1, 2, 3, 3]) {
        await tapVisible(tester, find.text('Device $i'));
        await tester.pump();
      }
      await tester.tap(find.text('Send to 2 devices'));
      await settle(tester);

      expect(container.read(devicePickProvider), isNull);
      expect(find.byType(SendGroupScreen), findsOneWidget);
      expect(
        [for (final t in transfers()) t.device.name],
        ['Device 1', 'Device 2'],
      );
      expect(find.text('Sent to 0 of 2 devices'), findsOneWidget);

      for (final i in [1, 2]) {
        backend
          ..update(runTo(i), prepared)
          ..update(runTo(i), confirmCode(i));
        await tester.pump();
        await tester.pump();
        expect(find.text('ABCD 1234 EFG$i'), findsOneWidget);
        // A second tap meant for the device before must not confirm this one.
        await tester.ensureVisible(find.text('Codes match, send'));
        await tester.pump();
        await tester.tap(find.text('Codes match, send'));
        await tester.pump();
        expect(backend.confirmedSends, hasLength(i - 1));
        await settle(tester);
        await tester.tap(find.text('Codes match, send'));
        await settle(tester);
        expect(backend.confirmedSends, hasLength(i));
      }
      await update(tester, 1, const SendUpdate.done());
      await update(tester, 2, declined);
      expect(find.text('Sent to 1 of 2 devices'), findsOneWidget);
      expect(find.text('Try 1 again'), findsNothing);
      await tapLast(tester, find.text('Try again'));
      await settle(tester);
      expect(backend.sendCalls, hasLength(3));
      // The code was confirmed for this fingerprint already.
      expect(backend.sendCalls.last.target.verified, isTrue);
      await update(tester, 2, const SendUpdate.done());
      await tester.tap(find.text('Done'));
      await settle(tester);
      expect(transfers(), isEmpty);
      expect(find.byType(SendGroupScreen), findsNothing);
    });

    testWidgets('stops with Cancel and with the back button', (tester) async {
      await pump(tester, nearby: 2);
      await tapVisible(tester, find.text('Several devices'));
      await settle(tester);
      await tester.tap(find.text('Cancel'));
      await settle(tester);
      expect(find.byType(Checkbox), findsNothing);

      await tapVisible(tester, find.text('Several devices'));
      await settle(tester);
      await tester.binding.handlePopRoute();
      await settle(tester);
      expect(find.byType(Checkbox), findsNothing);
      expect(backend.sendCalls, isEmpty);
    });

    testWidgets('leaves out who went away, and who poses as another', (
      tester,
    ) async {
      await pump(tester, trusted: [9], nearby: 3);
      backend.emit(
        NodeEvent.deviceFound(
          device: NearbyDevice(
            fingerprint: '4' * 64,
            name: 'Device 9',
            kind: DeviceKind.phone,
            ip: '192.168.1.66',
            port: 52020,
          ),
        ),
      );
      await settle(tester);
      await tapVisible(tester, find.text('Several devices'));
      await settle(tester);
      expect(find.byType(Checkbox), findsNWidgets(3));
      for (final i in [1, 2, 3]) {
        await tapVisible(tester, find.text('Device $i'));
        await tester.pump();
      }
      backend.emit(NodeEvent.deviceLost(fingerprint: '2' * 64));
      await settle(tester);
      expect(find.text('Send to 2 devices'), findsOneWidget);
      await tapVisible(tester, find.text('Device 9'));
      await settle(tester);
      expect(find.byType(AlertDialog), findsOneWidget);
      expect(container.read(pickedDevicesProvider), hasLength(2));
    });

    testWidgets('one ticked device is sent to as usual', (tester) async {
      await pump(tester, nearby: 2);
      await tapVisible(tester, find.text('Several devices'));
      await settle(tester);
      await tapVisible(tester, find.text('Device 1'));
      await tester.pump();
      await tester.tap(find.text('Send to 1 device'));
      await settle(tester);
      expect(transfers().single.batch, isNull);
      expect(container.read(devicePickProvider), isNull);
    });

    testWidgets('is not offered for a single device', (tester) async {
      await pump(tester, nearby: 1);
      expect(find.text('Several devices'), findsNothing);
    });

    testWidgets('sends text and shared files too', (tester) async {
      final handoff = FakeHandoff();
      await pump(tester, trusted: [1, 2], nearby: 2, handoff: handoff);
      handoff.emit(const HandoffReady(paths: ['/s/a'], shareId: 3));
      await settle(tester);
      await tapVisible(tester, find.text('Several devices'));
      await settle(tester);
      for (final i in [1, 2]) {
        await tapVisible(tester, find.text('Device $i'));
        await tester.pump();
      }
      await tester.tap(find.text('Send to 2 devices'));
      await settle(tester);
      expect(
        [for (final c in backend.sendCalls) c.paths],
        [
          ['/s/a'],
          ['/s/a'],
        ],
      );

      queue().cancelBatch(1);
      await settle(tester);
      queue().addAll([device(1), device(2)], const [], text: 'hello');
      expect([for (final c in backend.textCalls) c.text], ['hello', 'hello']);
    });
  });

  group('Groups', () {
    DeviceGroup family(List<int> members) => DeviceGroup(
      id: 1,
      name: 'Family',
      members: [for (final i in members) member(i)],
    );

    testWidgets('are saved from the ticked devices', (tester) async {
      final store = MemoryJsonStore();
      await pump(tester, nearby: 2, groupStore: store);
      await tapVisible(tester, find.text('Several devices'));
      await settle(tester);
      for (final i in [1, 2]) {
        await tapVisible(tester, find.text('Device $i'));
        await tester.pump();
      }
      await tester.tap(find.text('Save as group'));
      await settle(tester);
      await tester.tap(find.text('Save group'));
      await settle(tester);
      expect(find.text('Enter a name, such as Family.'), findsOneWidget);
      await tester.enterText(find.byType(TextField), ' Family ');
      await tester.tap(find.text('Save group'));
      await settle(tester);
      expect(find.byType(GroupEditScreen), findsNothing);

      final saved = (await loadGroups(store)).single;
      expect(saved.name, 'Family');
      expect(saved.members, [member(1), member(2)]);
      // Being in a group is no proof of who a device is.
      expect(container.read(trustedProvider), isEmpty);
    });

    testWidgets('send to everyone with one tap when all are here', (
      tester,
    ) async {
      await pump(
        tester,
        trusted: [1],
        nearby: 3,
        groups: [
          family([1, 2]),
        ],
      );
      await tapVisible(tester, find.text('Family'));
      await settle(tester);
      expect(
        [for (final t in transfers()) t.device.name],
        ['Device 1', 'Device 2'],
      );
      expect(
        [for (final c in backend.sendCalls) c.target.verified],
        [true, false],
      );
    });

    testWidgets('show who is missing before anything is sent', (tester) async {
      await pump(
        tester,
        nearby: 2,
        groups: [
          family([1, 2, 5]),
        ],
      );
      expect(find.text('2 of 3 nearby'), findsOneWidget);
      await tapVisible(tester, find.text('Family'));
      await settle(tester);
      expect(backend.sendCalls, isEmpty);
      expect(find.text('Not nearby now: Device 5'), findsOneWidget);
      expect(find.text('Send to 2 devices'), findsOneWidget);
      backend.emit(NodeEvent.deviceFound(device: device(5)));
      await settle(tester);
      expect(find.textContaining('Not nearby now'), findsNothing);
    });

    testWidgets('can be changed and deleted', (tester) async {
      final store = MemoryJsonStore();
      await pump(
        tester,
        trusted: [3],
        nearby: 2,
        groupStore: store,
        groups: [
          family([1, 2]),
          DeviceGroup(id: 4, name: 'Work', members: [member(1), member(2)]),
        ],
      );
      Future<void> open(String name) async {
        Navigator.of(tester.element(find.byType(Scaffold).first))
            .push(MaterialPageRoute<void>(builder: (_) => const GroupsScreen()))
            .ignore();
        await settle(tester);
        await tester.tap(find.text(name).last);
        await settle(tester);
      }

      await open('Family');
      await tester.enterText(find.byType(TextField), 'WORK');
      await tester.tap(find.text('Save group'));
      await settle(tester);
      expect(
        find.text('You already have a group with this name.'),
        findsOneWidget,
      );
      await tester.enterText(find.byType(TextField), 'Home');
      await tester.tap(find.text('Device 1'));
      await settle(tester);
      await tester.tap(find.text('Save group'));
      await settle(tester);
      expect(find.byType(GroupEditScreen), findsOneWidget, reason: 'too few');
      await tester.tap(find.text('Device 3'));
      await settle(tester);
      await tester.tap(find.text('Save group'));
      await settle(tester);
      final groups = await loadGroups(store);
      expect(
        [for (final g in groups) (g.id, g.name)],
        [(1, 'Home'), (4, 'Work')],
      );
      expect(groups.first.members, [member(2), member(3)]);

      await tester.tap(find.text('Work').last);
      await settle(tester);
      await tester.tap(find.text('Delete group'));
      await settle(tester);
      await tester.tap(find.text('Delete group').last);
      await settle(tester);
      expect((await loadGroups(store)).single.name, 'Home');
    });

    test('that are damaged are left out', () async {
      final good = family([1, 2]).toJson();
      final groups = await loadGroups(
        MemoryJsonStore({
          'v': 1,
          'groups': [
            good,
            good,
            'x',
            {'id': 2, 'name': ' ', 'members': good['members']},
            {'id': 3, 'name': 'No one', 'members': <Object>[]},
            {
              'id': 4,
              'name': 'n' * 100,
              'members': [
                {'fp': 'zz', 'name': 'x', 'kind': 'phone'},
                {'fp': '7' * 64, 'name': 'x' * 100, 'kind': 'toaster'},
              ],
            },
          ],
        }),
      );
      expect([for (final g in groups) g.id], [1, 4]);
      expect(groups.last.name, hasLength(DeviceGroup.maxNameLength));
      final kept = groups.last.members.single;
      expect(kept.name, hasLength(TrustedDevice.maxNameLength));
      expect(await loadGroups(MemoryJsonStore('nonsense')), isEmpty);
      expect(await loadGroups(MemoryJsonStore()), isEmpty);
    });
  });
}
