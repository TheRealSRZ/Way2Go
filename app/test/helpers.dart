import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' show Locale, Scrollable;
import 'package:way2go/main.dart';
import 'package:way2go/src/desktop/desktop_shell.dart';
import 'package:way2go/src/handoff.dart';
import 'package:way2go/src/identity_store.dart';
import 'package:way2go/src/json_store.dart';
import 'package:way2go/src/l10n.dart';
import 'package:way2go/src/rust/api/network.dart' show NetworkInterfaceInfo;
import 'package:way2go/src/rust/api/types.dart';
import 'package:way2go/src/screens/pairing_screen.dart';
import 'package:way2go/src/screens/settings_screen.dart';
import 'package:way2go/src/secure_store.dart';
import 'package:way2go/src/send_flow.dart';
import 'package:way2go/src/state/device_groups.dart';
import 'package:way2go/src/state/history.dart';
import 'package:way2go/src/state/providers.dart';
import 'package:way2go/src/state/settings.dart';
import 'package:way2go/src/state/trusted.dart';

import 'fake_backend.dart';

/// The app's texts, for what tests compare by hand.
final en = lookupAppLocalizations(const Locale('en'));
final ms = lookupAppLocalizations(const Locale('ms'));
final zh = lookupAppLocalizations(const Locale('zh'));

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

/// The Wi-Fi this device is on.
const wifi = NetworkInterfaceInfo(
  name: 'Wi-Fi',
  ip: '192.168.1.20',
  prefixLen: 24,
  virtualAdapter: false,
);

TransferFile file(
  String id,
  String name,
  int size, {
  String? folder,
  FileRisk? risk,
}) => TransferFile(
  id: id,
  name: name,
  folder: folder,
  size: BigInt.from(size),
  risk: risk,
);

/// Runs the whole app against a [FakeBackend].
Future<FakeBackend> pumpApp(
  WidgetTester tester, {
  List<String>? pick = const ['/tmp/photo.jpg'],
  AppSettings settings = testSettings,
  JsonStore? settingsStore,
  JsonStore? historyStore,
  List<HistoryEntry> history = const [],
  FolderPicker? folderPicker,
  List<TrustedDevice> trusted = const [],
  JsonStore? trustedStore,
  List<DeviceGroup> groups = const [],
  JsonStore? groupStore,
  ReceivePinStore? pinStore,
  StartupNotice? notice,
  DateTime Function()? clock,
  FileHandoff? handoff,
  DesktopShell? shell,
  bool canScan = false,
  Duration? autoScanDelay,
  List<Override> overrides = const [],
}) async {
  final backend = FakeBackend(fingerprint: myFingerprint)
    ..receiving = settings.receiving;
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
        initialTrustedProvider.overrideWithValue(trusted),
        trustedStoreProvider.overrideWithValue(
          trustedStore ?? MemoryJsonStore(),
        ),
        initialGroupsProvider.overrideWithValue(groups),
        groupStoreProvider.overrideWithValue(groupStore ?? MemoryJsonStore()),
        pinStoreProvider.overrideWithValue(
          pinStore ?? ReceivePinStore(MemorySecretStore()),
        ),
        initialNoticeProvider.overrideWithValue(notice),
        if (clock != null) clockProvider.overrideWithValue(clock),
        historyStoreProvider.overrideWithValue(
          historyStore ?? MemoryJsonStore(),
        ),
        cryptoSummaryProvider.overrideWithValue('w2g-pq1: test'),
        autoScanDelayProvider.overrideWithValue(autoScanDelay),
        canScanProvider.overrideWithValue(canScan),
        pathPickerProvider.overrideWithValue((_) async => pick),
        fileHandoffProvider.overrideWithValue(handoff),
        desktopShellProvider.overrideWithValue(shell),
        if (folderPicker != null)
          folderPickerProvider.overrideWithValue(folderPicker),
        ...overrides,
      ],
      child: const Way2GoApp(),
    ),
  );
  return backend;
}

/// Scrolls the page until `finder` is on screen, then taps it.
Future<void> tapVisible(WidgetTester tester, Finder finder) async {
  await tester.scrollUntilVisible(
    finder,
    200,
    scrollable: find.byType(Scrollable).first,
  );
  // Only its edge may show so far.
  await tester.ensureVisible(finder);
  await tester.pump();
  await tester.tap(finder);
}

/// Lets stream events arrive, widgets rebuild and route transitions finish. Not
/// `pumpAndSettle`, because the send screen's progress bar never settles.
Future<void> settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 500));
  await tester.pump(const Duration(milliseconds: 500));
}
