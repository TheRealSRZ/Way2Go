import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../rust/api/types.dart';
import 'providers.dart';

/// The list of devices this one can send to.
class NearbyState {
  const NearbyState({
    this.discovered = const {},
    this.added = const {},
    this.incompatible = const {},
    this.scanning = false,
    this.scannedOnce = false,
  });

  /// Devices heard through discovery, by fingerprint. They leave when they go quiet.
  final Map<String, NearbyDevice> discovered;

  /// Devices found by a subnet scan, a typed address or a QR code, by fingerprint. They stay
  /// until the next scan, because networks that drop multicast never refresh them.
  final Map<String, NearbyDevice> added;

  /// Names of devices that need a different Way2Go version, by IP.
  final Map<String, String> incompatible;

  /// A subnet scan is running.
  final bool scanning;

  /// At least one subnet scan has finished.
  final bool scannedOnce;

  /// Every device, discovery first, sorted by name.
  List<NearbyDevice> get devices {
    final all = {...added, ...discovered};
    return all.values.toList()
      ..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
  }

  NearbyState copyWith({
    Map<String, NearbyDevice>? discovered,
    Map<String, NearbyDevice>? added,
    Map<String, String>? incompatible,
    bool? scanning,
    bool? scannedOnce,
  }) => NearbyState(
    discovered: discovered ?? this.discovered,
    added: added ?? this.added,
    incompatible: incompatible ?? this.incompatible,
    scanning: scanning ?? this.scanning,
    scannedOnce: scannedOnce ?? this.scannedOnce,
  );
}

/// Keeps [NearbyState] up to date from discovery events, and runs scans and lookups.
class NearbyNotifier extends Notifier<NearbyState> {
  @override
  NearbyState build() {
    final backend = ref.watch(backendProvider);
    final sub = backend.events.listen(_onEvent);
    ref.onDispose(sub.cancel);

    final delay = ref.watch(autoScanDelayProvider);
    if (delay != null) {
      // Networks with client isolation drop multicast: scan if nobody has answered by now.
      final timer = Timer(delay, () {
        if (state.devices.isEmpty && !state.scanning) {
          unawaited(scan());
        }
      });
      ref.onDispose(timer.cancel);
    }
    return NearbyState(
      discovered: {for (final d in backend.nearby()) d.fingerprint: d},
    );
  }

  void _onEvent(NodeEvent event) {
    switch (event) {
      case NodeEvent_DeviceFound(:final device):
        state = state.copyWith(
          discovered: {...state.discovered, device.fingerprint: device},
        );
      case NodeEvent_DeviceLost(:final fingerprint):
        state = state.copyWith(
          discovered: {...state.discovered}..remove(fingerprint),
        );
      case NodeEvent_DeviceIncompatible(:final ip, :final name):
        state = state.copyWith(incompatible: {...state.incompatible, ip: name});
      default:
        break;
    }
  }

  /// Announces this device and scans the local /24 networks. Returns how many devices the
  /// scan found.
  Future<int> scan() async {
    if (state.scanning) {
      return 0;
    }
    final backend = ref.read(backendProvider);
    backend.refresh();
    state = state.copyWith(scanning: true);
    try {
      final found = await backend.scan();
      state = state.copyWith(
        added: {
          // Keep devices added by hand; replace earlier scan results.
          for (final d in state.added.values)
            if (_manual.contains(d.fingerprint)) d.fingerprint: d,
          for (final d in found) d.fingerprint: d,
        },
      );
      return found.length;
    } finally {
      state = state.copyWith(scanning: false, scannedOnce: true);
    }
  }

  final Set<String> _manual = {};

  /// Finds the device at a typed address or `way2go://` link and adds it to the list.
  /// Throws if no Way2Go device answers there.
  Future<NearbyDevice> lookup(String address) async {
    final device = await ref.read(backendProvider).lookup(address);
    add(device);
    return device;
  }

  /// Adds a device found some other way, such as a scanned QR code.
  void add(NearbyDevice device) {
    _manual.add(device.fingerprint);
    state = state.copyWith(added: {...state.added, device.fingerprint: device});
  }
}

final nearbyProvider = NotifierProvider<NearbyNotifier, NearbyState>(
  NearbyNotifier.new,
);
