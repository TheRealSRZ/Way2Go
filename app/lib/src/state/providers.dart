import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../backend.dart';
import '../identity_store.dart';
import 'settings.dart';

/// The Rust core. Overridden in `main` and in tests.
final backendProvider = Provider<Way2GoBackend>(
  (ref) => throw UnimplementedError('backendProvider must be overridden'),
);

/// This device's name and fingerprint. Overridden in `main` and in tests.
final thisDeviceProvider = Provider<DeviceInfo>(
  (ref) => throw UnimplementedError('thisDeviceProvider must be overridden'),
);

/// Where received files are saved, from the settings.
final saveDirProvider = Provider<String>(
  (ref) => ref.watch(settingsProvider.select((s) => s.saveDir)),
);

/// Short description of the crypto suite, for the This device card.
final cryptoSummaryProvider = Provider<String>((ref) => '');

/// How long to wait for multicast answers before scanning the subnet. Null turns the
/// automatic scan off (tests).
final autoScanDelayProvider = Provider<Duration?>(
  (ref) => const Duration(seconds: 4),
);
