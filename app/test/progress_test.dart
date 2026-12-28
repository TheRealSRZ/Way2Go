import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:way2go/main.dart';
import 'package:way2go/src/brand.dart';
import 'package:way2go/src/l10n.dart';
import 'package:way2go/src/picked_copies.dart';
import 'package:way2go/src/rust/api/types.dart';
import 'package:way2go/src/state/incoming.dart';
import 'package:way2go/src/state/outgoing.dart';
import 'package:way2go/src/state/progress.dart';
import 'package:way2go/src/widgets/common.dart';

import 'fake_backend.dart';
import 'helpers.dart';

ProviderContainer _container(WidgetTester tester) =>
    ProviderScope.containerOf(tester.element(find.byType(Way2GoApp)));

NodeEvent _progress(String id, int bytes) => NodeEvent.incomingProgress(
  session: 's1',
  fileId: id,
  received: BigInt.from(bytes),
  size: BigInt.from(1000),
);

NodeEvent _arrived(String id) => NodeEvent.fileReceived(
  session: 's1',
  fileId: id,
  path: '/x/$id',
  alreadyThere: false,
);

/// Offers `count` files of 1000 bytes each and accepts them.
Future<void> _receive(
  WidgetTester tester,
  FakeBackend backend,
  int count,
) async {
  backend.emit(
    NodeEvent.incomingOffer(
      session: 's1',
      fingerprint: phoneFingerprint,
      senderName: 'Pixel',
      senderKind: DeviceKind.phone,
      verificationCode: 'QWER5678TYUI',
      files: [for (var i = 0; i < count; i++) file('$i', '$i.jpg', 1000)],
      totalSize: BigInt.from(count * 1000),
      enoughSpace: true,
      ampleSpace: true,
    ),
  );
  await settle(tester);
  _container(tester).read(incomingProvider.notifier).accept('s1');
  await settle(tester);
}

void main() {
  group('EventBatcher', () {
    testWidgets('passes the first event on at once and collects the rest', (
      tester,
    ) async {
      final batches = <List<int>>[];
      final batcher = EventBatcher<int>(batches.add)
        ..add(1)
        ..add(2)
        ..add(3);
      expect(batches, [
        [1],
      ]);
      await tester.pump(batcher.interval);
      expect(batches, [
        [1],
        [2, 3],
      ]);
      batcher
        ..add(4)
        ..flush();
      expect(batches.last, [4]);
      // Quiet again, so the next one goes out at once.
      await tester.pump(batcher.interval * 2);
      batcher.add(5);
      expect(batches.last, [5]);
      batcher
        ..add(6)
        ..dispose();
      await tester.pump(batcher.interval * 2);
      expect(batches.last, [5]);
    });
  });

  test('the speed on screen changes at most once a second', () {
    var now = DateTime(2026);
    final meter = RateMeter(clock: () => now)..record(0);
    now = now.add(const Duration(milliseconds: 500));
    meter.record(1000);
    expect(meter.steadySpeed, 2000);
    now = now.add(const Duration(milliseconds: 500));
    meter.record(9000);
    expect(meter.bytesPerSecond, 9000);
    expect(meter.steadySpeed, 2000);
    now = now.add(const Duration(milliseconds: 500));
    expect(meter.steadySpeed, 9000);
  });

  testWidgets(
    'a fast incoming transfer changes the screen ten times a second',
    (tester) async {
      final backend = await pumpApp(tester);
      await _receive(tester, backend, 1);
      var changes = 0;
      _container(tester).listen(incomingProvider, (_, _) => changes++);
      for (var i = 1; i <= 100; i++) {
        backend.emit(_progress('0', i * 10));
        await tester.pump(const Duration(milliseconds: 10));
      }
      expect(changes, inInclusiveRange(8, 12));
      await settle(tester);
      expect(_container(tester).read(incomingProvider)!.receivedBytes, 1000);
    },
  );

  testWidgets('no file is lost when thousands arrive at once', (tester) async {
    final backend = await pumpApp(tester);
    await _receive(tester, backend, 2000);
    for (var i = 0; i < 2000; i++) {
      backend
        ..emit(_progress('$i', 1000))
        ..emit(_arrived('$i'));
    }
    // Comes right behind them, before the last batch is due.
    backend.emit(const NodeEvent.incomingFinished(session: 's1'));
    await tester.idle();
    final t = _container(tester).read(incomingProvider)!;
    expect(t.status, IncomingStatus.finished);
    expect(t.saved, hasLength(2000));
    expect(t.fraction, 1);
    await settle(tester);
    // The page lists all of them, and builds only those on screen.
    expect(find.byType(FileProgressTile).evaluate().length, lessThan(40));
  });

  testWidgets('the kind of an offered file is always in view', (tester) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    Future<void> show(String name, {String? folder}) => tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: ListView(
            children: [
              FileProgressTile(
                file: file('1', name, 1000, folder: folder),
                bytes: 0,
              ),
            ],
          ),
        ),
      ),
    );
    for (final name in [
      'invoice.pdf${' ' * 200}.exe',
      '${'holiday photo ' * 12}.jpg.exe',
    ]) {
      await show(name, folder: '${'a' * 200}/holiday.jpg/');
      final text = find.textContaining(RegExp(r'\.exe$'));
      expect(text, findsOneWidget);
      final paragraph = tester.renderObject<RenderParagraph>(
        find.descendant(of: text, matching: find.byType(RichText)),
      );
      expect(paragraph.didExceedMaxLines, isFalse);
      // Nothing of it is drawn outside the space it was given.
      final end = paragraph.getBoxesForSelection(
        TextSelection(
          baseOffset: paragraph.text.toPlainText().length - 4,
          extentOffset: paragraph.text.toPlainText().length,
        ),
      );
      expect(end, isNotEmpty);
      for (final box in end) {
        expect(box.right, lessThanOrEqualTo(paragraph.size.width + 0.5));
        expect(box.bottom, lessThanOrEqualTo(paragraph.size.height + 0.5));
      }
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('late progress does not bring back a cancelled transfer', (
    tester,
  ) async {
    final backend = await pumpApp(tester);
    await _receive(tester, backend, 2);
    backend
      ..emit(_progress('0', 100))
      ..emit(_progress('0', 200));
    await tester.idle();
    _container(tester).read(incomingProvider.notifier).cancel();
    backend.emit(_progress('0', 300));
    await settle(tester);
    expect(
      _container(tester).read(incomingProvider)!.status,
      IncomingStatus.cancelled,
    );
  });

  testWidgets('sending counts every update too, and then drops the copies', (
    tester,
  ) async {
    final discarded = <String>[];
    final backend = await pumpApp(
      tester,
      overrides: [pickedCopiesProvider.overrideWithValue(discarded.addAll)],
    );
    final container = _container(tester);
    container.read(sendQueueProvider.notifier).add(phone(), ['/tmp/a']);
    await settle(tester);
    final run = backend.sendCalls.single.id;
    backend
      ..update(
        run,
        SendUpdate.prepared(
          files: [for (var i = 0; i < 50; i++) file('$i', '$i.jpg', 1000)],
          totalSize: BigInt.from(50000),
        ),
      )
      ..update(run, const SendUpdate.accepted());
    for (var i = 0; i < 50; i++) {
      backend
        ..update(
          run,
          SendUpdate.progress(
            fileId: '$i',
            sent: BigInt.from(500),
            size: BigInt.from(1000),
          ),
        )
        ..update(run, SendUpdate.fileSent(fileId: '$i', alreadyThere: false));
    }
    await settle(tester);
    var t = container.read(sendQueueProvider).single;
    expect(t.sentBytes, 25000);
    expect(t.confirmed, hasLength(50));
    expect(discarded, isEmpty);
    backend.update(run, const SendUpdate.done());
    await settle(tester);
    t = container.read(sendQueueProvider).single;
    expect(t.status, SendStatus.done);
    expect(discarded, ['/tmp/a']);
  });

  test('only the copies of the file picker are deleted', () async {
    final root = await Directory.systemTemp.createTemp('way2go');
    addTearDown(() => root.delete(recursive: true));
    Future<File> make(String path) async {
      final f = File('${root.path}/$path');
      await f.parent.create(recursive: true);
      return f.writeAsString('x');
    }

    final copy = await make('cache/file_picker/uuid-1/video.mp4');
    final share = await make('cache/shared/1/photo.jpg');
    final own = await make('Download/video.mp4');
    await deletePickedCopies([
      copy.path,
      share.path,
      own.path,
      '${root.path}/cache/file_picker/gone/x',
      '${root.path}/cache/file_picker/../shared/1/photo.jpg',
    ]);
    expect(copy.parent.existsSync(), isFalse);
    expect(copy.parent.parent.existsSync(), isTrue);
    expect(share.existsSync(), isTrue);
    expect(own.existsSync(), isTrue);
  }, skip: Platform.isWindows);

  testWidgets('bars stand still when the user turned animations off', (
    tester,
  ) async {
    Widget bar(double value) => MediaQuery(
      data: const MediaQueryData(disableAnimations: true),
      child: MaterialApp(home: SmoothProgress(value: value)),
    );
    await tester.pumpWidget(bar(0.1));
    await tester.pumpWidget(bar(0.9));
    expect(
      tester
          .widget<LinearProgressIndicator>(find.byType(LinearProgressIndicator))
          .value,
      0.9,
    );
  });

  test('Windows shows Chinese in one font', () {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    expect(
      way2goTheme(Brightness.light).textTheme.bodyMedium!.fontFamilyFallback,
      contains('Microsoft YaHei UI'),
    );
  });
}
