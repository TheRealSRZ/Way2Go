import 'dart:async';
import 'dart:math' show max;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../android/local_network.dart';
import '../rust/api/types.dart';
import 'providers.dart';
import 'settings.dart';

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

/// Thrown when a typed address or scanned code points at this device itself.
class OwnDeviceException implements Exception {
  const OwnDeviceException();

  @override
  String toString() => 'That is this device';
}

/// Keeps [NearbyState] up to date from discovery events, and runs scans and lookups.
///
/// This device never appears in the list, even when it answers on another of its own
/// addresses, so nobody can pick it as a target.
class NearbyNotifier extends Notifier<NearbyState> {
  late String _own;

  bool _isOwn(NearbyDevice d) => d.fingerprint == _own;

  @override
  NearbyState build() {
    final backend = ref.watch(backendProvider);
    _own = backend.fingerprint;
    final sub = backend.events.listen(_onEvent);
    ref.onDispose(sub.cancel);

    _scanLater(ref.watch(autoScanDelayProvider));
    ref
      ..onDispose(() => _autoScan?.cancel())
      ..listen(localNetworkProvider, (previous, next) {
        // Android let nothing through until now, so start over: announce, and scan if that brings
        // nobody.
        if ((previous?.isBlocked ?? false) && !next.isBlocked) {
          ref.read(backendProvider).refresh();
          _scanLater(ref.read(autoScanDelayProvider));
        }
      })
      ..listen(settingsProvider.select((s) => s.hidden), (_, hidden) {
        // What was left undone while this device was hidden.
        if (!hidden) {
          ref.read(backendProvider).refresh();
          _scanLater(ref.read(autoScanDelayProvider));
        }
      });
    return NearbyState(
      discovered: {
        for (final d in backend.nearby())
          if (!_isOwn(d)) d.fingerprint: d,
      },
    );
  }

  Timer? _autoScan;

  /// Networks with client isolation drop multicast: scans if nobody has answered after `delay`.
  void _scanLater(Duration? delay) {
    _autoScan?.cancel();
    if (delay == null) return;
    _autoScan = Timer(delay, () {
      if (state.devices.isEmpty && !state.scanning) unawaited(scan());
    });
  }

  void _onEvent(NodeEvent event) {
    switch (event) {
      case NodeEvent_DeviceFound(:final device) when !_isOwn(device):
        // Devices announce themselves again and again; most of the time nothing changed.
        if (state.discovered[device.fingerprint] == device) return;
        state = state.copyWith(
          discovered: {...state.discovered, device.fingerprint: device},
          // It was updated.
          incompatible: state.incompatible.containsKey(device.ip)
              ? ({...state.incompatible}..remove(device.ip))
              : null,
        );
      case NodeEvent_DeviceLost(:final fingerprint):
        state = state.copyWith(
          discovered: {...state.discovered}..remove(fingerprint),
        );
      case NodeEvent_DeviceIncompatible(:final ip, :final name):
        if (state.incompatible[ip] == name) return;
        // The newest few: anyone on the network can make these up.
        final others = state.incompatible.entries.where((e) => e.key != ip);
        state = state.copyWith(
          incompatible: {
            ...Map.fromEntries(
              others.skip(max(0, others.length - maxIncompatible + 1)),
            ),
            ip: name,
          },
        );
      default:
        break;
    }
  }

  /// Announces this device and scans the local /24 networks. Returns how many devices the
  /// scan found.
  ///
  /// Does nothing while this device is hidden: whoever is asked learns that it is there.
  Future<int> scan() async {
    // Hundreds of connections that Android would drop are only a waste of battery; the home screen
    // says what to do.
    if (state.scanning ||
        ref.read(localNetworkProvider).isBlocked ||
        ref.read(settingsProvider).hidden) {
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
          for (final d in found)
            if (!_isOwn(d)) d.fingerprint: d,
        },
      );
      return found.where((d) => !_isOwn(d)).length;
    } finally {
      state = state.copyWith(scanning: false, scannedOnce: true);
    }
  }

  /// Most devices listed as needing another version.
  static const maxIncompatible = 5;

  final Set<String> _manual = {};

  /// Finds the device at a typed address or `way2go://` link and adds it to the list.
  /// Throws [OwnDeviceException] if that is this device, or something else if no Way2Go
  /// device answers there. Asks for Android's permission first if it is missing, and throws
  /// [LocalNetworkBlocked] without it.
  Future<NearbyDevice> lookup(String address) async {
    if (!await ref.read(localNetworkProvider.notifier).ask()) {
      throw const LocalNetworkBlocked();
    }
    final NearbyDevice device;
    try {
      device = await ref.read(backendProvider).lookup(address);
    } on Object catch (e) {
      if ('$e'.contains('is this device')) throw const OwnDeviceException();
      rethrow;
    }
    if (_isOwn(device)) throw const OwnDeviceException();
    add(device);
    return device;
  }

  /// Adds a device found some other way, such as a scanned QR code.
  void add(NearbyDevice device) {
    if (_isOwn(device)) return;
    _manual.add(device.fingerprint);
    state = state.copyWith(added: {...state.added, device.fingerprint: device});
  }
}

final nearbyProvider = NotifierProvider<NearbyNotifier, NearbyState>(
  NearbyNotifier.new,
);
