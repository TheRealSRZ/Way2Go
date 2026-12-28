import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:way2go/src/file_risk.dart';
import 'package:way2go/src/l10n.dart';
import 'package:way2go/src/rust/api/types.dart';
import 'package:way2go/src/state/settings.dart';
import 'package:way2go/src/state/trusted.dart';
import 'package:way2go/src/widgets/common.dart';

import 'fake_backend.dart';
import 'helpers.dart';
import 'layout_test.dart' show loadRealFonts, screen, scrollThrough;

final warning = find.byKey(const Key('risk-warning'));

final pixel = TrustedDevice(
  fingerprint: phoneFingerprint,
  name: 'Pixel',
  kind: DeviceKind.phone,
  verifiedAt: DateTime(2026, 9, 30),
);

final harmless = [
  file('1', 'IMG_2031.jpg', 5 << 20),
  file('2', 'notes.txt', 900),
];

/// One of each kind, behind ordinary files and out of order.
final risky = [
  ...harmless,
  file('3', 'backup.iso', 9 << 20, risk: FileRisk.diskImage),
  file('4', 'budget.xlsm', 9 << 10, risk: FileRisk.macros),
  file('5', 'game.apk', 9 << 20, risk: FileRisk.androidApp),
  file('6', 'setup.exe', 9 << 20, risk: FileRisk.program),
  file('7', 'tool.msi', 9 << 20, risk: FileRisk.program),
  file(
    '8',
    'invoice.pdf${' ' * 60}.exe',
    9 << 20,
    folder: 'Documents/',
    risk: FileRisk.disguised,
  ),
];

Future<FakeBackend> offer(
  WidgetTester tester,
  List<TransferFile> files, {
  bool trusted = false,
  AppSettings settings = testSettings,
}) async {
  final backend = await pumpApp(
    tester,
    settings: settings,
    trusted: [if (trusted) pixel],
  );
  await settle(tester);
  backend.emit(
    NodeEvent.incomingOffer(
      session: 's1',
      fingerprint: phoneFingerprint,
      senderName: 'Pixel',
      senderKind: DeviceKind.phone,
      verificationCode: 'QWER5678TYUI',
      files: files,
      totalSize: files.fold(BigInt.zero, (sum, f) => sum + f.size),
      enoughSpace: true,
      ampleSpace: true,
    ),
  );
  await settle(tester);
  return backend;
}

void main() {
  test('risky files come first, and ordinary offers stay as they are', () {
    expect(riskyFirst(harmless), same(harmless));
    expect(
      [for (final f in riskyFirst(risky)) f.id],
      ['8', '6', '7', '5', '4', '3', '1', '2'],
    );
  });

  test('10,000 files are sorted in no time', () {
    final many = [
      for (var i = 0; i < 10000; i++)
        file(
          '$i',
          'f$i',
          1,
          risk: i.isEven ? null : FileRisk.values[i % FileRisk.values.length],
        ),
    ];
    final watch = Stopwatch()..start();
    expect(riskyFirst(many), hasLength(many.length));
    expect(watch.elapsedMilliseconds, lessThan(200));
  });

  testWidgets('an ordinary offer has no warning and no marks', (tester) async {
    await offer(tester, harmless);
    expect(warning, findsNothing);
    expect(find.byIcon(Icons.warning_amber), findsNothing);
    expect(find.text('IMG_2031.jpg'), findsOneWidget);
  });

  testWidgets('says how many there are, of what kind and what to do', (
    tester,
  ) async {
    screen(tester, const Size(412, 2000), 1);
    final backend = await offer(tester, risky);
    for (final text in [
      '6 files could do harm when opened',
      '2 programs, scripts or shortcuts',
      '1 Android app',
      '1 document that can contain macros',
      '1 disk image, which can hold programs',
      en.riskAdvice,
    ]) {
      expect(
        find.descendant(of: warning, matching: find.text(text)),
        findsOneWidget,
        reason: text,
      );
    }
    expect(
      find.descendant(
        of: warning,
        matching: find.textContaining('1 program with a name like a document'),
      ),
      findsOneWidget,
    );
    // Above the list, in which the most deceptive one is on top, with its real ending.
    final first = find.byType(FileProgressTile).first;
    expect(
      tester.getBottomLeft(warning).dy,
      lessThan(tester.getTopLeft(first).dy),
    );
    expect(
      find.descendant(of: first, matching: find.textContaining('.exe')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: first, matching: find.text(en.riskMarkDisguised)),
      findsOneWidget,
    );

    // Accepting takes one tap, as ever.
    await tester.tap(find.text(en.accept));
    await settle(tester);
    expect(backend.responses, [('s1', true)]);
  });

  testWidgets('an offer that replaces another shows its warning at once', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(400, 500);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final many = [
      for (var i = 0; i < 200; i++) file('$i', 'photo $i.jpg', 1000),
    ];
    final backend = await offer(tester, many);
    await tester.drag(find.byType(Scrollable).first, const Offset(0, -3000));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('receive-status')), findsNothing);
    backend
      ..emit(const NodeEvent.incomingCancelled(session: 's1', byPeer: true))
      ..emit(
        NodeEvent.incomingOffer(
          session: 's2',
          fingerprint: phoneFingerprint,
          senderName: 'Pixel',
          senderKind: DeviceKind.phone,
          verificationCode: 'QWER5678TYUI',
          files: [risky.last, ...many],
          totalSize: BigInt.from(201000),
          enoughSpace: true,
          ampleSpace: true,
        ),
      );
    await settle(tester);
    expect(find.byKey(const Key('receive-status')), findsOneWidget);
    expect(warning, findsOneWidget);
  });

  testWidgets('Accept stands back for a disguised program', (tester) async {
    final accept = find.widgetWithText(FilledButton, en.accept);
    await offer(tester, risky);
    expect(find.widgetWithText(OutlinedButton, en.accept), findsOneWidget);
    expect(accept, findsNothing);
    await offer(tester, risky, trusted: true);
    expect(accept, findsOneWidget);
  });

  testWidgets('speaks more softly for a trusted device', (tester) async {
    await offer(tester, risky, trusted: true);
    await tester.scrollUntilVisible(
      warning,
      200,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text(en.riskAdviceTrusted), findsOneWidget);
    expect(find.text(en.riskAdvice), findsNothing);
  });

  testWidgets('the marks stay when the files have arrived', (tester) async {
    screen(tester, const Size(412, 2000), 1);
    final backend = await offer(tester, risky);
    await tester.tap(find.text(en.accept));
    await settle(tester);
    for (final f in risky) {
      backend.emit(
        NodeEvent.fileReceived(
          session: 's1',
          fileId: f.id,
          path: '/x/${f.id}',
          alreadyThere: false,
        ),
      );
    }
    backend.emit(const NodeEvent.incomingFinished(session: 's1'));
    await settle(tester);
    expect(warning, findsNothing);
    expect(find.text(en.riskMarkProgram), findsNWidgets(2));
    expect(find.text(en.riskMarkAndroidApp), findsOneWidget);
    expect(find.byIcon(Icons.warning_amber), findsNWidgets(6));
    expect(find.byIcon(Icons.check_circle), findsNWidgets(risky.length));
  });

  testWidgets('a screen reader hears the kind with the name', (tester) async {
    final handle = tester.ensureSemantics();
    await offer(tester, [file('1', 'setup.exe', 1024, risk: FileRisk.program)]);
    await tester.scrollUntilVisible(
      find.text('setup.exe'),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    expect(
      find.bySemanticsLabel(
        RegExp('setup.exe\n${RegExp.escape(en.riskMarkProgram)}'),
      ),
      findsOneWidget,
    );
    expect(find.text('1 file could do harm when opened'), findsOneWidget);
    handle.dispose();
  });

  testWidgets('files this device sends carry no marks', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Material(child: FileProgressTile(file: risky.last, bytes: 0)),
      ),
    );
    expect(find.byIcon(Icons.warning_amber), findsNothing);
  });

  group('fits', () {
    setUpAll(loadRealFonts);
    for (final language in [AppLanguage.malay, AppLanguage.chinese]) {
      for (final trusted in [false, true]) {
        for (final (size, scale) in const [
          (Size(360, 780), 1.3),
          (Size(360, 780), 2.0),
          (Size(1280, 720), 1.3),
        ]) {
          testWidgets('${language.name} at ${size.width.round()} x$scale, '
              '${trusted ? 'trusted' : 'new'} sender', (tester) async {
            screen(tester, size, scale);
            await offer(
              tester,
              risky,
              trusted: trusted,
              settings: testSettings.copyWith(language: language),
            );
            await scrollThrough(tester);
          });
        }
      }
    }
  });
}
