import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'rust/api/network.dart' as rn;
import 'rust/api/network.dart' show WindowsFirewall, WindowsSettingsPage;
import 'rust/api/types.dart';
import 'state/nearby.dart';
import 'state/outgoing.dart';

/// What the network hints know about this device's networks.
///
/// Built from the Rust `networkDiagnostics()` call (see [networkStatusReaderProvider]); tests
/// build it by hand, so nothing here needs the native library.
@immutable
class NetworkStatus {
  const NetworkStatus({required this.realInterfaces, this.windowsFirewall});

  /// Wi-Fi, Ethernet, hotspot and USB tethering interfaces, without virtual machine adapters.
  final int realInterfaces;

  /// Whether Windows Firewall lets other devices send to this PC, and otherwise what fixes it.
  /// Null when unknown or not on Windows.
  final WindowsFirewall? windowsFirewall;

  @override
  bool operator ==(Object other) =>
      other is NetworkStatus &&
      other.realInterfaces == realInterfaces &&
      other.windowsFirewall == windowsFirewall;

  @override
  int get hashCode => Object.hash(realInterfaces, windowsFirewall);
}

/// Reads the current [NetworkStatus], or null when nothing is known.
typedef NetworkStatusReader = Future<NetworkStatus?> Function();

/// How the hints read the network. The default knows nothing, so widget tests never touch the
/// native library; the app overrides it with [readRustNetworkStatus] and tests with a fake.
final networkStatusReaderProvider = Provider<NetworkStatusReader>(
  (ref) =>
      () async => null,
);

/// Opens a page of Windows Settings; returns whether that worked.
typedef WindowsSettingsOpener = Future<bool> Function(WindowsSettingsPage page);

/// How a hint's button opens Windows Settings. The app overrides it with
/// [openRustWindowsSettings]; the default does nothing, so tests never touch the native library.
final windowsSettingsOpenerProvider = Provider<WindowsSettingsOpener>(
  (ref) =>
      (_) async => false,
);

/// How long the device list may stay empty before the client isolation hint shows. Null
/// turns that hint off.
final isolationHintDelayProvider = Provider<Duration?>(
  (ref) => const Duration(seconds: 20),
);

/// How often the network is read again while the home screen is open, so a firewall that now
/// allows Way2Go (or a Wi-Fi that came back) clears its hint without a restart.
const networkRecheckInterval = Duration(seconds: 15);

/// A problem the home screen explains.
enum NetworkHint {
  /// The network is Public and the firewall allows Way2Go on Private networks only.
  windowsPublic,

  /// The firewall does not allow Way2Go on Public networks, such as this one.
  firewallPublic,

  /// The firewall does not allow Way2Go on Private networks, such as this one.
  firewallPrivate,

  /// The firewall does not allow Way2Go on this workplace network.
  firewallDomain,

  /// The firewall blocks every incoming connection, even for allowed apps.
  firewallBlocksEverything,

  /// The device is on no Wi-Fi, Ethernet or hotspot.
  noNetwork,

  /// A send to a device on the list could not even connect.
  couldNotConnect,

  /// Nobody has been found for a while.
  clientIsolation,
}

/// The hint texts. Hedged with "may" where Way2Go cannot know for sure.
String networkHintText(NetworkHint hint) => switch (hint) {
  NetworkHint.windowsPublic =>
    "Windows treats this network as Public, so other devices can't send to "
        'this PC. If it is your own Wi-Fi or hotspot, set it to Private:',
  NetworkHint.firewallPublic ||
  NetworkHint.firewallPrivate ||
  NetworkHint.firewallDomain =>
    "Windows Firewall is blocking Way2Go, so other devices can't send to this "
        'PC. To allow it:',
  NetworkHint.firewallBlocksEverything =>
    'Windows Firewall is set to block all incoming connections, so other '
        "devices can't send to this PC. To change that:",
  NetworkHint.noNetwork =>
    "This device isn't connected to Wi-Fi or a hotspot. Join the same Wi-Fi "
        'as the other device, or turn on a hotspot on one of them.',
  NetworkHint.couldNotConnect =>
    "Couldn't connect to that device. Your network may block devices from "
        'reaching each other (client isolation). Try a phone hotspot, or pair '
        'with the QR code. If the other device is a Windows PC, open Way2Go '
        'there: its home screen says if Windows Firewall is blocking it.',
  NetworkHint.clientIsolation =>
    'Your network may block devices from reaching each other (client '
        'isolation). Try a phone hotspot, or pair with the QR code.',
};

/// What to do about a hint, step by step. Empty when its text already says it all.
///
/// Menu and button names are the ones Windows 11 shows.
List<String> networkHintSteps(NetworkHint hint) {
  List<String> allowApp(String network) => [
    'In Windows Security, open Firewall & network protection, then Allow an '
        'app through firewall.',
    'Choose Change settings, then tick Way2Go and its $network box. If Way2Go '
        "isn't listed, choose Allow another app and pick way2go.exe.",
    'Come back here. This message goes away once Way2Go is allowed. If you '
        'move way2go.exe to another folder later, allow it again.',
  ];
  return switch (hint) {
    NetworkHint.windowsPublic => const [
      'In Network & internet, open the properties of the network you are on.',
      'Under Network profile type, choose Private network.',
    ],
    NetworkHint.firewallPublic => allowApp('Public'),
    NetworkHint.firewallPrivate => allowApp('Private'),
    NetworkHint.firewallDomain => allowApp('Domain'),
    NetworkHint.firewallBlocksEverything => const [
      'In Windows Security, open Firewall & network protection, then the '
          'network marked as active.',
      'Under Incoming connections, untick the box that blocks all incoming '
          'connections.',
    ],
    NetworkHint.noNetwork ||
    NetworkHint.couldNotConnect ||
    NetworkHint.clientIsolation => const [],
  };
}

/// The Windows Settings page where a hint's steps start, if it has one.
WindowsSettingsPage? networkHintSettings(NetworkHint hint) => switch (hint) {
  NetworkHint.windowsPublic => WindowsSettingsPage.network,
  NetworkHint.firewallPublic ||
  NetworkHint.firewallPrivate ||
  NetworkHint.firewallDomain ||
  NetworkHint.firewallBlocksEverything => WindowsSettingsPage.windowsSecurity,
  NetworkHint.noNetwork ||
  NetworkHint.couldNotConnect ||
  NetworkHint.clientIsolation => null,
};

/// Which hints to show, most important first.
///
/// The heuristics are deliberately cheap: client isolation cannot be detected for sure from
/// one side, so it is only suggested when discovery has stayed empty for a while, or when a
/// device that was heard on the network could not be connected to.
List<NetworkHint> chooseNetworkHints({
  NetworkStatus? status,
  required bool quietTooLong,
  required bool sendCouldNotConnect,
}) {
  final noNetwork = status != null && status.realInterfaces == 0;
  return [
    // With no network, the firewall is not what is in the way.
    if (!noNetwork) ?_firewallHint(status?.windowsFirewall),
    if (noNetwork) NetworkHint.noNetwork,
    // With no network at all, isolation is not the problem.
    if (!noNetwork && sendCouldNotConnect) NetworkHint.couldNotConnect,
    if (!noNetwork && !sendCouldNotConnect && quietTooLong)
      NetworkHint.clientIsolation,
  ];
}

NetworkHint? _firewallHint(WindowsFirewall? firewall) => switch (firewall) {
  null || WindowsFirewall.allows => null,
  WindowsFirewall.publicNetwork => NetworkHint.windowsPublic,
  WindowsFirewall.blocksOnPublic => NetworkHint.firewallPublic,
  WindowsFirewall.blocksOnPrivate => NetworkHint.firewallPrivate,
  WindowsFirewall.blocksOnDomain => NetworkHint.firewallDomain,
  WindowsFirewall.blocksEverything => NetworkHint.firewallBlocksEverything,
};

/// Whether `transfer` failed before the secure channel came up because the device could not
/// be reached: the signature of client isolation (or of a firewall on the receiver).
bool sendCouldNotConnect(OutgoingTransfer transfer) =>
    transfer.status == SendStatus.failed &&
    transfer.failure == SendFailure.unreachable &&
    transfer.verificationCode == null;

/// The network hints for the home screen. Shows nothing while all is well.
class NetworkHints extends ConsumerStatefulWidget {
  const NetworkHints({super.key});

  @override
  ConsumerState<NetworkHints> createState() => _NetworkHintsState();
}

class _NetworkHintsState extends ConsumerState<NetworkHints> {
  NetworkStatus? _status;
  bool _quietTooLong = false;
  Timer? _quietTimer;
  Timer? _recheck;
  AppLifecycleListener? _lifecycle;

  /// Hints the user closed. They come back only if the situation changes and returns.
  final Set<NetworkHint> _dismissed = {};

  @override
  void initState() {
    super.initState();
    unawaited(_read());
    _recheck = Timer.periodic(networkRecheckInterval, (_) => _read());
    // Coming back from Windows Settings (or Android's hotspot settings): look again.
    _lifecycle = AppLifecycleListener(onResume: _read);
    ref.listenManual(
      nearbyProvider.select((s) => s.devices.isEmpty),
      (_, empty) => _onListEmpty(empty),
      fireImmediately: true,
    );
  }

  @override
  void dispose() {
    _quietTimer?.cancel();
    _recheck?.cancel();
    _lifecycle?.dispose();
    super.dispose();
  }

  Future<void> _read() async {
    NetworkStatus? status;
    try {
      status = await ref.read(networkStatusReaderProvider)();
    } on Object {
      // A diagnostic must never break the home screen; show no network hints instead.
      status = null;
    }
    if (mounted && status != _status) setState(() => _status = status);
  }

  void _onListEmpty(bool empty) {
    _quietTimer?.cancel();
    _quietTimer = null;
    if (!empty) {
      if (_quietTooLong) setState(() => _quietTooLong = false);
      _dismissed.remove(NetworkHint.clientIsolation);
      return;
    }
    final delay = ref.read(isolationHintDelayProvider);
    if (delay == null) return;
    _quietTimer = Timer(delay, () {
      if (mounted) setState(() => _quietTooLong = true);
    });
  }

  @override
  Widget build(BuildContext context) {
    final failedToConnect = ref.watch(
      sendQueueProvider.select((queue) => queue.any(sendCouldNotConnect)),
    );
    if (!failedToConnect) _dismissed.remove(NetworkHint.couldNotConnect);
    final hints = chooseNetworkHints(
      status: _status,
      quietTooLong: _quietTooLong,
      sendCouldNotConnect: failedToConnect,
    ).where((h) => !_dismissed.contains(h)).toList();
    if (hints.isEmpty) return const SizedBox.shrink();
    return Column(
      children: [
        for (final hint in hints)
          NetworkHintCard(
            hint: hint,
            // Firewall hints stay until the problem is fixed: receiving really is broken.
            onDismiss: networkHintSettings(hint) != null
                ? null
                : () => setState(() => _dismissed.add(hint)),
          ),
      ],
    );
  }
}

/// One hint, as a card.
class NetworkHintCard extends ConsumerWidget {
  const NetworkHintCard({super.key, required this.hint, this.onDismiss});

  final NetworkHint hint;

  /// Hides the hint; null for hints that stay until the problem is fixed.
  final VoidCallback? onDismiss;

  Future<void> _openSettings(
    BuildContext context,
    WidgetRef ref,
    WindowsSettingsPage page,
  ) async {
    final messenger = ScaffoldMessenger.of(context);
    var opened = false;
    try {
      opened = await ref.read(windowsSettingsOpenerProvider)(page);
    } on Object {
      // Treated like Windows declining to open it, below.
    }
    if (opened) return;
    final name = page == WindowsSettingsPage.network
        ? 'Settings'
        : 'Windows Security';
    messenger.showSnackBar(
      SnackBar(
        content: Text('Could not open $name. Open it from the Start menu.'),
      ),
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final steps = networkHintSteps(hint);
    final settings = networkHintSettings(hint);
    final icon = switch (hint) {
      NetworkHint.windowsPublic ||
      NetworkHint.firewallPublic ||
      NetworkHint.firewallPrivate ||
      NetworkHint.firewallDomain ||
      NetworkHint.firewallBlocksEverything => Icons.shield_outlined,
      NetworkHint.noNetwork => Icons.wifi_off,
      NetworkHint.couldNotConnect ||
      NetworkHint.clientIsolation => Icons.wifi_tethering_error,
    };
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Card.outlined(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 4, 12),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(icon, color: theme.colorScheme.primary),
              const SizedBox(width: 12),
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.only(top: 2, right: 12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        networkHintText(hint),
                        style: theme.textTheme.bodyMedium,
                      ),
                      for (final (i, step) in steps.indexed)
                        Padding(
                          padding: const EdgeInsets.only(top: 8),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              SizedBox(
                                width: 24,
                                child: Text(
                                  '${i + 1}.',
                                  style: theme.textTheme.bodyMedium,
                                ),
                              ),
                              Expanded(
                                child: Text(
                                  step,
                                  style: theme.textTheme.bodyMedium,
                                ),
                              ),
                            ],
                          ),
                        ),
                      if (settings != null)
                        Padding(
                          padding: const EdgeInsets.only(top: 12, bottom: 4),
                          child: FilledButton.tonalIcon(
                            icon: const Icon(Icons.open_in_new),
                            label: Text(
                              settings == WindowsSettingsPage.network
                                  ? 'Open network settings'
                                  : 'Open Windows Security',
                            ),
                            onPressed: () =>
                                _openSettings(context, ref, settings),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
              if (onDismiss != null)
                IconButton(
                  tooltip: 'Hide this tip',
                  icon: const Icon(Icons.close),
                  onPressed: onDismiss,
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Reads the network through the Rust core's `networkDiagnostics()`. Errors read as "unknown",
/// so a failed check never shows a false alarm.
Future<NetworkStatus?> readRustNetworkStatus() async {
  try {
    final d = await rn.networkDiagnostics();
    return NetworkStatus(
      realInterfaces: d.interfaces.where((i) => !i.virtualAdapter).length,
      windowsFirewall: d.windowsFirewall,
    );
  } on Object {
    return null;
  }
}

/// Opens a page of Windows Settings through the Rust bridge. The page is one of a fixed few;
/// Way2Go never opens an address that came from outside the app.
Future<bool> openRustWindowsSettings(WindowsSettingsPage page) =>
    rn.openWindowsSettings(page: page);
