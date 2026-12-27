import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_rust_bridge/flutter_rust_bridge.dart'
    show AnyhowException;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:way2go/src/android/background_transfers.dart';
import 'package:way2go/src/android/local_network.dart';
import 'package:way2go/src/handoff.dart';
import 'package:way2go/src/l10n.dart';
import 'package:way2go/src/network_help.dart';
import 'package:way2go/src/picked_copies.dart';
import 'package:way2go/src/rust/api/browser_share.dart';
import 'package:way2go/src/rust/api/network.dart' show WindowsFirewall;
import 'package:way2go/src/rust/api/types.dart';
import 'package:way2go/src/screens/browser_share_screen.dart';
import 'package:way2go/src/screens/home_screen.dart';
import 'package:way2go/src/screens/receive_screen.dart';
import 'package:way2go/src/state/browser_share.dart';
import 'package:way2go/src/state/history.dart';
import 'package:way2go/src/state/ready_files.dart';
import 'package:way2go/src/state/settings.dart';

import 'background_transfers_test.dart' show FakeHost, offerEvent;
import 'desktop_test.dart' show FakeShell;
import 'fake_backend.dart';
import 'handoff_test.dart' show FakeHandoff;
import 'helpers.dart';
import 'local_network_test.dart' show FakeNetworkHost, leaveAndReturn;

BrowserShareLink link(String network, String ip) => BrowserShareLink(
  interfaceName: network,
  address: 'https://$ip:52021',
  link: 'https://$ip:52021/s/ABCDEFGHJKMN',
);

class FakeShare extends Fake implements BrowserShare {
  FakeShare(this._files, this._links);

  final List<TransferFile> _files;
  final List<BrowserShareLink> _links;
  final _events = StreamController<BrowserShareEvent>();
  int stops = 0;

  @override
  String get code => 'ABCD-EFGH-JKMN';

  @override
  List<TransferFile> files() => _files;

  @override
  List<BrowserShareLink> links() => [..._links];

  @override
  Stream<BrowserShareEvent> events() => _events.stream;

  @override
  void stop() => stops++;

  void emit(BrowserShareEvent event) => _events.add(event);

  void open(int visitor, {String? browser, String? system, bool safe = true}) =>
      emit(
        BrowserShareEvent.opened(
          visitor: visitor,
          ip: '192.168.1.${50 + visitor}',
          browser: browser,
          system: system,
          quantumSafe: safe,
        ),
      );

  void begin(int visitor, int? file, int size, {int sent = 0}) => emit(
    BrowserShareEvent.started(
      visitor: visitor,
      file: file,
      sent: BigInt.from(sent),
      size: BigInt.from(size),
    ),
  );

  void move(int visitor, int? file, int sent) => emit(
    BrowserShareEvent.progress(
      visitor: visitor,
      file: file,
      sent: BigInt.from(sent),
    ),
  );
}

/// Starts [FakeShare]s in place of the core.
class FakeStarter {
  final shares = <FakeShare>[];
  final paths = <List<String>>[];
  final names = <String>[];
  Object? error;

  /// Holds the next start up until it completes.
  Completer<void>? gate;

  List<TransferFile> files = [
    file('0', 'photo.jpg', 1000, folder: 'Trip/'),
    file('1', 'notes.txt', 200),
    file('2', 'film.mp4', 100 << 20),
  ];
  List<BrowserShareLink> links = [link('Wi-Fi', '192.168.1.20')];

  FakeShare get last => shares.last;

  Future<BrowserShare> call({
    required List<String> paths,
    required String deviceName,
    required int utcOffset,
  }) async {
    this.paths.add(paths);
    names.add(deviceName);
    await gate?.future;
    if (error != null) throw error!;
    shares.add(FakeShare(files, links));
    return shares.last;
  }

  Override get override => browserShareStarterProvider.overrideWithValue(call);
}

void main() {
  late FakeStarter starter;
  late FakeBackend backend;
  late FakeHandoff handoff;
  late List<List<String>> discardedPicks;

  setUp(() {
    starter = FakeStarter();
    handoff = FakeHandoff();
    discardedPicks = [];
  });

  Future<void> pump(
    WidgetTester tester, {
    List<String>? pick = const ['/tmp/photo.jpg'],
    AppSettings settings = testSettings,
    FakeShell? shell,
    List<Override> overrides = const [],
  }) async {
    backend = await pumpApp(
      tester,
      pick: pick,
      settings: settings,
      handoff: handoff,
      shell: shell,
      overrides: [
        starter.override,
        pickedCopiesProvider.overrideWithValue(discardedPicks.add),
        ...overrides,
      ],
    );
    await settle(tester);
  }

  Future<void> openShare(WidgetTester tester) async {
    await tapVisible(tester, find.byKey(const Key('browser-share')));
    await settle(tester);
  }

  /// Lets what was emitted arrive, past the pause between two batches.
  Future<void> events(WidgetTester tester) async {
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 150));
    await tester.pump();
  }

  ProviderContainer container(WidgetTester tester) => ProviderScope.containerOf(
    tester.element(find.byType(HomeScreen, skipOffstage: false)),
  );

  BrowserShareState? shareState(WidgetTester tester) =>
      container(tester).read(browserShareProvider);

  Finder onScreen(String text) => find.textContaining(text);

  testWidgets('shows how to open the page and what the browser will say', (
    tester,
  ) async {
    await pump(tester);
    await openShare(tester);
    expect(starter.paths, [
      ['/tmp/photo.jpg'],
    ]);
    expect(starter.names, ['Test PC']);
    expect(find.byType(QrImageView), findsOneWidget);
    expect(find.text('https://192.168.1.20:52021'), findsOneWidget);
    expect(find.text('ABCD-EFGH-JKMN'), findsOneWidget);
    // The code is only in the QR code and in its own line, not in the address to type.
    expect(onScreen('ABCDEFGHJKMN'), findsNothing);
    await tester.scrollUntilVisible(
      find.text(en.browserWarningBody),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    expect(en.browserWarningBody, contains('cannot check who runs this page'));
    expect(en.browserWarningBody, contains('weaker'));
    await tester.scrollUntilVisible(
      find.text('Trip and 2 more'),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text(en.browserNobodyYet), findsOneWidget);
    expect(find.text('3 files · 100 MB'), findsOneWidget);
  });

  testWidgets('nothing is shared when the user picks nothing', (tester) async {
    await pump(tester, pick: null);
    await openShare(tester);
    expect(starter.paths, isEmpty);
    expect(find.byType(BrowserShareScreen), findsNothing);
  });

  testWidgets('leaving closes the page and deletes the copies', (tester) async {
    await pump(tester);
    await openShare(tester);
    expect(discardedPicks, isEmpty);
    await tester.pageBack();
    await settle(tester);
    expect(starter.last.stops, 1);
    expect(shareState(tester), isNull);
    expect(discardedPicks, [
      ['/tmp/photo.jpg'],
    ]);
  });

  testWidgets('a page that opens after the user left is closed at once', (
    tester,
  ) async {
    starter.gate = Completer();
    await pump(tester);
    await openShare(tester);
    expect(find.text(en.browserStarting), findsOneWidget);
    await tester.tap(find.text(en.cancel));
    await settle(tester);
    starter.gate!.complete();
    await settle(tester);
    expect(starter.last.stops, 1);
    expect(shareState(tester), isNull);
  });

  testWidgets('files shared from another app are kept until sharing ends', (
    tester,
  ) async {
    await pump(tester);
    handoff.emit(const HandoffPreparing(shareId: 7, count: 1));
    await settle(tester);
    await openShare(tester);
    expect(starter.paths, isEmpty, reason: 'they are not all there yet');

    handoff.emit(const HandoffReady(paths: ['/cache/shared/7/a'], shareId: 7));
    await settle(tester);
    await openShare(tester);
    expect(starter.paths.single, ['/cache/shared/7/a']);
    expect(handoff.discarded, isEmpty);
    await tester.tap(find.text(en.stopSharing));
    await settle(tester);
    expect(find.byType(BrowserShareScreen), findsNothing);
    expect(handoff.discarded, [7]);
  });

  testWidgets('text that waits for a device is not lost, and not shared', (
    tester,
  ) async {
    await pump(tester);
    handoff.emit(const HandoffReady(text: 'my secret', shareId: 9));
    await settle(tester);
    await openShare(tester);
    expect(find.text(en.browserFilesOnly), findsOneWidget);
    expect(find.byType(BrowserShareScreen), findsNothing);
    expect(starter.paths, isEmpty);
    expect(container(tester).read(readyFilesProvider)?.text, 'my secret');
  });

  testWidgets(
    'asks for the network on Android 17, and says when it is blocked',
    (tester) async {
      final host = FakeNetworkHost(answers: [LocalNetworkAnswer.refused]);
      await pump(
        tester,
        overrides: [localNetworkHostProvider.overrideWithValue(host)],
      );
      await openShare(tester);
      expect(host.questions, 1);
      expect(find.byKey(const Key('local-network-blocked')), findsOneWidget);

      host.access = LocalNetworkAccess.granted;
      await leaveAndReturn(tester);
      expect(find.byKey(const Key('local-network-blocked')), findsNothing);
      expect(starter.last.stops, 0);
    },
  );

  testWidgets('new files wait behind a page that is open', (tester) async {
    await pump(tester);
    await openShare(tester);
    handoff.emit(const HandoffReady(paths: ['/cache/shared/8/b'], shareId: 8));
    await settle(tester);
    expect(find.byType(BrowserShareScreen), findsOneWidget);
    expect(find.text(en.browserOthersWait), findsOneWidget);
    expect(starter.last.stops, 0);
    await tester.tap(find.text(en.stopSharing));
    await settle(tester);
    await tester.drag(find.byType(ListView), const Offset(0, 4000));
    await settle(tester);
    expect(find.byKey(const Key('ready-files')), findsOneWidget);
  });

  testWidgets('an offer comes on top and leaves the page open', (tester) async {
    await pump(tester);
    await openShare(tester);
    backend.emit(offerEvent());
    await settle(tester);
    expect(find.byType(ReceiveScreen), findsOneWidget);
    expect(starter.last.stops, 0);
    expect(shareState(tester)!.isOpen, isTrue);
  });

  testWidgets('shows who downloads what, and puts it in the history', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(800, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await pump(tester);
    await openShare(tester);
    starter.last
      ..open(1, browser: 'Safari', system: 'iPhone')
      ..open(2, safe: false);
    await events(tester);
    expect(find.text('Safari (iPhone)'), findsOneWidget);
    expect(find.text('192.168.1.51'), findsOneWidget);
    expect(find.text(en.browserQuantumSafe), findsOneWidget);
    expect(find.text(en.browserUnknown), findsOneWidget);
    expect(find.text(en.browserNotQuantumSafe), findsOneWidget);

    starter.last
      ..begin(1, 0, 1000)
      ..begin(1, 2, 100 << 20)
      ..move(1, 2, 50 << 20);
    await events(tester);
    expect(find.text('photo.jpg'), findsOneWidget);
    expect(find.text('film.mp4'), findsOneWidget);
    expect(find.text('50.0 MB of 100 MB'), findsOneWidget);
    expect(find.text('2 downloads running'), findsOneWidget);

    starter.last
      ..emit(const BrowserShareEvent.finished(visitor: 1, file: 0))
      ..emit(const BrowserShareEvent.stopped(visitor: 1, file: 2));
    await events(tester);
    expect(find.text('1 file downloaded'), findsOneWidget);
    expect(find.text(en.browserStoppedEarly), findsOneWidget);
    expect(find.text(en.browserKeepOpen), findsOneWidget);

    // Carries on where it was.
    starter.last.begin(1, 2, 100 << 20, sent: 50 << 20);
    await events(tester);
    expect(find.text(en.browserStoppedEarly), findsNothing);
    starter.last
      ..emit(const BrowserShareEvent.finished(visitor: 1, file: 2))
      ..begin(2, null, 105 << 20)
      ..emit(const BrowserShareEvent.finished(visitor: 2));
    await events(tester);
    expect(find.text('2 files downloaded'), findsOneWidget);
    expect(find.text(en.browserAllDone), findsOneWidget);

    await tester.tap(find.text(en.stopSharing));
    await settle(tester);
    final entries = container(tester).read(historyProvider);
    expect(
      [for (final e in entries) (e.peerName, e.label, e.more, e.fileCount)],
      [(en.browserUnknown, 'Trip', 2, 3), ('Safari (iPhone)', 'Trip', 1, 2)],
    );
    expect(entries.first.direction, TransferDirection.sent);
    expect(entries.last.peerKind, DeviceKind.phone);
    expect(entries.last.totalBytes, 1000 + (100 << 20));
  });

  testWidgets('asks before breaking off a download', (tester) async {
    await pump(tester);
    await openShare(tester);
    starter.last
      ..open(1)
      ..begin(1, null, 1000);
    await events(tester);
    await tester.pageBack();
    await settle(tester);
    expect(find.text(en.browserLeaveTitle), findsOneWidget);
    await tester.tap(find.text(en.keepSharing));
    await settle(tester);
    expect(starter.last.stops, 0);
    expect(find.byType(BrowserShareScreen), findsOneWidget);

    await tester.tap(find.text(en.stopSharing));
    await settle(tester);
    await tester.tap(find.text(en.stopSharing).last);
    await settle(tester);
    expect(starter.last.stops, 1);
    expect(find.byType(BrowserShareScreen), findsNothing);
    expect(container(tester).read(historyProvider), isEmpty);
  });

  testWidgets('says so when nobody used the page, and can open a new one', (
    tester,
  ) async {
    await pump(tester);
    await openShare(tester);
    starter.last.emit(const BrowserShareEvent.ended(idle: true));
    await settle(tester);
    expect(find.text(en.browserEndedTitle), findsOneWidget);
    expect(find.text('ABCD-EFGH-JKMN'), findsNothing);
    expect(discardedPicks, isEmpty, reason: 'needed to share again');
    await tester.tap(find.text(en.browserShareAgain));
    await settle(tester);
    expect(starter.shares, hasLength(2));
    expect(starter.paths.last, ['/tmp/photo.jpg']);
    expect(find.text('ABCD-EFGH-JKMN'), findsOneWidget);
  });

  testWidgets('a broken event stream closes the page', (tester) async {
    await pump(tester);
    await openShare(tester);
    starter.last._events.addError('gone');
    await settle(tester);
    expect(starter.last.stops, 1);
    expect(find.text(en.browserEndedTitle), findsOneWidget);
  });

  testWidgets('a second tap opens no second page', (tester) async {
    await pump(tester);
    final tile = find.byKey(const Key('browser-share'));
    await tester.ensureVisible(tile);
    await tester.pump();
    await tester.tap(tile);
    await tester.tap(tile);
    await settle(tester);
    expect(starter.paths, hasLength(1));
    await tester.pageBack();
    await settle(tester);
    expect(find.byType(BrowserShareScreen), findsNothing);
    await openShare(tester);
    expect(starter.paths, hasLength(2));
  });

  testWidgets('says what to check if it could not open, and tries again', (
    tester,
  ) async {
    starter.error = AnyhowException('no permission\n\nStack backtrace: x');
    await pump(tester);
    await openShare(tester);
    expect(find.text(en.browserFailedTitle), findsOneWidget);
    expect(find.text(en.browserFailedBody), findsOneWidget);
    expect(onScreen('no permission'), findsNothing);
    starter.error = null;
    await tester.tap(find.text(en.tryAgain));
    await settle(tester);
    expect(find.text('ABCD-EFGH-JKMN'), findsOneWidget);
    expect(discardedPicks, isEmpty);
  });

  testWidgets('offers every network, and follows a change', (tester) async {
    starter.links = [
      link('Wi-Fi', '192.168.1.20'),
      // Two addresses on one network.
      link('Ethernet', '10.0.0.2'),
      link('Ethernet', '10.0.0.3'),
    ];
    await pump(tester);
    await openShare(tester);
    await tester.tap(find.text('Wi-Fi · 192.168.1.20'));
    await settle(tester);
    await tester.tap(find.text('Ethernet · 10.0.0.3').last);
    await settle(tester);
    expect(find.text('https://10.0.0.3:52021'), findsOneWidget);

    starter.links
      ..clear()
      ..add(link('Ethernet', '10.0.0.9'));
    await tester.pump(networkRecheckInterval);
    await settle(tester);
    expect(find.text('https://10.0.0.9:52021'), findsOneWidget);

    starter.links.clear();
    await tester.pump(networkRecheckInterval);
    await settle(tester);
    expect(find.text(en.hintNoNetwork), findsOneWidget);
    expect(find.byType(QrImageView), findsNothing);
  });

  testWidgets('explains a firewall that keeps browsers out', (tester) async {
    await pump(
      tester,
      overrides: [
        networkStatusReaderProvider.overrideWithValue(
          () async => const NetworkStatus(
            interfaces: [wifi],
            windowsFirewall: WindowsFirewall.blocksOnPrivate,
          ),
        ),
      ],
    );
    await openShare(tester);
    expect(find.text(en.browserFirewallBlocks), findsOneWidget);
    expect(find.text(en.openWindowsSecurity), findsOneWidget);
  });

  testWidgets('keeps the Android service running until sharing ends', (
    tester,
  ) async {
    final host = FakeHost();
    await pump(
      tester,
      overrides: [backgroundHostProvider.overrideWithValue(host)],
    );
    await openShare(tester);
    expect(host.calls, containsAllInOrder(['permission', 'start']));
    expect(host.notices.last.title, en.browserShareTitle);
    expect(host.notices.last.percent, isNull);
    starter.last
      ..open(1, browser: 'Safari', system: 'iPhone')
      ..begin(1, 0, 1000)
      ..move(1, 0, 400);
    await events(tester);
    await tester.pump(const Duration(seconds: 2));
    expect(host.notices.last.percent, 40);
    expect(host.notices.last.text, isNot(contains('photo')));
    expect(host.calls, isNot(contains('stop')));
    starter.last.emit(const BrowserShareEvent.finished(visitor: 1, file: 0));
    await events(tester);
    expect(host.calls, isNot(contains('stop')));
    await tester.tap(find.text(en.stopSharing));
    await settle(tester);
    expect(host.calls.last, 'stop');
  });

  testWidgets('quitting asks while someone downloads, and closes the page', (
    tester,
  ) async {
    final shell = FakeShell();
    await pump(tester, shell: shell);
    await openShare(tester);
    starter.last
      ..open(1)
      ..begin(1, 0, 1000);
    await events(tester);
    shell.pickQuit();
    await settle(tester);
    expect(find.text(en.quitWhileBusyTitle), findsOneWidget);
    expect(starter.last.stops, 0);
    await tester.tap(find.text(en.quitAndStop));
    await settle(tester);
    await tester.pump(const Duration(seconds: 1));
    expect(starter.last.stops, 1);
    expect(shell.calls, contains('quit'));
  });

  testWidgets('quitting closes a page that nobody uses without asking', (
    tester,
  ) async {
    final shell = FakeShell();
    await pump(tester, shell: shell);
    await openShare(tester);
    shell.pickQuit();
    await settle(tester);
    expect(starter.last.stops, 1);
    expect(shell.calls, contains('quit'));
  });

  testWidgets('a browser that keeps coming back does not fill the memory', (
    tester,
  ) async {
    await pump(tester);
    await openShare(tester);
    starter.last
      ..open(1, browser: 'Safari')
      ..begin(1, 0, 1000);
    for (var i = 2; i < 500; i++) {
      starter.last.open(i);
    }
    await events(tester);
    final visitors = shareState(tester)!.visitors;
    expect(visitors, hasLength(BrowserShareNotifier.maxVisitors));
    expect(visitors.keys, contains(1), reason: 'still downloading');
    expect(visitors.keys, contains(499));
  });

  for (final (name, size, scale) in const [
    ('a small phone', Size(320, 568), 1.0),
    ('a small phone with large text', Size(360, 640), 2.0),
    ('a PC', Size(1280, 720), 1.0),
  ]) {
    for (final language in [
      AppLanguage.english,
      AppLanguage.malay,
      AppLanguage.chinese,
    ]) {
      testWidgets('fits $name in ${language.name}', (tester) async {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1;
        tester.platformDispatcher.textScaleFactorTestValue = scale;
        addTearDown(tester.view.reset);
        addTearDown(tester.platformDispatcher.clearAllTestValues);
        starter.links = [
          link('Wi-Fi', '192.168.100.120'),
          link('Ethernet adapter 2', '192.168.100.121'),
        ];
        await pump(tester, settings: testSettings.copyWith(language: language));
        await openShare(tester);
        starter.last
          ..open(1, browser: 'Samsung Internet', system: 'Android')
          ..open(2, browser: 'Safari', system: 'iPhone', safe: false)
          ..begin(1, null, 105 << 20)
          ..move(1, null, 20 << 20)
          ..begin(2, 1, 200)
          ..emit(const BrowserShareEvent.stopped(visitor: 2, file: 1))
          ..emit(const BrowserShareEvent.finished(visitor: 2, file: 0));
        await events(tester);
        await tester.drag(find.byType(ListView).last, const Offset(0, -4000));
        await settle(tester);
        starter.last
          ..emit(const BrowserShareEvent.finished(visitor: 1))
          ..emit(const BrowserShareEvent.ended(idle: true));
        await settle(tester);
        expect(shareState(tester)!.phase, BrowserSharePhase.ended);
      });
    }
  }
}
