import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../desktop/wide.dart' show desktopColumns;
import '../format.dart';
import '../l10n.dart';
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
    final l10n = context.l10n;
    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.sendingTitle),
        actions: [
          if (canClear)
            // An icon, because the words would leave no room for the title on a phone.
            IconButton(
              tooltip: l10n.clearFinished,
              icon: const Icon(Icons.playlist_remove),
              onPressed: notifier.clearFinished,
            ),
          const SizedBox(width: 8),
        ],
      ),
      body: Readable(
        maxWidth: desktopColumns(context, ref) > 1 ? 1200 : 640,
        child: queue.isEmpty
            ? const _NothingHere()
            : ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  for (final t in queue)
                    Padding(
                      key: ValueKey(t.id),
                      padding: const EdgeInsets.only(bottom: 8),
                      child: TransferTile(transfer: t),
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
                      label: Text(l10n.tryCountAgain(retriable)),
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
    final l10n = context.l10n;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.upload_file, size: 48),
            const SizedBox(height: 16),
            Text(
              l10n.nothingToSendTitle,
              style: theme.textTheme.titleMedium,
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 4),
            Text(
              l10n.nothingToSendBody,
              style: theme.textTheme.bodyMedium,
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 16),
            FilledButton(
              onPressed: () => Navigator.of(context).pop(),
              child: Text(l10n.chooseDevice),
            ),
          ],
        ),
      ),
    );
  }
}

/// One transfer, with what can be done about it. Opens the details when tapped.
class TransferTile extends ConsumerWidget {
  const TransferTile({required this.transfer, super.key});

  final OutgoingTransfer transfer;

  /// Below this width a button beside the text would squeeze the text, so it goes under it.
  static const _narrow = 448.0;

  @override
  Widget build(BuildContext context, WidgetRef ref) => LayoutBuilder(
    builder: (context, box) => _build(
      context,
      ref,
      narrow: box.maxWidth < MediaQuery.textScalerOf(context).scale(_narrow),
    ),
  );

  Widget _build(BuildContext context, WidgetRef ref, {required bool narrow}) {
    final t = transfer;
    final theme = Theme.of(context);
    final l10n = context.l10n;
    final trusted = ref.watch(trustedProvider)[t.device.fingerprint];
    final name = trusted?.displayName ?? t.device.name;
    final failed = t.status == SendStatus.failed;
    // Text arrives at once, so there is no progress to show.
    final running = t.status == SendStatus.sending && !t.isText;
    final status = running && !t.isReconnecting
        ? [
            l10n.sizeProgress(
              formatBytes(l10n, t.sentBytes),
              formatBytes(l10n, t.totalSize),
            ),
            if (t.meter.steadySpeed case final speed?) formatSpeed(l10n, speed),
          ].join(' · ')
        : failed
        ? failureText(l10n, t)
        : sendStatusText(l10n, t);
    final button = _button(context, ref);
    final below = button != null && narrow;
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
                t.isText
                    ? l10n.kindText
                    : (t.files.isEmpty
                              ? ItemSummary.ofPaths(t.paths)
                              : ItemSummary.ofFiles(t.files))
                          .text(l10n),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              subtitle: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    l10n.toDevice(name),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  // Long enough for the reason a transfer failed; the details have the rest.
                  Text(status, maxLines: 4, overflow: TextOverflow.ellipsis),
                ],
              ),
              isThreeLine: true,
              trailing: below ? null : button ?? _close(context, ref),
            ),
            if (below)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                child: Align(alignment: Alignment.centerRight, child: button),
              ),
            if (running)
              SmoothProgress(value: t.isReconnecting ? null : t.fraction),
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

  /// The next step for this transfer, or null if there is none.
  Widget? _button(BuildContext context, WidgetRef ref) {
    final t = transfer;
    final notifier = ref.read(sendQueueProvider.notifier);
    if (t.status == SendStatus.confirming) {
      return FilledButton(
        onPressed: () => Navigator.of(
          context,
        ).push(MaterialPageRoute<void>(builder: (_) => SendScreen(id: t.id))),
        child: Text(context.l10n.compare),
      );
    }
    if (t.failure == SendFailure.pinRequired) {
      return FilledButton(
        onPressed: () => askPinAndRetry(context, ref, t),
        child: Text(context.l10n.enterPin),
      );
    }
    if (t.canRetry) {
      return FilledButton.tonal(
        onPressed: () => notifier.retry(t.id),
        child: Text(context.l10n.tryAgain),
      );
    }
    return null;
  }

  Widget _close(BuildContext context, WidgetRef ref) {
    final t = transfer;
    final notifier = ref.read(sendQueueProvider.notifier);
    return IconButton(
      tooltip: switch (t) {
        OutgoingTransfer(isQueued: true) => context.l10n.removeFromQueue,
        OutgoingTransfer(isOver: true) => context.l10n.removeFromList,
        _ => context.l10n.cancelTransfer,
      },
      icon: const Icon(Icons.close),
      onPressed: () =>
          t.isOver ? notifier.dismiss(t.id) : notifier.cancel(t.id),
    );
  }
}
