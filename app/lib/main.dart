import 'dart:async';
import 'dart:io';
import 'dart:ui' show PlatformDispatcher;

import 'package:flutter/foundation.dart'
    show LicenseEntryWithLineBreaks, LicenseRegistry;
import 'package:flutter/services.dart' show Uint8List, rootBundle;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart'
    show ExternalLibrary;
import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';

import 'src/android/app_language.dart';
import 'src/android/background_transfers.dart';
import 'src/backend.dart';
import 'src/brand.dart';
import 'src/desktop/desktop_window.dart';
import 'src/identity_store.dart';
import 'src/json_store.dart';
import 'src/l10n.dart';
import 'src/network_help.dart';
import 'src/screens/identity_problem_screen.dart';
import 'src/secure_store.dart';
import 'src/picked_copies.dart';
import 'src/platform.dart';
import 'src/rust/api/app.dart' as rust_app;
import 'src/rust/api/device.dart' as rust;
import 'src/rust/api/node.dart';
import 'src/rust/api/types.dart';
import 'src/rust/frb_generated.dart';
import 'src/screens/guide_screen.dart';
import 'src/screens/home_screen.dart';
import 'src/screens/receive_screen.dart';
import 'src/state/device_groups.dart';
import 'src/state/hiding.dart';
import 'src/state/history.dart';
import 'src/state/incoming.dart';
import 'src/state/language.dart';
import 'src/state/providers.dart';
import 'src/state/received_texts.dart';
import 'src/state/settings.dart';
import 'src/state/trusted.dart';
import 'src/state/updates.dart';
import 'src/update_check.dart';
import 'src/widgets/handoff.dart';
import 'src/widgets/updates.dart';

/// Discovery and transfer port, the same for UDP and TCP.
const way2goPort = 52020;

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  LicenseRegistry.addLicense(() async* {
    yield LicenseEntryWithLineBreaks(const [
      'Montserrat',
    ], await rootBundle.loadString('assets/fonts/OFL.txt'));
    if (Platform.isAndroid) {
      yield LicenseEntryWithLineBreaks(const [
        'CameraX',
        'ZXing',
      ], await rootBundle.loadString('assets/licenses/Apache-2.0.txt'));
    }
  });
  unawaited(clearPickedCopies());
  await _start();
}

bool _rustReady = false;

/// The Rust core next to `way2go.exe`, by its full path. By default flutter_rust_bridge first looks for
/// `rust\\target\\release\\way2go_bridge.dll` in the folder the app was started from, which could be one
/// with received files. Elsewhere the default is right: null.
ExternalLibrary? _bundledLibrary() {
  if (!Platform.isWindows) return null;
  final folder = File(Platform.resolvedExecutable).parent.path;
  return ExternalLibrary.open('$folder\\way2go_bridge.dll');
}

/// Opens secure storage and the saved files, starts the Rust core and shows the app.
///
/// With `resetIdentity`, which only the user's explicit choice on [IdentityProblemApp] sets,
/// this device's identity is replaced first.
Future<void> _start({bool resetIdentity = false}) async {
  var language = AppLanguage.system;
  try {
    final support = await getApplicationSupportDirectory();
    File file(String name) =>
        File('${support.path}${Platform.pathSeparator}$name');
    final settingsStore = FileJsonStore(file('settings.json'));
    // First, so that whatever goes wrong next is explained in the user's language.
    language = await _loadLanguage(settingsStore);
    if (!_rustReady) {
      await RustLib.init(externalLibrary: _bundledLibrary());
      _rustReady = true;
    }
    final secrets = PlatformSecretStore();
    final identities = IdentityStore(
      secrets: secrets,
      record: FileJsonStore(file('identity.json')),
    );
    final StoredIdentity identity;
    try {
      identity = resetIdentity
          ? await identities.reset()
          : await identities.load();
    } on IdentityUnavailable catch (e) {
      runApp(
        IdentityProblemApp(
          problem: e.problem,
          language: language,
          onRetry: _start,
          onReset: () => _start(resetIdentity: true),
        ),
      );
      return;
    }
    final historyStore = FileJsonStore(file('history.json'));
    final trustedStore = FileJsonStore(file('trusted.json'));
    final groupStore = FileJsonStore(file('groups.json'));
    final pins = ReceivePinStore(secrets);
    // Together rather than one after another, so that the first screen is there sooner.
    final ((settings, notice), history, trusted, groups) = await (
      _loadSettings(
        settingsStore,
        pins,
        newInstall: identity.isNew && !resetIdentity,
        language: language,
      ),
      loadHistory(historyStore),
      loadTrusted(trustedStore),
      loadGroups(groupStore),
    ).wait;
    final node = await Way2GoNode.start(
      config: nodeConfig(
        secret: identity.secret,
        deviceKind: _deviceKind(),
        settings: settings,
        trusted: trusted,
      ),
    );
    // The core has its own copy now.
    identity.secret.fillRange(0, identity.secret.length, 0);
    unawaited(const AndroidPlatform().acquireMulticastLock());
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
          pinStoreProvider.overrideWithValue(pins),
          initialSettingsProvider.overrideWithValue(settings),
          initialNoticeProvider.overrideWithValue(notice),
          trustedStoreProvider.overrideWithValue(trustedStore),
          initialTrustedProvider.overrideWithValue(trusted),
          groupStoreProvider.overrideWithValue(groupStore),
          initialGroupsProvider.overrideWithValue(groups),
          historyStoreProvider.overrideWithValue(historyStore),
          networkStatusReaderProvider.overrideWithValue(readRustNetworkStatus),
          windowsSettingsOpenerProvider.overrideWithValue(
            openRustWindowsSettings,
          ),
          initialHistoryProvider.overrideWithValue(history),
          cryptoSummaryProvider.overrideWithValue(rust.cryptoSuiteSummary()),
          appVersionProvider.overrideWithValue(
            AppVersion.tryParse(rust_app.appVersion()) ??
                const AppVersion(0, 0, 0),
          ),
          updatesStoreProvider.overrideWithValue(
            FileJsonStore(file('updates.json')),
          ),
          updateFetcherProvider.overrideWithValue(fetchLatestRelease),
          changelogOpenerProvider.overrideWithValue(openChangelog),
        ],
        child: const Way2GoApp(),
      ),
    );
  } on Object catch (e) {
    runApp(StartupErrorApp(error: '$e', language: language));
  }
}

/// How the core starts. A hidden device is hidden from its first moment on the network.
NodeConfig nodeConfig({
  required Uint8List secret,
  required DeviceKind deviceKind,
  required AppSettings settings,
  required List<TrustedDevice> trusted,
}) {
  final known = [for (final d in trusted) d.fingerprint];
  return NodeConfig(
    secret: secret,
    deviceName: settings.deviceName,
    deviceKind: deviceKind,
    saveDir: settings.saveDir,
    port: way2goPort,
    pin: settings.pin.isEmpty ? null : settings.pin,
    allowedSenders: settings.onlyTrusted ? known : null,
    receiving: settings.receiving,
    hidden: settings.hidden,
    visibleTo: settings.hidden ? known : null,
  );
}

/// The language setting. Where Android has one for each app, that one counts.
Future<AppLanguage> _loadLanguage(JsonStore settings) async =>
    AppLanguage.byCode(await const AndroidPlatform().language()) ??
    savedLanguage(await settings.read()) ??
    AppLanguage.system;

/// Saved settings, with defaults for anything not set yet. Falls back to the default save
/// folder if the saved one can no longer be written to (for example a removed USB drive).
Future<(AppSettings, StartupNotice?)> _loadSettings(
  JsonStore store,
  ReceivePinStore pins, {
  required bool newInstall,
  required AppLanguage language,
}) async {
  final defaultDir = await defaultSaveDir();
  final l10n = lookupAppLocalizations(
    resolveLocale(language, PlatformDispatcher.instance.locales),
  );
  final defaults = AppSettings(
    deviceName: await defaultDeviceName(fallback: l10n.defaultDeviceName),
    saveDir: defaultDir,
    guideSeen: !newInstall,
  );
  final (read, notice) = await loadSettings(store, pins, defaults);
  final saved = read.copyWith(language: language);
  if (saved.saveDir != defaultDir &&
      !await canSaveIn(Directory(saved.saveDir))) {
    return (saved.copyWith(saveDir: defaultDir), notice);
  }
  return (saved, notice);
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
    locale: ref.watch(localeProvider),
    localeListResolutionCallback: keepLocale,
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    builder: (context, child) =>
        DropOverlay(child: child ?? const SizedBox.shrink()),
    home: const _Lifecycle(
      child: IncomingWatcher(
        child: HandoffWatcher(
          child: AndroidLanguage(
            child: BackgroundTransfers(
              child: DesktopWindow(
                child: UpdateWatcher(
                  child: GuideOnFirstStart(child: HomeScreen()),
                ),
              ),
            ),
          ),
        ),
      ),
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
        // A hidden device announces nothing.
        if (!ref.read(settingsProvider).hidden) {
          ref.read(backendProvider).refresh();
        }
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

/// Opens the accept prompt whenever an offer arrives, whatever screen is showing, shows text once it
/// was accepted, and keeps the core informed about who may make an offer and who sees this device.
class IncomingWatcher extends ConsumerWidget {
  const IncomingWatcher({required this.child, super.key});

  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Starts the history, which records every transfer as it ends.
    ref.listen(historyProvider, (_, _) {});
    // Keeps a hidden device hidden from everyone it should be hidden from.
    ref.listen(hidingProvider, (_, _) {});
    ref.listen(
      allowedSendersProvider,
      (_, next) => ref.read(backendProvider).setAllowedSenders(next),
    );
    ref.listen<IncomingTransfer?>(incomingProvider, (previous, next) {
      if (next != null && next.isPrompt && previous?.session != next.session) {
        ref.read(receiveRouteProvider).show(Navigator.of(context));
      }
    });
    ref.listen(receivedTextsProvider, (previous, next) {
      final text = next.firstOrNull;
      if (text == null || (previous ?? const []).contains(text)) return;
      // Another offer needs an answer first. The text waits on the home screen.
      final incoming = ref.read(incomingProvider);
      if (incoming != null && incoming.isPrompt) return;
      // A transfer that waited behind this offer gets its screen back, below the text.
      final waited = incoming?.paused?.running != null;
      if (waited) ref.read(incomingProvider.notifier).dismiss();
      ref
          .read(receiveRouteProvider)
          .showText(Navigator.of(context), text, keep: waited);
    });
    return child;
  }
}

/// Shown when the app cannot start, for example when the network port cannot be opened.
class StartupErrorApp extends StatelessWidget {
  const StartupErrorApp({
    required this.error,
    this.language = AppLanguage.system,
    super.key,
  });

  final String error;

  /// The saved language setting, if it could be read.
  final AppLanguage language;

  @override
  Widget build(BuildContext context) => EarlyApp(
    language: language,
    home: Scaffold(
      appBar: AppBar(title: const Text('Way2Go')),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Builder(builder: (context) => Text(context.l10n.startupError)),
            const SizedBox(height: 16),
            SelectableText(error),
          ],
        ),
      ),
    ),
  );
}
