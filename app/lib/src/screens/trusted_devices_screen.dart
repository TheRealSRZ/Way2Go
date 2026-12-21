import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../format.dart';
import '../state/trusted.dart';
import '../widgets/common.dart';
import 'history_screen.dart' show formatWhen;

/// Devices the user has verified: rename them here, remove them, or re-pair them.
class TrustedDevicesScreen extends ConsumerWidget {
  const TrustedDevicesScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final devices = ref.watch(trustedProvider).values.toList()
      ..sort(
        (a, b) =>
            a.displayName.toLowerCase().compareTo(b.displayName.toLowerCase()),
      );
    return Scaffold(
      appBar: AppBar(title: const Text('Trusted devices')),
      body: Readable(
        child: devices.isEmpty
            ? const _Empty()
            : ListView(
                padding: const EdgeInsets.symmetric(vertical: 8),
                children: [
                  for (final d in devices) _DeviceTile(device: d),
                  const Padding(
                    padding: EdgeInsets.all(16),
                    child: Text(
                      'Way2Go only sends to a trusted device if it proves the '
                      'same identity, and shows Trusted when one sends to you.',
                    ),
                  ),
                ],
              ),
      ),
    );
  }
}

class _Empty extends StatelessWidget {
  const _Empty();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.all(32),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            Icons.verified_user_outlined,
            size: 40,
            color: theme.colorScheme.outline,
          ),
          const SizedBox(height: 12),
          Text('No trusted devices yet', style: theme.textTheme.titleSmall),
          const SizedBox(height: 4),
          Text(
            'When you send or receive, check that both screens show the same '
            'verification code, then tap Codes match, trust this device.',
            textAlign: TextAlign.center,
            style: theme.textTheme.bodySmall,
          ),
        ],
      ),
    );
  }
}

enum _Action { rename, repair, remove }

class _DeviceTile extends ConsumerWidget {
  const _DeviceTile({required this.device});

  final TrustedDevice device;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final details = [
      if (device.nickname != null) 'Calls itself ${device.name}',
      'Verified ${formatWhen(context, device.verifiedAt)}',
      'Fingerprint ${groupFingerprint(device.fingerprint)}',
    ].join('\n');
    return ListTile(
      leading: Icon(deviceIcon(device.kind)),
      title: Text(device.displayName),
      subtitle: Text(details, style: theme.textTheme.bodySmall),
      isThreeLine: true,
      trailing: PopupMenuButton<_Action>(
        tooltip: 'Options for ${device.displayName}',
        onSelected: (action) => switch (action) {
          _Action.rename => _rename(context, ref),
          _Action.repair => _repair(context, ref),
          _Action.remove => _remove(context, ref),
        },
        itemBuilder: (_) => [
          const PopupMenuItem(value: _Action.rename, child: Text('Rename')),
          const PopupMenuItem(value: _Action.repair, child: Text('Re-pair')),
          PopupMenuItem(
            value: _Action.remove,
            child: Text('Remove ${device.displayName}'),
          ),
        ],
      ),
    );
  }

  Future<void> _rename(BuildContext context, WidgetRef ref) async {
    final name = await showDialog<String>(
      context: context,
      builder: (_) => _NicknameDialog(device: device),
    );
    if (name == null || !context.mounted) return;
    await _run(
      context,
      () => ref.read(trustedProvider.notifier).rename(device.fingerprint, name),
    );
  }

  Future<void> _remove(BuildContext context, WidgetRef ref) async {
    final name = device.displayName;
    final ok = await _confirm(
      context,
      title: 'Remove $name?',
      body:
          'Way2Go will no longer recognise $name. Before you trust it again, '
          'compare the verification code on both screens.',
      action: 'Remove $name',
    );
    if (!ok || !context.mounted) return;
    await _run(
      context,
      () => ref.read(trustedProvider.notifier).remove(device.fingerprint),
      done: '$name removed from trusted devices',
    );
  }

  Future<void> _repair(BuildContext context, WidgetRef ref) async {
    final name = device.displayName;
    final ok = await _confirm(
      context,
      title: 'Re-pair $name?',
      body:
          'This removes $name from trusted devices. Then send files to it, or '
          'accept files from it, check that both screens show the same code, '
          'and tap Codes match, trust this device.',
      action: 'Remove and re-pair $name',
    );
    if (!ok || !context.mounted) return;
    await _run(
      context,
      () => ref.read(trustedProvider.notifier).remove(device.fingerprint),
      done: 'Send to $name or receive from it to verify it again',
    );
  }

  Future<bool> _confirm(
    BuildContext context, {
    required String title,
    required String body,
    required String action,
  }) async =>
      await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(title),
          content: Text(body),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Keep trusting'),
            ),
            FilledButton(
              style: FilledButton.styleFrom(
                backgroundColor: Theme.of(context).colorScheme.error,
                foregroundColor: Theme.of(context).colorScheme.onError,
              ),
              onPressed: () => Navigator.pop(context, true),
              child: Text(action),
            ),
          ],
        ),
      ) ??
      false;

  Future<void> _run(
    BuildContext context,
    Future<void> Function() change, {
    String? done,
  }) async {
    final messenger = ScaffoldMessenger.of(context);
    String? message = done;
    try {
      await change();
    } on Object {
      message = 'Way2Go could not save the change. Try again.';
    }
    if (message != null) {
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(message)));
    }
  }
}

class _NicknameDialog extends StatefulWidget {
  const _NicknameDialog({required this.device});

  final TrustedDevice device;

  @override
  State<_NicknameDialog> createState() => _NicknameDialogState();
}

class _NicknameDialogState extends State<_NicknameDialog> {
  late final _controller = TextEditingController(
    text: widget.device.nickname ?? '',
  );

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text('Rename ${widget.device.displayName}'),
    content: TextField(
      controller: _controller,
      autofocus: true,
      maxLength: TrustedDevice.maxNicknameLength,
      onSubmitted: (v) => Navigator.of(context).pop(v),
      decoration: InputDecoration(
        labelText: 'Nickname',
        helperText:
            'Only on this device. Leave empty to use ${widget.device.name}.',
        helperMaxLines: 2,
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.of(context).pop(),
        child: const Text('Cancel'),
      ),
      FilledButton(
        onPressed: () => Navigator.of(context).pop(_controller.text),
        child: const Text('Save nickname'),
      ),
    ],
  );
}
