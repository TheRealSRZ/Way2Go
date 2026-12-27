import 'dart:async';

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'android/local_network.dart';
import 'l10n.dart';
import 'rust/api/network.dart' as rn;
import 'rust/api/network.dart'
    show NetworkInterfaceInfo, WindowsFirewall, WindowsSettingsPage;
import 'rust/api/types.dart';
import 'state/nearby.dart';
import 'state/outgoing.dart';

/// What the app knows about this device's networks, for the hints and the wide home screen.
///
/// Built from the Rust `networkDiagnostics()` call (see [networkStatusReaderProvider]); tests
/// build it by hand, so nothing here needs the native library.
@immutable
class NetworkStatus {
  const NetworkStatus({required this.interfaces, this.windowsFirewall});

  /// The networks Way2Go uses: real ones first, then virtual machine adapters.
  final List<NetworkInterfaceInfo> interfaces;

  /// How many are Wi-Fi, Ethernet, a hotspot or USB tethering, and not a virtual machine adapter.
  int get realInterfaces => interfaces.where((i) => !i.virtualAdapter).length;

  /// Whether Windows Firewall lets other devices send to this PC, and otherwise what fixes it.
  /// Null when unknown or not on Windows.
  final WindowsFirewall? windowsFirewall;

  @override
  bool operator ==(Object other) =>
      other is NetworkStatus &&
      listEquals(other.interfaces, interfaces) &&
      other.windowsFirewall == windowsFirewall;

  @override
  int get hashCode => Object.hash(Object.hashAll(interfaces), windowsFirewall);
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

/// The networks as they were read last; null until the first answer, or when nothing is known.
///
/// One reading for everything on the home screen that needs it: on Windows each goes through every
/// firewall rule.
class NetworkStatusNotifier extends Notifier<NetworkStatus?> {
  @override
  NetworkStatus? build() {
    final recheck = Timer.periodic(networkRecheckInterval, (_) => _read());
    // Coming back from Windows Settings (or Android's hotspot settings): look again.
    final lifecycle = AppLifecycleListener(onResume: _read);
    ref
      ..onDispose(recheck.cancel)
      ..onDispose(lifecycle.dispose);
    unawaited(_read());
    return null;
  }

  Future<void> _read() async {
    NetworkStatus? status;
    try {
      status = await ref.read(networkStatusReaderProvider)();
    } on Object {
      // A diagnostic must never break the home screen; show no network hints instead.
      status = null;
    }
    if (ref.mounted) state = status;
  }
}

final networkStatusProvider =
    NotifierProvider.autoDispose<NetworkStatusNotifier, NetworkStatus?>(
      NetworkStatusNotifier.new,
    );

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
String networkHintText(AppLocalizations l10n, NetworkHint hint) =>
    switch (hint) {
      NetworkHint.windowsPublic => l10n.hintWindowsPublic,
      NetworkHint.firewallPublic ||
      NetworkHint.firewallPrivate ||
      NetworkHint.firewallDomain => l10n.hintFirewallBlocks,
      NetworkHint.firewallBlocksEverything => l10n.hintFirewallBlocksAll,
      NetworkHint.noNetwork => l10n.hintNoNetwork,
      NetworkHint.couldNotConnect => l10n.hintCouldNotConnect,
      NetworkHint.clientIsolation => l10n.hintClientIsolation,
    };

/// What to do about a hint, step by step. Empty when its text already says it all.
///
/// Menu and button names are the ones Windows 11 shows in English, in every language: Way2Go
/// does not know the words of each Windows language.
List<String> networkHintSteps(AppLocalizations l10n, NetworkHint hint) {
  List<String> allowApp(String network) => [
    l10n.stepOpenAllowApp,
    l10n.stepTickWay2Go(network),
    l10n.stepComeBack,
  ];
  return switch (hint) {
    NetworkHint.windowsPublic => [
      l10n.stepNetworkProperties,
      l10n.stepChoosePrivate,
    ],
    NetworkHint.firewallPublic => allowApp('Public'),
    NetworkHint.firewallPrivate => allowApp('Private'),
    NetworkHint.firewallDomain => allowApp('Domain'),
    NetworkHint.firewallBlocksEverything => [
      l10n.stepOpenActiveNetwork,
      l10n.stepUntickBlockAll,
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
  bool _quietTooLong = false;
  Timer? _quietTimer;

  /// Hints the user closed. They come back only if the situation changes and returns.
  final Set<NetworkHint> _dismissed = {};

  @override
  void initState() {
    super.initState();
    ref.listenManual(
      nearbyProvider.select((s) => s.devices.isEmpty),
      (_, empty) => _onListEmpty(empty),
      fireImmediately: true,
    );
    ref.listenManual(localNetworkProvider.select((a) => a.isBlocked), (
      _,
      blocked,
    ) {
      // Nobody could be found until now: the wait for the first device starts again.
      if (blocked || ref.read(nearbyProvider).devices.isNotEmpty) return;
      _onListEmpty(false);
      _onListEmpty(true);
    });
  }

  @override
  void dispose() {
    _quietTimer?.cancel();
    super.dispose();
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
      status: ref.watch(networkStatusProvider),
      quietTooLong: _quietTooLong,
      sendCouldNotConnect: failedToConnect,
    ).where((h) => !_dismissed.contains(h)).toList();
    // While Android keeps Way2Go off the network, LocalNetworkCard says so: that is the reason, not
    // anything these would guess at.
    final blocked = ref.watch(localNetworkProvider).isBlocked;
    if (hints.isEmpty || blocked) return const SizedBox.shrink();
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
  const NetworkHintCard({
    super.key,
    required this.hint,
    this.text,
    this.onDismiss,
  });

  final NetworkHint hint;

  /// Says something else than [networkHintText] above the steps.
  final String? text;

  /// Hides the hint; null for hints that stay until the problem is fixed.
  final VoidCallback? onDismiss;

  Future<void> _openSettings(
    BuildContext context,
    WidgetRef ref,
    WindowsSettingsPage page,
  ) async {
    final messenger = ScaffoldMessenger.of(context);
    final failed = page == WindowsSettingsPage.network
        ? context.l10n.networkSettingsFailed
        : context.l10n.windowsSecurityFailed;
    var opened = false;
    try {
      opened = await ref.read(windowsSettingsOpenerProvider)(page);
    } on Object {
      // Treated like Windows declining to open it, below.
    }
    if (opened) return;
    messenger.showSnackBar(SnackBar(content: Text(failed)));
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final l10n = context.l10n;
    final steps = networkHintSteps(l10n, hint);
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
                        text ?? networkHintText(l10n, hint),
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
                                  ? l10n.openNetworkSettings
                                  : l10n.openWindowsSecurity,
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
                  tooltip: l10n.hideTip,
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
      interfaces: d.interfaces,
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
