import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../android/local_network.dart';
import '../desktop/wide.dart';
import '../l10n.dart';
import '../rust/api/types.dart';
import '../send_flow.dart';
import '../state/hiding.dart';
import '../state/nearby.dart';
import '../state/providers.dart';
import '../state/settings.dart';
import '../widgets/common.dart';
import '../widgets/qr_scanner.dart';

/// Whether this device can scan QR codes with a camera.
final canScanProvider = Provider<bool>((ref) => Platform.isAndroid);

/// The fallback when discovery cannot see a device: show this device's QR code, or scan or
/// paste the other device's link.
class PairingScreen extends ConsumerWidget {
  const PairingScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) =>
      desktopColumns(context, ref) > 1 ? _wide(context) : _tabs(context);

  /// Both ways side by side.
  Widget _wide(BuildContext context) {
    final l10n = context.l10n;
    Widget half(IconData icon, String title, Widget child) => Expanded(
      child: Card(
        margin: EdgeInsets.zero,
        clipBehavior: Clip.antiAlias,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
              child: Row(
                spacing: 12,
                children: [
                  Icon(icon),
                  Expanded(child: PanelHeading(title)),
                ],
              ),
            ),
            Expanded(child: child),
          ],
        ),
      ),
    );
    return Scaffold(
      appBar: AppBar(title: Text(l10n.pairWithQrCode)),
      body: Padding(
        padding: const EdgeInsets.all(wideGap),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: wideGap,
          children: [
            half(Icons.qr_code_2, l10n.showMyCode, const _ShowCode()),
            half(Icons.qr_code_scanner, l10n.scanACode, const _ScanCode()),
          ],
        ),
      ),
    );
  }

  Widget _tabs(BuildContext context) => DefaultTabController(
    length: 2,
    child: Scaffold(
      appBar: AppBar(
        // Smaller rather than cut off when the words are long.
        title: FittedBox(
          fit: BoxFit.scaleDown,
          child: Text(context.l10n.pairWithQrCode),
        ),
        bottom: TabBar(
          tabs: [
            Tab(
              icon: const Icon(Icons.qr_code_2),
              text: context.l10n.showMyCode,
            ),
            Tab(
              icon: const Icon(Icons.qr_code_scanner),
              text: context.l10n.scanACode,
            ),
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

  /// While the code is on screen, whoever scans it may connect, also to a hidden device. Not while
  /// another page covers this one, Way2Go is in the background or its window is minimised.
  late final HidingNotifier _hiding;
  late final AppLifecycleListener _lifecycle;
  bool _awake = true;
  bool _shown = false;

  @override
  void initState() {
    super.initState();
    _links = ref.read(backendProvider).pairingLinks();
    _hiding = ref.read(hidingProvider.notifier);
    _lifecycle = AppLifecycleListener(
      onHide: () {
        // At once: there may be no next frame.
        _awake = false;
        _setShown(false);
      },
      onShow: () => setState(() => _awake = true),
    );
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    scheduleMicrotask(() => _setShown(false));
    super.dispose();
  }

  void _setShown(bool shown) {
    if (shown == _shown) return;
    _shown = shown;
    shown ? _hiding.codeShown() : _hiding.codeGone();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = context.l10n;
    final receiving = ref.watch(settingsProvider.select((s) => s.receiving));
    // Tickers stop while another page covers this one.
    final onScreen =
        TickerMode.valuesOf(context).enabled && receiving && _links.isNotEmpty;
    // Not while the page is being built, as Riverpod wants.
    scheduleMicrotask(() {
      if (mounted) _setShown(onScreen && _awake);
    });
    if (!receiving) {
      return Readable(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(l10n.receivingOffNoCode, textAlign: TextAlign.center),
        ),
      );
    }
    if (_links.isEmpty) {
      return Readable(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(l10n.noNetworkNoCode, textAlign: TextAlign.center),
        ),
      );
    }
    final link = _links[_selected.clamp(0, _links.length - 1)];
    return Readable(
      child: ListView(
        padding: const EdgeInsets.all(24),
        children: [
          const LocalNetworkCard(),
          const _HiddenNote(),
          Text(
            l10n.showCodeHelp,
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
                semanticsLabel: l10n.qrCodeLabel,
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
          Text(l10n.ipAddress, style: theme.textTheme.labelMedium),
          SelectableText(
            link.ip,
            key: const Key('pairing-ip'),
            style: theme.textTheme.titleLarge,
          ),
          const SizedBox(height: 8),
          Text(l10n.link, style: theme.textTheme.labelMedium),
          SelectableText(link.link, style: theme.textTheme.bodySmall),
        ],
      ),
    );
  }
}

/// Says what this page means for a hidden device.
class _HiddenNote extends ConsumerWidget {
  const _HiddenNote();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final status = ref.watch(hidingProvider);
    if (status == HidingStatus.off) return const SizedBox.shrink();
    final theme = Theme.of(context);
    final l10n = context.l10n;
    final unsure = status == HidingStatus.unsure;
    final onlyTrusted = ref.watch(
      settingsProvider.select((s) => s.onlyTrusted),
    );
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Card.outlined(
        key: const Key('hidden-note'),
        margin: EdgeInsets.zero,
        child: Padding(
          // A button brings room of its own.
          padding: EdgeInsets.fromLTRB(16, 16, 16, unsure ? 4 : 16),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 12,
            children: [
              Icon(
                unsure ? Icons.error_outline : Icons.visibility_off_outlined,
                color: unsure
                    ? theme.colorScheme.error
                    : theme.colorScheme.primary,
              ),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      unsure
                          ? l10n.hidingUnsureTitle
                          : onlyTrusted
                          ? l10n.hiddenOnlyTrusted
                          : l10n.hiddenKeepPageOpen,
                    ),
                    if (unsure)
                      Align(
                        alignment: Alignment.centerRight,
                        child: TextButton(
                          onPressed: ref.read(hidingProvider.notifier).retry,
                          child: Text(l10n.tryAgain),
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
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
    final l10n = context.l10n;
    try {
      final SendTarget target;
      try {
        target = backend.parsePairingLink(text.trim());
      } on Object {
        throw _PairingError(l10n.notAWay2GoCode);
      }
      if (target.fingerprint == backend.fingerprint) {
        throw _PairingError(l10n.ownCode);
      }
      final NearbyDevice device;
      try {
        device = await ref.read(nearbyProvider.notifier).lookup(text.trim());
      } on OwnDeviceException {
        throw _PairingError(l10n.ownAddressScanned);
      } on LocalNetworkBlocked {
        throw _PairingError(l10n.localNetworkBlocked);
      } on Object {
        throw _PairingError(l10n.noDeviceFromCode(target.ip));
      }
      if (device.fingerprint != target.fingerprint) {
        throw _PairingError(l10n.differentDeviceAnswered);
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
    final l10n = context.l10n;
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
                child: QrScanner(
                  onCode: (link) {
                    if (link == _lastScanned) return;
                    _lastScanned = link;
                    _use(link);
                  },
                ),
              ),
            ),
            const SizedBox(height: 16),
            Text(l10n.pointCamera, style: theme.textTheme.bodyMedium),
          ] else
            Text(l10n.pasteLinkHelp, style: theme.textTheme.bodyMedium),
          const SizedBox(height: 12),
          TextField(
            controller: _controller,
            enabled: !_busy,
            onChanged: (_) {
              if (_error != null) setState(() => _error = null);
            },
            onSubmitted: _use,
            decoration: InputDecoration(
              labelText: l10n.way2goLink,
              hintText: 'way2go://192.168.1.20:52020/…',
              errorText: _error,
              errorMaxLines: 6,
            ),
          ),
          const SizedBox(height: 12),
          Align(
            alignment: Alignment.centerRight,
            child: FilledButton(
              onPressed: _busy ? null : () => _use(_controller.text),
              child: Text(_busy ? l10n.connecting : l10n.connect),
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
