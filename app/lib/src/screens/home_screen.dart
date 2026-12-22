import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../brand.dart';
import '../format.dart';
import '../network_help.dart';
import '../rust/api/types.dart';
import '../send_flow.dart';
import '../state/incoming.dart';
import '../state/nearby.dart';
import '../state/outgoing.dart';
import '../state/providers.dart';
import '../state/settings.dart';
import '../state/trusted.dart';
import '../widgets/common.dart';
import '../widgets/handoff.dart';
import '../widgets/trust.dart';
import '../widgets/updates.dart';
import 'guide_screen.dart';
import 'history_screen.dart';
import 'pairing_screen.dart';
import 'receive_screen.dart';
import 'send_screen.dart';
import 'settings_screen.dart';
import 'transfers_screen.dart';

/// First screen: nearby devices to send to, and this device's details.
class HomeScreen extends ConsumerWidget {
  const HomeScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final nearby = ref.watch(nearbyProvider);
    final devices = nearby.devices;
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(
        title: const Way2GoTitle(),
        actions: [
          IconButton(
            tooltip: 'Pair with a QR code',
            icon: const Icon(Icons.qr_code_2),
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(builder: (_) => const PairingScreen()),
            ),
          ),
          IconButton(
            tooltip: 'Scan the network',
            icon: const Icon(Icons.refresh),
            onPressed: nearby.scanning
                ? null
                : () => ref.read(nearbyProvider.notifier).scan(),
          ),
          IconButton(
            tooltip: 'History',
            icon: const Icon(Icons.history),
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(builder: (_) => const HistoryScreen()),
            ),
          ),
          IconButton(
            tooltip: 'Settings',
            icon: const Icon(Icons.settings_outlined),
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(builder: (_) => const SettingsScreen()),
            ),
          ),
        ],
        bottom: nearby.scanning
            ? const PreferredSize(
                preferredSize: Size.fromHeight(4),
                child: LinearProgressIndicator(),
              )
            : null,
      ),
      body: RefreshIndicator(
        onRefresh: () => ref.read(nearbyProvider.notifier).scan(),
        child: Readable(
          child: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              const _StartupNoticeBanner(),
              const _ReceivingOffBanner(),
              const _ActiveTransfers(),
              const NetworkHints(),
              const ReadyFilesCard(),
              const UpdateCard(),
              Row(
                children: [
                  Expanded(
                    child: Text('Send to', style: theme.textTheme.titleMedium),
                  ),
                  TextButton.icon(
                    icon: const Icon(Icons.dialpad),
                    label: const Text('Enter IP address'),
                    onPressed: () => _enterAddress(context, ref),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              if (devices.isEmpty)
                _NoDevices(scanning: nearby.scanning)
              else
                Card(
                  clipBehavior: Clip.antiAlias,
                  child: Column(
                    children: [
                      for (final device in devices) _DeviceTile(device: device),
                    ],
                  ),
                ),
              for (final entry in nearby.incompatible.entries)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(
                    '${entry.value.isEmpty ? entry.key : entry.value} uses another '
                    'version of Way2Go. Update both apps to send between them.',
                    style: theme.textTheme.bodySmall,
                  ),
                ),
              const SizedBox(height: 24),
              const _ThisDeviceCard(),
            ],
          ),
        ),
      ),
    );
  }
}

Future<void> _enterAddress(BuildContext context, WidgetRef ref) async {
  final device = await showDialog<NearbyDevice>(
    context: context,
    builder: (_) => const EnterAddressDialog(),
  );
  if (device != null && context.mounted) {
    await sendTo(context, ref, device);
  }
}

/// One device to send to: trusted ones carry a badge, and one using a trusted device's name
/// with another identity carries a warning.
class _DeviceTile extends ConsumerWidget {
  const _DeviceTile({required this.device});

  final NearbyDevice device;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final trustedList = ref.watch(trustedProvider);
    final trusted = trustedList[device.fingerprint];
    final impersonated = ref
        .read(trustedProvider.notifier)
        .impersonated(device.fingerprint, device.name);
    final theme = Theme.of(context);
    final address = '${device.ip} · ${shortFingerprint(device.fingerprint)}';
    return ListTile(
      leading: Icon(
        impersonated != null ? Icons.gpp_bad_outlined : deviceIcon(device.kind),
        color: impersonated != null ? theme.colorScheme.error : null,
      ),
      title: Row(
        children: [
          Flexible(
            child: Text(
              trusted?.displayName ?? device.name,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          if (trusted != null) ...[
            const SizedBox(width: 8),
            const TrustedBadge(),
          ],
        ],
      ),
      subtitle: impersonated != null
          ? Text(
              'Identity changed · $address',
              style: TextStyle(color: theme.colorScheme.error),
            )
          : Text(address),
      trailing: const Icon(Icons.send_outlined),
      onTap: () => sendTo(context, ref, device),
    );
  }
}

/// Shown while receiving is off, so the user knows why nobody can send to them.
class _ReceivingOffBanner extends ConsumerWidget {
  const _ReceivingOffBanner();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final settings = ref.watch(settingsProvider);
    if (settings.receiving) return const SizedBox.shrink();
    return _Notice(
      key: const Key('receiving-off'),
      icon: Icons.do_not_disturb_on_outlined,
      title: 'Receiving is off',
      body:
          'Other devices cannot find this one or send files to it. You can '
          'still send.',
      action: 'Turn on receiving',
      onAction: () async {
        try {
          await ref
              .read(settingsProvider.notifier)
              .apply(settings.copyWith(receiving: true));
        } on Object {
          if (context.mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(
                content: Text(
                  'Way2Go could not start receiving. Close other copies of '
                  'Way2Go and try again.',
                ),
              ),
            );
          }
        }
      },
    );
  }
}

/// Something from startup the user should act on.
class _StartupNoticeBanner extends ConsumerWidget {
  const _StartupNoticeBanner();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final notice = ref.watch(startupNoticeProvider);
    if (notice == null) return const SizedBox.shrink();
    return switch (notice) {
      StartupNotice.pinLost => _Notice(
        icon: Icons.pin_outlined,
        title: 'Your receive PIN could not be read',
        body:
            'Receiving is off so nobody can send without it. Set a new PIN in '
            'Settings, then turn receiving on.',
        action: 'Open settings',
        onAction: () {
          ref.read(startupNoticeProvider.notifier).dismiss();
          Navigator.of(context).push(
            MaterialPageRoute<void>(builder: (_) => const SettingsScreen()),
          );
        },
      ),
    };
  }
}

class _Notice extends StatelessWidget {
  const _Notice({
    required this.icon,
    required this.title,
    required this.body,
    required this.action,
    required this.onAction,
    super.key,
  });

  final IconData icon;
  final String title;
  final String body;
  final String action;
  final VoidCallback onAction;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Card.outlined(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(icon, color: theme.colorScheme.primary),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(title, style: theme.textTheme.titleSmall),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              Padding(
                padding: const EdgeInsets.only(left: 36),
                child: Text(body, style: theme.textTheme.bodySmall),
              ),
              Align(
                alignment: Alignment.centerRight,
                child: TextButton(onPressed: onAction, child: Text(action)),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _NoDevices extends ConsumerWidget {
  const _NoDevices({required this.scanning});

  final bool scanning;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          children: [
            Icon(Icons.wifi_find, size: 40, color: theme.colorScheme.outline),
            const SizedBox(height: 12),
            Text(
              scanning ? 'Looking for devices…' : 'No devices found yet',
              style: theme.textTheme.titleSmall,
            ),
            const SizedBox(height: 4),
            Text(
              'Open Way2Go on another device on the same Wi-Fi or hotspot. '
              'If it does not appear, pair with a QR code or enter its IP address.',
              textAlign: TextAlign.center,
              style: theme.textTheme.bodySmall,
            ),
            const SizedBox(height: 12),
            OutlinedButton.icon(
              icon: const Icon(Icons.qr_code_scanner),
              label: const Text('Pair with a QR code'),
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute<void>(builder: (_) => const PairingScreen()),
              ),
            ),
            const SizedBox(height: 4),
            TextButton(
              onPressed: () => openGuide(context),
              child: const Text('How Way2Go works'),
            ),
          ],
        ),
      ),
    );
  }
}

/// Banners for transfers running behind other screens.
class _ActiveTransfers extends ConsumerWidget {
  const _ActiveTransfers();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final incoming = ref.watch(incomingProvider);
    final queue = ref.watch(sendQueueProvider);
    final outgoing = queue.where((t) => t.isActive).firstOrNull;
    final waiting = queue.where((t) => t.isQueued).length;
    final failed = queue.where((t) => t.status == SendStatus.failed).toList();
    final banners = <Widget>[
      if (incoming != null &&
          (incoming.isPrompt || incoming.status == IncomingStatus.receiving))
        _Banner(
          icon: Icons.download,
          text: incoming.isPrompt
              ? '${incoming.senderName} wants to send you files'
              : 'Receiving from ${incoming.senderName} · '
                    '${(incoming.fraction * 100).round()}%',
          onTap: () =>
              ref.read(receiveRouteProvider).show(Navigator.of(context)),
        ),
      if (outgoing != null)
        _Banner(
          icon: Icons.upload,
          text: outgoing.status == SendStatus.confirming
              ? 'Compare the code with ${outgoing.device.name}'
              : 'Sending to ${outgoing.device.name} · '
                    '${(outgoing.fraction * 100).round()}%',
          detail: waiting == 0 ? null : '$waiting more waiting',
          onTap: () => _open(
            context,
            queue.length == 1
                ? SendScreen(id: outgoing.id)
                : const TransfersScreen(),
          ),
        ),
      if (failed.isNotEmpty)
        _Banner(
          icon: Icons.error_outline,
          text: failed.length == 1
              ? 'Sending to ${failed.single.device.name} failed'
              : '${failed.length} transfers failed',
          onTap: () => _open(
            context,
            queue.length == 1
                ? SendScreen(id: failed.single.id)
                : const TransfersScreen(),
          ),
        ),
    ];
    return Column(children: banners);
  }

  void _open(BuildContext context, Widget screen) =>
      Navigator.of(context)
          .push(MaterialPageRoute<void>(builder: (_) => screen));
}

class _Banner extends StatelessWidget {
  const _Banner({
    required this.icon,
    required this.text,
    required this.onTap,
    this.detail,
  });

  final IconData icon;
  final String text;
  final String? detail;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 16),
    child: Card.filled(
      clipBehavior: Clip.antiAlias,
      child: ListTile(
        leading: Icon(icon),
        title: Text(text),
        subtitle: detail == null ? null : Text(detail!),
        trailing: const Icon(Icons.chevron_right),
        onTap: onTap,
      ),
    ),
  );
}

class _ThisDeviceCard extends ConsumerWidget {
  const _ThisDeviceCard();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final device = ref.watch(thisDeviceProvider);
    final name = ref.watch(settingsProvider.select((s) => s.deviceName));
    final summary = ref.watch(cryptoSummaryProvider);
    final saveDir = ref.watch(saveDirProvider);
    final theme = Theme.of(context);
    return Card.outlined(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('This device', style: theme.textTheme.labelLarge),
            const SizedBox(height: 4),
            Text(name, style: theme.textTheme.titleLarge),
            const SizedBox(height: 12),
            Text('Fingerprint', style: theme.textTheme.labelMedium),
            SelectableText(
              groupFingerprint(device.fingerprint),
              style: theme.textTheme.bodyMedium?.copyWith(
                fontFamily: 'monospace',
              ),
            ),
            if (saveDir.isNotEmpty) ...[
              const SizedBox(height: 12),
              Text('Received files go to', style: theme.textTheme.labelMedium),
              SelectableText(saveDir, style: theme.textTheme.bodyMedium),
            ],
            if (summary.isNotEmpty) ...[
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
                    child: Text(summary, style: theme.textTheme.bodySmall),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// Asks for an IP address and looks the device up. Pops with the device found.
class EnterAddressDialog extends ConsumerStatefulWidget {
  const EnterAddressDialog({super.key});

  @override
  ConsumerState<EnterAddressDialog> createState() => _EnterAddressDialogState();
}

class _EnterAddressDialogState extends ConsumerState<EnterAddressDialog> {
  final _controller = TextEditingController();
  String? _error;
  bool _busy = false;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _connect() async {
    final text = _controller.text.trim();
    if (text.isEmpty) {
      setState(() => _error = 'Enter an address such as 192.168.1.20');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final device = await ref.read(nearbyProvider.notifier).lookup(text);
      if (mounted) Navigator.of(context).pop(device);
    } on OwnDeviceException {
      if (mounted) {
        setState(() {
          _busy = false;
          _error =
              'That is this device. Enter the address shown on the other '
              'device, under Pair with a QR code.';
        });
      }
    } on Object {
      if (mounted) {
        setState(() {
          _busy = false;
          _error =
              'No Way2Go device answered at $text. Check the address, and that '
              'Way2Go is open there.';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Enter IP address'),
    content: TextField(
      controller: _controller,
      autofocus: true,
      keyboardType: const TextInputType.numberWithOptions(decimal: true),
      enabled: !_busy,
      onChanged: (_) {
        if (_error != null) setState(() => _error = null);
      },
      onSubmitted: (_) => _connect(),
      decoration: InputDecoration(
        labelText: 'IP address',
        hintText: '192.168.1.20',
        helperText: 'Shown on the other device under Pair with a QR code',
        errorText: _error,
        errorMaxLines: 3,
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.of(context).pop(),
        child: const Text('Cancel'),
      ),
      FilledButton(
        onPressed: _busy ? null : _connect,
        child: Text(_busy ? 'Connecting…' : 'Connect'),
      ),
    ],
  );
}
