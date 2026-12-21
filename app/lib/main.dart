import 'dart:async';
import 'dart:io';
import 'dart:ui' show PlatformDispatcher;

import 'package:flutter/foundation.dart'
    show LicenseEntryWithLineBreaks, LicenseRegistry;
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';

import 'src/android/background_transfers.dart';
import 'src/backend.dart';
import 'src/brand.dart';
import 'src/identity_store.dart';
import 'src/json_store.dart';
import 'src/platform.dart';
import 'src/rust/api/device.dart' as rust;
import 'src/rust/api/node.dart';
import 'src/rust/api/types.dart';
import 'src/rust/frb_generated.dart';
import 'src/screens/home_screen.dart';
import 'src/screens/receive_screen.dart';
import 'src/state/history.dart';
import 'src/state/incoming.dart';
import 'src/state/providers.dart';
import 'src/state/settings.dart';

/// Discovery and transfer port, the same for UDP and TCP.
const way2goPort = 52020;

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  LicenseRegistry.addLicense(() async* {
    yield LicenseEntryWithLineBreaks(const [
      'Montserrat',
    ], await rootBundle.loadString('assets/fonts/OFL.txt'));
  });
  try {
    await RustLib.init();
    final identity = await IdentityStore().loadOrCreate();
    final support = await getApplicationSupportDirectory();
    final settingsStore = FileJsonStore(
      File('${support.path}${Platform.pathSeparator}settings.json'),
    );
    final historyStore = FileJsonStore(
      File('${support.path}${Platform.pathSeparator}history.json'),
    );
    final settings = await _loadSettings(settingsStore);
    final history = await loadHistory(historyStore);
    final node = await Way2GoNode.start(
      config: NodeConfig(
        secret: identity.secret,
        deviceName: settings.deviceName,
        deviceKind: _deviceKind(),
        saveDir: settings.saveDir,
        port: way2goPort,
        pin: settings.pin.isEmpty ? null : settings.pin,
      ),
    );
    await const AndroidPlatform().acquireMulticastLock();
    runApp(
      ProviderScope(
        overrides: [
          backendProvider.overrideWithValue(RustBackend(node)),
          thisDeviceProvider.overrideWithValue(
            DeviceInfo(
              name: settings.deviceName,
              fingerprint: identity.fingerprint,
            ),
          ),
          settingsStoreProvider.overrideWithValue(settingsStore),
          initialSettingsProvider.overrideWithValue(settings),
          historyStoreProvider.overrideWithValue(historyStore),
          initialHistoryProvider.overrideWithValue(history),
          cryptoSummaryProvider.overrideWithValue(rust.cryptoSuiteSummary()),
        ],
        child: const Way2GoApp(),
      ),
    );
  } on Object catch (e) {
    runApp(StartupErrorApp(error: '$e'));
  }
}

/// Saved settings, with defaults for anything not set yet. Falls back to the default save
/// folder if the saved one can no longer be written to (for example a removed USB drive).
Future<AppSettings> _loadSettings(JsonStore store) async {
  final defaultDir = await defaultSaveDir();
  final defaults = AppSettings(
    deviceName: await defaultDeviceName(),
    saveDir: defaultDir,
  );
  final saved = AppSettings.fromJson(await store.read(), defaults);
  if (saved.saveDir != defaultDir &&
      !await isWritableDir(Directory(saved.saveDir))) {
    return saved.copyWith(saveDir: defaultDir);
  }
  return saved;
}

DeviceKind _deviceKind() {
  if (!Platform.isAndroid) return DeviceKind.desktop;
  final view = PlatformDispatcher.instance.implicitView;
  if (view == null) return DeviceKind.phone;
  final size = view.physicalSize / view.devicePixelRatio;
  return size.shortestSide >= 600 ? DeviceKind.tablet : DeviceKind.phone;
}

/// Root widget. Reads everything from providers, so tests can run it with a fake backend.
class Way2GoApp extends ConsumerWidget {
  const Way2GoApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) => MaterialApp(
    title: 'Way2Go',
    theme: way2goTheme(Brightness.light),
    darkTheme: way2goTheme(Brightness.dark),
    themeMode: ref.watch(settingsProvider.select((s) => s.themeMode)),
    home: const _Lifecycle(
      child: IncomingWatcher(child: BackgroundTransfers(child: HomeScreen())),
    ),
  );
}

/// Holds the Android multicast lock only while the app is in the foreground, and announces
/// this device again when it comes back.
class _Lifecycle extends ConsumerStatefulWidget {
  const _Lifecycle({required this.child});

  final Widget child;

  @override
  ConsumerState<_Lifecycle> createState() => _LifecycleState();
}

class _LifecycleState extends ConsumerState<_Lifecycle> {
  late final AppLifecycleListener _listener;

  @override
  void initState() {
    super.initState();
    _listener = AppLifecycleListener(
      onResume: () {
        unawaited(const AndroidPlatform().acquireMulticastLock());
        ref.read(backendProvider).refresh();
      },
      onPause: () => unawaited(const AndroidPlatform().releaseMulticastLock()),
    );
  }

  @override
  void dispose() {
    _listener.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

/// Opens the accept prompt whenever an offer arrives, whatever screen is showing.
class IncomingWatcher extends ConsumerWidget {
  const IncomingWatcher({required this.child, super.key});

  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Starts the history, which records every transfer as it ends.
    ref.listen(historyProvider, (_, _) {});
    ref.listen<IncomingTransfer?>(incomingProvider, (previous, next) {
      if (next != null &&
          next.status == IncomingStatus.asking &&
          previous?.session != next.session) {
        Navigator.of(
          context,
        ).push(MaterialPageRoute<void>(builder: (_) => const ReceiveScreen()));
      }
    });
    return child;
  }
}

/// Shown when the app cannot start, for example when the network port cannot be opened.
class StartupErrorApp extends StatelessWidget {
  const StartupErrorApp({required this.error, super.key});

  final String error;

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'Way2Go',
    theme: way2goTheme(Brightness.light),
    darkTheme: way2goTheme(Brightness.dark),
    home: Scaffold(
      appBar: AppBar(title: const Text('Way2Go')),
      body: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Way2Go could not start. Close other copies of Way2Go and open it '
              'again. If this keeps happening, report the details below.',
            ),
            const SizedBox(height: 16),
            SelectableText(error),
          ],
        ),
      ),
    ),
  );
}
