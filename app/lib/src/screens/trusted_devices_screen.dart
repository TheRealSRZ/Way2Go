import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../android/background_transfers.dart' show backgroundHostProvider;
import '../desktop/wide.dart';
import '../format.dart';
import '../l10n.dart';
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
    final columns = desktopColumns(context, ref);
    final explained = Padding(
      padding: const EdgeInsets.all(16),
      child: Text(context.l10n.trustedExplained),
    );
    return Scaffold(
      appBar: AppBar(title: Text(context.l10n.trustedDevices)),
      body: devices.isNotEmpty && columns > 1
          ? WideColumns(
              columns: WideColumns.deal(columns, [
                for (final d in devices) Card(child: _DeviceTile(device: d)),
                explained,
              ]),
            )
          : Readable(
              child: devices.isEmpty
                  ? const _Empty()
                  : ListView(
                      padding: const EdgeInsets.symmetric(vertical: 8),
                      children: [
                        for (final (i, d) in devices.indexed) ...[
                          if (i > 0) const Divider(),
                          _DeviceTile(device: d),
                        ],
                        explained,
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
          Text(
            context.l10n.noTrustedDevicesTitle,
            textAlign: TextAlign.center,
            style: theme.textTheme.titleSmall,
          ),
          const SizedBox(height: 4),
          Text(
            context.l10n.noTrustedDevicesBody,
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
    final l10n = context.l10n;
    final details = [
      if (device.nickname != null) l10n.callsItself(device.name),
      l10n.verifiedOn(formatWhen(context, device.verifiedAt)),
      l10n.fingerprintValue(groupFingerprint(device.fingerprint)),
    ].join('\n');
    final entry = ListTile(
      leading: Icon(deviceIcon(device.kind)),
      title: Text(device.displayName),
      subtitle: Text(details, style: theme.textTheme.bodySmall),
      isThreeLine: true,
      trailing: PopupMenuButton<_Action>(
        tooltip: l10n.optionsFor(device.displayName),
        onSelected: (action) => switch (action) {
          _Action.rename => _rename(context, ref),
          _Action.repair => _repair(context, ref),
          _Action.remove => _remove(context, ref),
        },
        itemBuilder: (_) => [
          PopupMenuItem(value: _Action.rename, child: Text(l10n.rename)),
          PopupMenuItem(value: _Action.repair, child: Text(l10n.repair)),
          PopupMenuItem(
            value: _Action.remove,
            child: Text(l10n.removeDevice(device.displayName)),
          ),
        ],
      ),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        entry,
        SwitchListTile(
          key: Key('auto-accept-${device.fingerprint}'),
          // In line with the text above, so that it is clear which device it is about.
          contentPadding: const EdgeInsetsDirectional.only(start: 56, end: 16),
          title: Text(
            l10n.autoAccept,
            semanticsLabel: l10n.autoAcceptFrom(device.displayName),
          ),
          subtitle: Text(
            device.autoAccept ? l10n.autoAcceptOn : l10n.autoAcceptOff,
          ),
          value: device.autoAccept,
          onChanged: (on) => _setAutoAccept(context, ref, on: on),
        ),
      ],
    );
  }

  Future<void> _setAutoAccept(
    BuildContext context,
    WidgetRef ref, {
    required bool on,
  }) async {
    if (on) {
      final l10n = context.l10n;
      final name = device.displayName;
      final sure = await _confirm(
        context,
        title: l10n.autoAcceptTitle(name),
        body: l10n.autoAcceptBody(name),
        action: l10n.acceptAutomatically,
        keep: l10n.keepAsking,
        destructive: false,
      );
      if (!sure || !context.mounted) return;
    }
    await _run(
      context,
      () => ref
          .read(trustedProvider.notifier)
          .setAutoAccept(device.fingerprint, on: on),
    );
    // Files may come while the app is not on screen, and then a notification is all there is to
    // see. Android asks here, where the reason is plain.
    if (on) {
      unawaited(
        ref.read(backgroundHostProvider)?.requestNotificationPermission(),
      );
    }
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
    final l10n = context.l10n;
    final name = device.displayName;
    final ok = await _confirm(
      context,
      title: l10n.removeDeviceTitle(name),
      body: l10n.removeDeviceBody(name),
      action: l10n.removeDevice(name),
    );
    if (!ok || !context.mounted) return;
    await _run(
      context,
      () => ref.read(trustedProvider.notifier).remove(device.fingerprint),
      done: l10n.deviceRemoved(name),
    );
  }

  Future<void> _repair(BuildContext context, WidgetRef ref) async {
    final l10n = context.l10n;
    final name = device.displayName;
    final ok = await _confirm(
      context,
      title: l10n.repairTitle(name),
      body: l10n.repairBody(name),
      action: l10n.repairAction(name),
    );
    if (!ok || !context.mounted) return;
    await _run(
      context,
      () => ref.read(trustedProvider.notifier).remove(device.fingerprint),
      done: l10n.repairNext(name),
    );
  }

  Future<bool> _confirm(
    BuildContext context, {
    required String title,
    required String body,
    required String action,
    String? keep,
    bool destructive = true,
  }) async =>
      await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(title),
          content: SingleChildScrollView(child: Text(body)),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: Text(keep ?? context.l10n.keepTrusting),
            ),
            FilledButton(
              style: destructive
                  ? FilledButton.styleFrom(
                      backgroundColor: Theme.of(context).colorScheme.error,
                      foregroundColor: Theme.of(context).colorScheme.onError,
                    )
                  : null,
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
    final failed = context.l10n.changeNotSaved;
    String? message = done;
    try {
      await change();
    } on Object {
      message = failed;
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
    title: Text(context.l10n.renameDevice(widget.device.displayName)),
    content: TextField(
      controller: _controller,
      autofocus: true,
      maxLength: TrustedDevice.maxNicknameLength,
      onSubmitted: (v) => Navigator.of(context).pop(v),
      decoration: InputDecoration(
        labelText: context.l10n.nickname,
        helperText: context.l10n.nicknameHelp(widget.device.name),
        helperMaxLines: 4,
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.of(context).pop(),
        child: Text(context.l10n.cancel),
      ),
      FilledButton(
        onPressed: () => Navigator.of(context).pop(_controller.text),
        child: Text(context.l10n.saveNickname),
      ),
    ],
  );
}
