import 'package:material_ui/material_ui.dart';

import 'identity_store.dart';

/// First screen: this device's identity and the list of nearby devices.
class HomeScreen extends StatelessWidget {
  const HomeScreen({
    required this.device,
    required this.cryptoSummary,
    super.key,
  });

  final DeviceInfo device;
  final String cryptoSummary;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('Way2Go')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('This device', style: theme.textTheme.labelLarge),
                  const SizedBox(height: 4),
                  Text(device.name, style: theme.textTheme.titleLarge),
                  const SizedBox(height: 12),
                  Text('Fingerprint', style: theme.textTheme.labelMedium),
                  SelectableText(
                    groupFingerprint(device.fingerprint),
                    style: theme.textTheme.bodyMedium?.copyWith(
                      fontFamily: 'monospace',
                    ),
                  ),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Icon(
                        Icons.lock_outline,
                        size: 18,
                        color: theme.colorScheme.primary,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          cryptoSummary,
                          style: theme.textTheme.bodySmall,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 24),
          Text('Nearby devices', style: theme.textTheme.titleMedium),
          const SizedBox(height: 8),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Column(
                children: [
                  Icon(
                    Icons.wifi_find,
                    size: 40,
                    color: theme.colorScheme.outline,
                  ),
                  const SizedBox(height: 12),
                  Text(
                    'No devices found yet',
                    style: theme.textTheme.titleSmall,
                  ),
                  const SizedBox(height: 4),
                  Text(
                    'Open Way2Go on another device on the same Wi-Fi or hotspot. '
                    'Nearby discovery is coming in the next update.',
                    textAlign: TextAlign.center,
                    style: theme.textTheme.bodySmall,
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Shows the first 32 hex digits in groups of four, for reading aloud.
String groupFingerprint(String hex) {
  final head = hex.length > 32 ? hex.substring(0, 32) : hex;
  final groups = <String>[
    for (var i = 0; i < head.length; i += 4)
      head.substring(i, i + 4 > head.length ? head.length : i + 4),
  ];
  return groups.join(' ').toUpperCase();
}
