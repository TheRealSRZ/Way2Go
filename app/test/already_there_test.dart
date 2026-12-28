import 'dart:async';
import 'dart:ui' show Size;

import 'package:android_file_picker/android_file_picker.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:way2go/main.dart';
import 'package:way2go/src/json_store.dart';
import 'package:way2go/src/notices.dart';
import 'package:way2go/src/picked_copies.dart';
import 'package:way2go/src/platform.dart';
import 'package:way2go/src/rust/api/types.dart';
import 'package:way2go/src/state/history.dart';
import 'package:way2go/src/state/incoming.dart';
import 'package:way2go/src/state/outgoing.dart';

import 'helpers.dart';

const huge = 5000000000;

ProviderContainer containerOf(WidgetTester tester) =>
    ProviderScope.containerOf(tester.element(find.byType(Way2GoApp)));

final files = [
  file('1', 'a.jpg', 1000),
  file('2', 'film.mp4', huge),
  file('3', 'b.jpg', 1000),
];
final total = BigInt.from(huge + 2000);

NodeEvent offer() => NodeEvent.incomingOffer(
  session: 's1',
  fingerprint: phoneFingerprint,
  senderName: 'Pixel',
  senderKind: DeviceKind.phone,
  verificationCode: 'QWER5678TYUI',
  files: files,
  totalSize: total,
  enoughSpace: true,
  ampleSpace: true,
);

NodeEvent arrived(String id, {required bool already}) => NodeEvent.fileReceived(
  session: 's1',
  fileId: id,
  path: '/x/$id',
  alreadyThere: already,
);

NodeEvent progress(String id, int bytes) => NodeEvent.incomingProgress(
  session: 's1',
  fileId: id,
  received: BigInt.from(bytes),
  size: BigInt.from(1000),
);

Future<void> someTime(WidgetTester tester) =>
    tester.runAsync(() => Future.delayed(const Duration(milliseconds: 300)));

/// Room for everything on the page.
void tall(WidgetTester tester) {
  tester.view
    ..physicalSize = const Size(500, 1200)
    ..devicePixelRatio = 1;
  addTearDown(tester.view.reset);
}

void main() {
  testWidgets('receiving a file that is here already', (tester) async {
    tall(tester);
    final store = MemoryJsonStore();
    final backend = await pumpApp(tester, historyStore: store);
    backend.emit(offer());
    await settle(tester);
    await tester.tap(find.text('Accept'));
    backend.emit(progress('1', 500));
    await settle(tester);
    await someTime(tester);
    backend
      ..emit(arrived('2', already: true))
      // Told twice, counted once.
      ..emit(arrived('2', already: true))
      ..emit(progress('1', 900));
    await settle(tester);

    var t = containerOf(tester).read(incomingProvider)!;
    expect(t.receivedBytes, huge + 900, reason: 'it is done with');
    expect(t.skippedBytes, huge);
    expect(
      t.meter.bytesPerSecond,
      lessThan(10000),
      reason: 'nothing went over the network for it',
    );
    expect(find.text('Already on this device'), findsOneWidget);
    // The summary only at the end.
    expect(find.text(en.someAlreadyHere(1)), findsNothing);

    backend
      ..emit(arrived('1', already: false))
      ..emit(arrived('3', already: false))
      ..emit(const NodeEvent.incomingFinished(session: 's1'));
    await settle(tester);
    t = containerOf(tester).read(incomingProvider)!;
    expect(t.receivedBytes, t.totalSize);
    expect(t.alreadyHere, {'2'});
    expect(find.text(en.someAlreadyHere(1)), findsOneWidget);
    final entry = (store.value! as List).single as Map;
    expect(entry['there'], 1);
  });

  testWidgets('sending a file that is there already', (tester) async {
    tall(tester);
    final backend = await pumpApp(tester);
    backend.emit(NodeEvent.deviceFound(device: phone()));
    await settle(tester);
    await tester.tap(find.text('Pixel'));
    await settle(tester);
    final id = backend.sendCalls.single.id;
    SendUpdate sent(String file, int bytes) => SendUpdate.progress(
      fileId: file,
      sent: BigInt.from(bytes),
      size: BigInt.from(1000),
    );
    backend
      ..update(id, SendUpdate.prepared(files: files, totalSize: total))
      ..update(
        id,
        SendUpdate.connected(
          fingerprint: phoneFingerprint,
          verificationCode: 'QWER5678TYUI',
        ),
      )
      ..update(id, const SendUpdate.accepted())
      ..update(id, sent('1', 500));
    await settle(tester);
    await someTime(tester);
    backend
      ..update(id, const SendUpdate.fileSent(fileId: '2', alreadyThere: true))
      ..update(id, sent('1', 900));
    await settle(tester);

    var t = containerOf(tester).read(sendQueueProvider).single;
    expect(t.sentBytes, huge + 900);
    expect(t.skippedBytes, huge);
    expect(t.meter.bytesPerSecond, lessThan(10000));
    expect(find.text('Already on Pixel'), findsOneWidget);
    expect(find.text(en.someAlreadyThere(1, 'Pixel')), findsNothing);

    backend
      ..update(id, sent('1', 1000))
      ..update(id, const SendUpdate.fileSent(fileId: '1', alreadyThere: false))
      ..update(id, const SendUpdate.fileSent(fileId: '3', alreadyThere: true))
      ..update(id, const SendUpdate.done());
    await settle(tester);
    t = containerOf(tester).read(sendQueueProvider).single;
    expect(t.sentBytes, t.totalSize);
    expect(find.text(en.someAlreadyThere(2, 'Pixel')), findsOneWidget);
  });

  group('notifications', () {
    (String, String) received(Set<String> here) {
      final n = describeReceived(
        en,
        IncomingTransfer(
          session: 's1',
          senderName: 'Pixel',
          senderKind: DeviceKind.phone,
          fingerprint: phoneFingerprint,
          verificationCode: '',
          files: files,
          totalSize: 3000,
          status: IncomingStatus.finished,
          saved: const {'1': '/1', '2': '/2', '3': '/3'},
          alreadyHere: here,
        ),
        accepted: true,
      )!;
      return (n.title, n.text);
    }

    (String, String) sent(Set<String> there) {
      final n = describeSent(
        en,
        OutgoingTransfer(
          id: 1,
          run: 1,
          device: phone(),
          paths: const ['/x'],
          files: files,
          status: SendStatus.done,
          alreadyThere: there,
        ),
      )!;
      return (n.title, n.text);
    }

    test('say what was there already', () {
      expect(received({}), ('Received 3 files', 'From Pixel'));
      expect(received({'2'}), (
        'Received 3 files',
        'From Pixel. 1 file was already here.',
      ));
      expect(received({'1', '2', '3'}), (
        '3 files were already on this device',
        'From Pixel',
      ));
      expect(sent({}), ('Sent 3 files', 'To Pixel'));
      expect(sent({'1', '2'}), (
        'Sent 3 files',
        'To Pixel. 2 files were already there.',
      ));
      expect(sent({'1', '2', '3'}), ('3 files were already there', 'To Pixel'));
    });
  });

  group('history', () {
    final entry = HistoryEntry(
      time: DateTime(2026, 12, 27, 14, 5),
      direction: TransferDirection.received,
      peerName: 'Pixel',
      peerKind: DeviceKind.phone,
      label: 'a.jpg',
      fileCount: 3,
      totalBytes: 3000,
      outcome: TransferOutcome.completed,
      alreadyThere: 2,
    );

    test('keeps the number, and reads entries without it', () {
      expect(HistoryEntry.fromJson(entry.toJson())!.alreadyThere, 2);
      final old = {...entry.toJson()}..remove('there');
      expect(HistoryEntry.fromJson(old)!.alreadyThere, 0);
      for (final value in ['2', -1, 1.5, null, true]) {
        final read = HistoryEntry.fromJson({...old, 'there': value});
        expect(read!.alreadyThere, 0, reason: '$value');
      }
    });

    testWidgets('shows it', (tester) async {
      await pumpApp(tester, history: [entry]);
      await settle(tester);
      await tester.tap(find.byTooltip('History'));
      await settle(tester);
      expect(find.textContaining('2 already there'), findsOneWidget);
    });
  });

  group('dates of picked files', () {
    test('only copies with a known original are asked about', () {
      final saf = Uri.parse('content://com.android.providers.media/1');
      AndroidPlatformFile copy(String path, {AndroidSAFHandle? handle}) =>
          AndroidPlatformFile(
            name: path.split('/').last,
            uri: Uri.file(path),
            safHandle: handle,
          );
      expect(
        pickedOriginals([
          copy(
            '/data/user/0/fyi.way2go.app/cache/file_picker/1/a.jpg',
            handle: AndroidSAFHandle(
              accessMode: AndroidSAFAccessMode.readOnly,
              uri: saf,
            ),
          ),
          copy('/data/user/0/fyi.way2go.app/cache/file_picker/2/b.jpg'),
        ]),
        {'/data/user/0/fyi.way2go.app/cache/file_picker/1/a.jpg': '$saf'},
      );
    });

    testWidgets('a date that never comes does not hold up the user', (
      tester,
    ) async {
      final files = [
        AndroidPlatformFile(
          name: 'a.jpg',
          uri: Uri.file('/cache/file_picker/1/a.jpg'),
          safHandle: AndroidSAFHandle(
            accessMode: AndroidSAFAccessMode.readOnly,
            uri: Uri.parse('content://x/1'),
          ),
        ),
      ];
      var asked = 0;
      Future<void> never(Map<String, String> _) {
        asked++;
        return Completer<void>().future;
      }

      var done = false;
      unawaited(keepPickedDates(files, keep: never).then((_) => done = true));
      await tester.pump(const Duration(seconds: 9));
      expect(done, isFalse);
      await tester.pump(const Duration(seconds: 2));
      expect(done, isTrue);
      expect(asked, 1);
      // Nothing to ask about.
      await keepPickedDates(const [], keep: never);
      expect(asked, 1);
    });

    test('an app without the Android side does not mind', () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      await const AndroidPlatform().keepFileDates({'/a': 'content://a'});
      await const AndroidPlatform().keepFileDates(const {});
    });
  });
}
