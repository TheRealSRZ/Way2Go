import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'rust/api/network.dart' as rn;
import 'rust/api/types.dart';
import 'state/nearby.dart';
import 'state/outgoing.dart';

/// What the network hints know about this device's networks.
///
/// Built from the Rust `networkDiagnostics()` call (see [networkStatusReaderProvider]); tests
/// build it by hand, so nothing here needs the native library.
@immutable
class NetworkStatus {
  const NetworkStatus({
    required this.realInterfaces,
    this.windowsPublicNetwork,
  });

  /// Wi-Fi, Ethernet, hotspot and USB tethering interfaces, without virtual machine adapters.
  final int realInterfaces;

  /// True when Windows treats the PC's network as Public, false when Private, null when
  /// unknown or not on Windows.
  final bool? windowsPublicNetwork;

  @override
  bool operator ==(Object other) =>
      other is NetworkStatus &&
      other.realInterfaces == realInterfaces &&
      other.windowsPublicNetwork == windowsPublicNetwork;

  @override
  int get hashCode => Object.hash(realInterfaces, windowsPublicNetwork);
}

/// Reads the current [NetworkStatus], or null when nothing is known.
typedef NetworkStatusReader = Future<NetworkStatus?> Function();

/// How the hints read the network. The default knows nothing, so widget tests never touch the
/// native library; the app overrides it with [readRustNetworkStatus] and tests with a fake.
final networkStatusReaderProvider = Provider<NetworkStatusReader>(
  (ref) =>
      () async => null,
);

/// How long the device list may stay empty before the client isolation hint shows. Null
/// turns that hint off.
final isolationHintDelayProvider = Provider<Duration?>(
  (ref) => const Duration(seconds: 20),
);

/// How often the network is read again while the home screen is open, so a network switched
/// to Private (or a Wi-Fi that came back) clears its hint without a restart.
const networkRecheckInterval = Duration(seconds: 15);

/// A problem the home screen explains.
enum NetworkHint {
  /// Windows treats the network as Public; the firewall blocks incoming transfers.
  windowsPublic,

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
        'this PC. Set it to Private in Settings > Network & internet.',
  NetworkHint.noNetwork =>
    "This device isn't connected to Wi-Fi or a hotspot. Join the same Wi-Fi "
        'as the other device, or turn on a hotspot on one of them.',
  NetworkHint.couldNotConnect =>
    "Couldn't connect to that device. Your network may block devices from "
        'reaching each other (client isolation). Try a phone hotspot, or pair '
        'with the QR code. If the other device is a Windows PC, check that its '
        'network is set to Private.',
  NetworkHint.clientIsolation =>
    'Your network may block devices from reaching each other (client '
        'isolation). Try a phone hotspot, or pair with the QR code.',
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
    if (status?.windowsPublicNetwork ?? false) NetworkHint.windowsPublic,
    if (noNetwork) NetworkHint.noNetwork,
    // With no network at all, isolation is not the problem.
    if (!noNetwork && sendCouldNotConnect) NetworkHint.couldNotConnect,
    if (!noNetwork && !sendCouldNotConnect && quietTooLong)
      NetworkHint.clientIsolation,
  ];
}

/// Whether `transfer` failed before the secure channel came up because the device could not
/// be reached: the signature of client isolation (or of a firewall on the receiver).
bool sendCouldNotConnect(OutgoingTransfer? transfer) =>
    transfer != null &&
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
    final failedToConnect = sendCouldNotConnect(ref.watch(outgoingProvider));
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
            onDismiss: hint == NetworkHint.windowsPublic
                ? null
                : () => setState(() => _dismissed.add(hint)),
          ),
      ],
    );
  }
}

/// One hint, as a card.
class NetworkHintCard extends StatelessWidget {
  const NetworkHintCard({super.key, required this.hint, this.onDismiss});

  final NetworkHint hint;

  /// Hides the hint; null for hints that stay until the problem is fixed.
  final VoidCallback? onDismiss;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final icon = switch (hint) {
      NetworkHint.windowsPublic => Icons.shield_outlined,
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
                  child: Text(
                    networkHintText(hint),
                    style: theme.textTheme.bodyMedium,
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
      windowsPublicNetwork: d.windowsPublicNetwork,
    );
  } on Object {
    return null;
  }
}
