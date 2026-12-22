import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../format.dart';
import '../rust/api/types.dart';
import '../state/history.dart';
import '../state/outgoing.dart';
import '../state/trusted.dart';
import '../widgets/common.dart';
import 'send_screen.dart';

/// Every outgoing transfer: the one running, those in line, and those that ended.
class TransfersScreen extends ConsumerWidget {
  const TransfersScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final queue = ref.watch(sendQueueProvider);
    final notifier = ref.read(sendQueueProvider.notifier);
    final canClear = queue.any(
      (t) => t.isOver && t.status != SendStatus.failed,
    );
    final retriable = queue.where((t) => t.canRetry).length;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Sending'),
        actions: [
          if (canClear)
            TextButton(
              onPressed: notifier.clearFinished,
              child: const Text('Clear finished'),
            ),
          const SizedBox(width: 8),
        ],
      ),
      body: Readable(
        child: queue.isEmpty
            ? const _NothingHere()
            : ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  for (final t in queue)
                    Padding(
                      key: ValueKey(t.id),
                      padding: const EdgeInsets.only(bottom: 8),
                      child: _TransferTile(transfer: t),
                    ),
                ],
              ),
      ),
      bottomNavigationBar: retriable < 2
          ? null
          : SafeArea(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    FilledButton.icon(
                      icon: const Icon(Icons.refresh),
                      label: Text('Try $retriable again'),
                      onPressed: notifier.retryAll,
                    ),
                  ],
                ),
              ),
            ),
    );
  }
}

class _NothingHere extends StatelessWidget {
  const _NothingHere();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.upload_file, size: 48),
            const SizedBox(height: 16),
            Text('Nothing to send', style: theme.textTheme.titleMedium),
            const SizedBox(height: 4),
            Text(
              'Pick a device on the home screen. If a transfer is already '
              'running, the next one waits here for its turn.',
              style: theme.textTheme.bodyMedium,
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 16),
            FilledButton(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('Choose a device'),
            ),
          ],
        ),
      ),
    );
  }
}

/// One transfer, with what can be done about it. Opens the details when tapped.
class _TransferTile extends ConsumerWidget {
  const _TransferTile({required this.transfer});

  final OutgoingTransfer transfer;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = transfer;
    final theme = Theme.of(context);
    final trusted = ref.watch(trustedProvider)[t.device.fingerprint];
    final name = trusted?.displayName ?? t.device.name;
    final failed = t.status == SendStatus.failed;
    final running = t.status == SendStatus.sending;
    final status = running && !t.isReconnecting
        ? [
            '${formatBytes(t.sentBytes)} of ${formatBytes(t.totalSize)}',
            if (t.meter.bytesPerSecond case final speed?) formatSpeed(speed),
          ].join(' · ')
        : failed
        ? failureText(t)
        : sendStatusText(t);
    return Card.outlined(
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => Navigator.of(
          context,
        ).push(MaterialPageRoute<void>(builder: (_) => SendScreen(id: t.id))),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            ListTile(
              leading: Icon(
                _icon(t),
                color: failed ? theme.colorScheme.error : null,
              ),
              title: Text(
                t.files.isEmpty
                    ? describePaths(t.paths)
                    : describeItems(t.files),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              subtitle: Text(
                'To $name\n$status',
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
              ),
              isThreeLine: true,
              trailing: _action(context, ref),
            ),
            if (running)
              LinearProgressIndicator(
                value: t.isReconnecting ? null : t.fraction,
              ),
          ],
        ),
      ),
    );
  }

  static IconData _icon(OutgoingTransfer t) => switch (t.status) {
    SendStatus.queued => Icons.schedule,
    SendStatus.confirming => Icons.pin_outlined,
    SendStatus.preparing ||
    SendStatus.connecting ||
    SendStatus.waiting ||
    SendStatus.sending => Icons.upload,
    SendStatus.done => Icons.check_circle_outline,
    SendStatus.cancelled => Icons.cancel_outlined,
    SendStatus.failed => Icons.error_outline,
  };

  Widget _action(BuildContext context, WidgetRef ref) {
    final t = transfer;
    final notifier = ref.read(sendQueueProvider.notifier);
    if (t.status == SendStatus.confirming) {
      return FilledButton(
        onPressed: () => Navigator.of(
          context,
        ).push(MaterialPageRoute<void>(builder: (_) => SendScreen(id: t.id))),
        child: const Text('Compare'),
      );
    }
    if (t.failure == SendFailure.pinRequired) {
      return FilledButton(
        onPressed: () => askPinAndRetry(context, ref, t),
        child: const Text('Enter PIN'),
      );
    }
    if (t.canRetry) {
      return FilledButton.tonal(
        onPressed: () => notifier.retry(t.id),
        child: const Text('Try again'),
      );
    }
    return IconButton(
      tooltip: switch (t) {
        OutgoingTransfer(isQueued: true) => 'Remove from queue',
        OutgoingTransfer(isOver: true) => 'Remove from list',
        _ => 'Cancel transfer',
      },
      icon: const Icon(Icons.close),
      onPressed: () =>
          t.isOver ? notifier.dismiss(t.id) : notifier.cancel(t.id),
    );
  }
}
