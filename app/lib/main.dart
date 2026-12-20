import 'dart:async';
import 'dart:io';
import 'dart:ui' show PlatformDispatcher;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'src/backend.dart';
import 'src/identity_store.dart';
import 'src/platform.dart';
import 'src/rust/api/device.dart' as rust;
import 'src/rust/api/node.dart';
import 'src/rust/api/types.dart';
import 'src/rust/frb_generated.dart';
import 'src/screens/home_screen.dart';
import 'src/screens/receive_screen.dart';
import 'src/state/incoming.dart';
import 'src/state/providers.dart';

/// Discovery and transfer port, the same for UDP and TCP.
const way2goPort = 52020;

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  try {
    await RustLib.init();
    final identity = await IdentityStore().loadOrCreate();
    final name = await defaultDeviceName();
    final saveDir = await defaultSaveDir();
    final node = await Way2GoNode.start(
      config: NodeConfig(
        secret: identity.secret,
        deviceName: name,
        deviceKind: _deviceKind(),
        saveDir: saveDir,
        port: way2goPort,
      ),
    );
    await const AndroidPlatform().acquireMulticastLock();
    runApp(
      ProviderScope(
        overrides: [
          backendProvider.overrideWithValue(RustBackend(node)),
          thisDeviceProvider.overrideWithValue(
            DeviceInfo(name: name, fingerprint: identity.fingerprint),
          ),
          saveDirProvider.overrideWithValue(saveDir),
          cryptoSummaryProvider.overrideWithValue(rust.cryptoSuiteSummary()),
        ],
        child: const Way2GoApp(),
      ),
    );
  } on Object catch (e) {
    runApp(StartupErrorApp(error: '$e'));
  }
}

DeviceKind _deviceKind() {
  if (!Platform.isAndroid) return DeviceKind.desktop;
  final view = PlatformDispatcher.instance.implicitView;
  if (view == null) return DeviceKind.phone;
  final size = view.physicalSize / view.devicePixelRatio;
  return size.shortestSide >= 600 ? DeviceKind.tablet : DeviceKind.phone;
}

ThemeData _theme(Brightness brightness) => ThemeData(
  colorScheme: ColorScheme.fromSeed(
    seedColor: const Color(0xFF1F6FEB),
    brightness: brightness,
  ),
);

/// Root widget. Reads everything from providers, so tests can run it with a fake backend.
class Way2GoApp extends StatelessWidget {
  const Way2GoApp({super.key});

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'Way2Go',
    theme: _theme(Brightness.light),
    darkTheme: _theme(Brightness.dark),
    home: const _Lifecycle(child: IncomingWatcher(child: HomeScreen())),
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
    theme: _theme(Brightness.light),
    darkTheme: _theme(Brightness.dark),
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
