import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../rust/api/types.dart';
import '../send_flow.dart';
import '../state/nearby.dart';
import '../state/providers.dart';
import '../state/settings.dart';
import '../widgets/common.dart';

/// Whether this device can scan QR codes with a camera.
final canScanProvider = Provider<bool>((ref) => Platform.isAndroid);

/// The fallback when discovery cannot see a device: show this device's QR code, or scan or
/// paste the other device's link.
class PairingScreen extends ConsumerWidget {
  const PairingScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) => DefaultTabController(
    length: 2,
    child: Scaffold(
      appBar: AppBar(
        title: const Text('Pair with a QR code'),
        bottom: const TabBar(
          tabs: [
            Tab(icon: Icon(Icons.qr_code_2), text: 'Show my code'),
            Tab(icon: Icon(Icons.qr_code_scanner), text: 'Scan a code'),
          ],
        ),
      ),
      body: const TabBarView(children: [_ShowCode(), _ScanCode()]),
    ),
  );
}

class _ShowCode extends ConsumerStatefulWidget {
  const _ShowCode();

  @override
  ConsumerState<_ShowCode> createState() => _ShowCodeState();
}

class _ShowCodeState extends ConsumerState<_ShowCode> {
  late List<PairingLink> _links;
  int _selected = 0;

  @override
  void initState() {
    super.initState();
    _links = ref.read(backendProvider).pairingLinks();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    if (!ref.watch(settingsProvider.select((s) => s.receiving))) {
      return const Readable(
        child: Padding(
          padding: EdgeInsets.all(24),
          child: Text(
            'Receiving is off, so other devices cannot connect to this one. '
            'Turn on Receive files in Settings to show a code.',
            textAlign: TextAlign.center,
          ),
        ),
      );
    }
    if (_links.isEmpty) {
      return const Readable(
        child: Padding(
          padding: EdgeInsets.all(24),
          child: Text(
            'This device is not on a network. Connect to Wi-Fi or turn on a '
            'hotspot to show a code.',
            textAlign: TextAlign.center,
          ),
        ),
      );
    }
    final link = _links[_selected.clamp(0, _links.length - 1)];
    return Readable(
      child: ListView(
        padding: const EdgeInsets.all(24),
        children: [
          Text(
            'On the other device, open Way2Go, tap the QR button, choose Scan a '
            'code and point the camera here.',
            textAlign: TextAlign.center,
            style: theme.textTheme.bodyMedium,
          ),
          const SizedBox(height: 16),
          Center(
            child: Container(
              color: Colors.white,
              padding: const EdgeInsets.all(12),
              child: QrImageView(
                key: const Key('pairing-qr'),
                data: link.link,
                size: 240,
                padding: EdgeInsets.zero,
                backgroundColor: Colors.white,
                semanticsLabel: 'QR code for this device',
              ),
            ),
          ),
          const SizedBox(height: 16),
          if (_links.length > 1)
            Center(
              child: DropdownButton<int>(
                value: _selected,
                items: [
                  for (var i = 0; i < _links.length; i++)
                    DropdownMenuItem(
                      value: i,
                      child: Text(
                        '${_links[i].interfaceName} · ${_links[i].ip}',
                      ),
                    ),
                ],
                onChanged: (i) => setState(() => _selected = i ?? 0),
              ),
            ),
          const SizedBox(height: 8),
          Text('IP address', style: theme.textTheme.labelMedium),
          SelectableText(
            link.ip,
            key: const Key('pairing-ip'),
            style: theme.textTheme.titleLarge,
          ),
          const SizedBox(height: 8),
          Text('Link', style: theme.textTheme.labelMedium),
          SelectableText(link.link, style: theme.textTheme.bodySmall),
        ],
      ),
    );
  }
}

class _ScanCode extends ConsumerStatefulWidget {
  const _ScanCode();

  @override
  ConsumerState<_ScanCode> createState() => _ScanCodeState();
}

class _ScanCodeState extends ConsumerState<_ScanCode> {
  final _controller = TextEditingController();
  bool _busy = false;
  String? _error;

  /// The camera reports the same code many times a second; try each one once.
  String? _lastScanned;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  /// Checks a link, finds the device and goes on to pick files.
  Future<void> _use(String text) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    final backend = ref.read(backendProvider);
    try {
      final SendTarget target;
      try {
        target = backend.parsePairingLink(text.trim());
      } on Object {
        throw const _PairingError(
          'That is not a Way2Go code. Paste a link that starts with way2go://',
        );
      }
      if (target.fingerprint == backend.fingerprint) {
        throw const _PairingError(
          'That is this device\'s own code. Scan the code on the other device.',
        );
      }
      final NearbyDevice device;
      try {
        device = await ref.read(nearbyProvider.notifier).lookup(text.trim());
      } on OwnDeviceException {
        throw const _PairingError(
          'That address is this device. Scan the code on the other device.',
        );
      } on Object {
        throw _PairingError(
          'No Way2Go device answered at ${target.ip}. Check that both devices '
          'are on the same network and that Way2Go is open there.',
        );
      }
      if (device.fingerprint != target.fingerprint) {
        throw const _PairingError(
          'A different device answered at that address. Do not send to it; '
          'ask for a fresh code.',
        );
      }
      if (mounted) {
        await sendTo(context, ref, device, replace: true, verified: true);
      }
    } on _PairingError catch (e) {
      if (mounted) setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final canScan = ref.watch(canScanProvider);
    final theme = Theme.of(context);
    return Readable(
      child: ListView(
        padding: const EdgeInsets.all(24),
        children: [
          if (canScan) ...[
            ClipRRect(
              borderRadius: BorderRadius.circular(12),
              child: AspectRatio(
                aspectRatio: 1,
                child: MobileScanner(
                  onDetect: (capture) {
                    for (final code in capture.barcodes) {
                      final value = code.rawValue;
                      if (value != null &&
                          value.startsWith('way2go://') &&
                          value != _lastScanned) {
                        _lastScanned = value;
                        _use(value);
                        return;
                      }
                    }
                  },
                ),
              ),
            ),
            const SizedBox(height: 16),
            Text(
              'Point the camera at the code on the other device, or paste its link.',
              style: theme.textTheme.bodyMedium,
            ),
          ] else
            Text(
              'Paste the link shown under the QR code on the other device.',
              style: theme.textTheme.bodyMedium,
            ),
          const SizedBox(height: 12),
          TextField(
            controller: _controller,
            enabled: !_busy,
            onChanged: (_) {
              if (_error != null) setState(() => _error = null);
            },
            onSubmitted: _use,
            decoration: InputDecoration(
              labelText: 'Way2Go link',
              hintText: 'way2go://192.168.1.20:52020/…',
              errorText: _error,
              errorMaxLines: 3,
            ),
          ),
          const SizedBox(height: 12),
          Align(
            alignment: Alignment.centerRight,
            child: FilledButton(
              onPressed: _busy ? null : () => _use(_controller.text),
              child: Text(_busy ? 'Connecting…' : 'Connect'),
            ),
          ),
        ],
      ),
    );
  }
}

class _PairingError implements Exception {
  const _PairingError(this.message);

  final String message;
}
