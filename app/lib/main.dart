import 'dart:io';

import 'package:material_ui/material_ui.dart';

import 'src/home_screen.dart';
import 'src/identity_store.dart';
import 'src/rust/api/device.dart' as rust;
import 'src/rust/frb_generated.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await RustLib.init();
  final fingerprint = await IdentityStore().loadOrCreateFingerprint();
  runApp(
    Way2GoApp(
      device: DeviceInfo(
        name: Platform.localHostname,
        fingerprint: fingerprint,
      ),
      cryptoSummary: rust.cryptoSuiteSummary(),
    ),
  );
}

/// Root widget. Takes its data as arguments so tests can run without the Rust library.
class Way2GoApp extends StatelessWidget {
  const Way2GoApp({
    required this.device,
    required this.cryptoSummary,
    super.key,
  });

  final DeviceInfo device;
  final String cryptoSummary;

  @override
  Widget build(BuildContext context) {
    const seed = Color(0xFF1F6FEB);
    return MaterialApp(
      title: 'Way2Go',
      theme: ThemeData(colorScheme: ColorScheme.fromSeed(seedColor: seed)),
      darkTheme: ThemeData(
        colorScheme: ColorScheme.fromSeed(
          seedColor: seed,
          brightness: Brightness.dark,
        ),
      ),
      home: HomeScreen(device: device, cryptoSummary: cryptoSummary),
    );
  }
}
