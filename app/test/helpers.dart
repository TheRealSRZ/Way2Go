import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:way2go/main.dart';
import 'package:way2go/src/identity_store.dart';
import 'package:way2go/src/json_store.dart';
import 'package:way2go/src/rust/api/types.dart';
import 'package:way2go/src/screens/pairing_screen.dart';
import 'package:way2go/src/screens/settings_screen.dart';
import 'package:way2go/src/send_flow.dart';
import 'package:way2go/src/state/history.dart';
import 'package:way2go/src/state/providers.dart';
import 'package:way2go/src/state/settings.dart';

import 'fake_backend.dart';

const myFingerprint =
    '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef';
final phoneFingerprint = 'aa' * 32;

const testSettings = AppSettings(
  deviceName: 'Test PC',
  saveDir: r'C:\Users\me\Downloads\Way2Go',
);

NearbyDevice phone({String ip = '192.168.1.30'}) => NearbyDevice(
  fingerprint: phoneFingerprint,
  name: 'Pixel',
  kind: DeviceKind.phone,
  ip: ip,
  port: 52020,
);

/// This device, as it would answer on one of its own addresses.
NearbyDevice self({String ip = '192.168.56.1'}) => NearbyDevice(
  fingerprint: myFingerprint,
  name: 'Test PC',
  kind: DeviceKind.desktop,
  ip: ip,
  port: 52020,
);

TransferFile file(String id, String name, int size, {String? folder}) =>
    TransferFile(id: id, name: name, folder: folder, size: BigInt.from(size));

/// Runs the whole app against a [FakeBackend].
Future<FakeBackend> pumpApp(
  WidgetTester tester, {
  List<String>? pick = const ['/tmp/photo.jpg'],
  AppSettings settings = testSettings,
  JsonStore? settingsStore,
  JsonStore? historyStore,
  List<HistoryEntry> history = const [],
  FolderPicker? folderPicker,
}) async {
  final backend = FakeBackend(fingerprint: myFingerprint);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        backendProvider.overrideWithValue(backend),
        thisDeviceProvider.overrideWithValue(
          DeviceInfo(name: settings.deviceName, fingerprint: myFingerprint),
        ),
        initialSettingsProvider.overrideWithValue(settings),
        settingsStoreProvider.overrideWithValue(
          settingsStore ?? MemoryJsonStore(),
        ),
        initialHistoryProvider.overrideWithValue(history),
        historyStoreProvider.overrideWithValue(
          historyStore ?? MemoryJsonStore(),
        ),
        cryptoSummaryProvider.overrideWithValue('w2g-pq1: test'),
        autoScanDelayProvider.overrideWithValue(null),
        canScanProvider.overrideWithValue(false),
        pathPickerProvider.overrideWithValue((_) async => pick),
        if (folderPicker != null)
          folderPickerProvider.overrideWithValue(folderPicker),
      ],
      child: const Way2GoApp(),
    ),
  );
  return backend;
}

/// Lets stream events arrive, widgets rebuild and route transitions finish. Not
/// `pumpAndSettle`, because the send screen's progress bar never settles.
Future<void> settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 500));
  await tester.pump(const Duration(milliseconds: 500));
}
