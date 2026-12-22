import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:way2go/src/l10n.dart';
import 'package:way2go/src/screens/pairing_screen.dart';
import 'package:way2go/src/state/providers.dart';
import 'package:way2go/src/state/settings.dart';
import 'package:way2go/src/widgets/qr_scanner.dart';

import 'fake_backend.dart';
import 'helpers.dart';

/// Stands in for `QrScanner.kt`: creates the views and records what Dart asks of them.
class FakeCamera {
  FakeCamera(this._messenger) {
    _messenger.setMockMethodCallHandler(SystemChannels.platform_views, (
      call,
    ) async {
      final arguments = call.arguments;
      if (call.method == 'create') {
        final id = (arguments as Map)['id'] as int;
        open.add(id);
        _messenger.setMockMethodCallHandler(_channel(id), (call) async {
          calls.add(call.method);
          return null;
        });
        return id; // The texture to draw.
      }
      if (call.method == 'dispose') open.remove((arguments as Map)['id']);
      if (call.method == 'resize') {
        return {
          'width': (arguments as Map)['width'],
          'height': arguments['height'],
        };
      }
      return null;
    });
  }

  final TestDefaultBinaryMessenger _messenger;

  /// Views that exist now, by id.
  final open = <int>[];
  final calls = <String>[];

  static MethodChannel _channel(int id) =>
      MethodChannel('fyi.way2go.app/qr_scanner/$id');

  /// Sends a message as the Kotlin side would.
  Future<void> send(WidgetTester tester, String method, Object? value) async {
    await _messenger.handlePlatformMessage(
      _channel(open.last).name,
      const StandardMethodCodec().encodeMethodCall(MethodCall(method, value)),
      (_) {},
    );
    await tester.pump();
  }
}

void main() {
  late FakeCamera camera;
  late List<String> codes;

  Future<void> pumpScanner(WidgetTester tester) async {
    camera = FakeCamera(tester.binding.defaultBinaryMessenger);
    codes = [];
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(body: QrScanner(onCode: codes.add)),
      ),
    );
    await tester.pump();
  }

  testWidgets('starts the camera when it appears and closes it on leaving', (
    tester,
  ) async {
    await pumpScanner(tester);
    expect(camera.calls, ['start']);
    await camera.send(tester, 'state', 'running');
    expect(find.byType(FilledButton), findsNothing);

    await tester.pumpWidget(const SizedBox());
    await tester.pump();
    expect(camera.open, isEmpty);
  });

  testWidgets('closes the camera while another screen covers it', (
    tester,
  ) async {
    await pumpScanner(tester);
    final navigator = tester.state<NavigatorState>(find.byType(Navigator));
    navigator.push(MaterialPageRoute<void>(builder: (_) => const Scaffold()));
    await tester.pumpAndSettle();
    expect(camera.open, isEmpty);

    navigator.pop();
    await tester.pumpAndSettle();
    expect(camera.open, hasLength(1));
    expect(camera.calls, ['start', 'start']);
  });

  testWidgets('a denied permission can be asked for again', (tester) async {
    await pumpScanner(tester);
    await camera.send(tester, 'state', 'denied');
    expect(find.textContaining('needs the camera'), findsOneWidget);

    await tester.tap(find.text('Allow camera'));
    expect(camera.calls, ['start', 'start']);
    await camera.send(tester, 'state', 'running');
    expect(find.textContaining('needs the camera'), findsNothing);
  });

  testWidgets('a blocked permission leads to the settings', (tester) async {
    await pumpScanner(tester);
    await camera.send(tester, 'state', 'blocked');
    await tester.tap(find.text('Open settings'));
    expect(camera.calls, ['start', 'openSettings']);
  });

  testWidgets('explains a missing camera and one that does not start', (
    tester,
  ) async {
    await pumpScanner(tester);
    await camera.send(tester, 'state', 'missing');
    expect(find.textContaining('has no camera'), findsOneWidget);
    expect(find.byType(FilledButton), findsNothing);

    await camera.send(tester, 'state', 'unavailable');
    await tester.tap(find.text('Try again'));
    expect(camera.calls, ['start', 'start']);
  });

  testWidgets('passes on only short way2go links', (tester) async {
    await pumpScanner(tester);
    const link = 'way2go://192.168.1.30:52020/abc';
    await camera.send(tester, 'code', 'https://example.com');
    await camera.send(tester, 'code', 'WIFI:S:way2go://;;');
    await camera.send(tester, 'code', 'way2go://${'a' * maxScannedLength}');
    await camera.send(tester, 'code', 42);
    await camera.send(tester, 'code', null);
    expect(codes, isEmpty);
    await camera.send(tester, 'code', link);
    expect(codes, [link]);
  });

  testWidgets('the pairing screen tries each code once', (tester) async {
    // A phone in portrait, so the link field below the camera is on screen.
    tester.view
      ..physicalSize = const Size(400, 900)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    camera = FakeCamera(tester.binding.defaultBinaryMessenger);
    final backend = _CountingBackend();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          backendProvider.overrideWithValue(backend),
          initialSettingsProvider.overrideWithValue(testSettings),
          canScanProvider.overrideWithValue(true),
        ],
        child: const MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: PairingScreen(),
        ),
      ),
    );
    expect(camera.open, isEmpty, reason: 'only the Scan tab opens the camera');
    await tester.tap(find.text('Scan a code'));
    await tester.pumpAndSettle();
    expect(camera.calls, ['start']);

    await camera.send(tester, 'code', 'way2go://one');
    await camera.send(tester, 'code', 'way2go://one');
    expect(backend.tried, ['way2go://one']);
    expect(find.textContaining('not a Way2Go code'), findsOneWidget);
    await camera.send(tester, 'code', 'way2go://two');
    expect(backend.tried, ['way2go://one', 'way2go://two']);

    // Pasting a link works whatever the camera does.
    await camera.send(tester, 'state', 'blocked');
    await tester.enterText(find.byType(TextField), 'way2go://three');
    await tester.tap(find.text('Connect'));
    await tester.pump();
    expect(backend.tried.last, 'way2go://three');
  });
}

/// Records the links it is asked to check and refuses them all.
class _CountingBackend extends FakeBackend {
  _CountingBackend() : super(fingerprint: myFingerprint);

  final tried = <String>[];

  @override
  Never parsePairingLink(String link) {
    tried.add(link);
    throw const FormatException('not a link');
  }
}
