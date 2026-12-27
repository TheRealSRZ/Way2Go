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
import 'send_group_screen.dart';
import 'send_screen.dart';

/// Every outgoing transfer: those running, those in line, and those that ended.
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
                  for (final tile in transferTiles(queue))
                    Padding(
                      key: tile.key,
                      padding: const EdgeInsets.only(bottom: 8),
                      child: tile,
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

/// A tile for each transfer in `queue`, and one for all that were started together.
List<Widget> transferTiles(List<OutgoingTransfer> queue) {
  final batches = <int>{};
  return [
    for (final t in queue)
      if (t.batch case final batch?) ...[
        if (batches.add(batch))
          GroupTransferCard(
            key: ValueKey(('batch', batch)),
            group: TransferGroup.ofBatch(queue, batch),
          ),
      ] else
        TransferTile(key: ValueKey(t.id), transfer: t),
  ];
}

/// Opens the page about `queue`: about its one transfer, or the ones that were started together, or
/// else the list.
void openTransfers(BuildContext context, List<OutgoingTransfer> queue) {
  final batch = queue.first.batch;
  final Widget screen;
  if (queue.length == 1) {
    screen = SendScreen(id: queue.single.id);
  } else if (batch != null && queue.every((t) => t.batch == batch)) {
    screen = SendGroupScreen(batch: batch);
  } else {
    screen = const TransfersScreen();
  }
  Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => screen));
}

/// What `t` sends, in a few words.
String sentItems(AppLocalizations l10n, OutgoingTransfer t) => t.isText
    ? l10n.kindText
    : (t.files.isEmpty
              ? ItemSummary.ofPaths(t.paths)
              : ItemSummary.ofFiles(t.files))
          .text(l10n);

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
    final status = _status(l10n, t);
    final button = _nextStep(context, ref, t);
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
                sentItems(l10n, t),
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
              trailing: below ? null : button ?? _close(context, ref, t),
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
}

IconData _icon(OutgoingTransfer t) => switch (t.status) {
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
Widget? _nextStep(BuildContext context, WidgetRef ref, OutgoingTransfer t) {
  final notifier = ref.read(sendQueueProvider.notifier);
  if (t.status == SendStatus.confirming) {
    return FilledButton(
      onPressed: () => Navigator.of(context).push(
        MaterialPageRoute<void>(
          // There the next device's code takes the place of this one.
          builder: (_) => switch (t.batch) {
            null => SendScreen(id: t.id),
            final batch => SendGroupScreen(batch: batch),
          },
        ),
      ),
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

Widget _close(BuildContext context, WidgetRef ref, OutgoingTransfer t) {
  final notifier = ref.read(sendQueueProvider.notifier);
  return IconButton(
    tooltip: switch (t) {
      OutgoingTransfer(isQueued: true) => context.l10n.removeFromQueue,
      OutgoingTransfer(isOver: true) => context.l10n.removeFromList,
      _ => context.l10n.cancelTransfer,
    },
    icon: const Icon(Icons.close),
    onPressed: () => t.isOver ? notifier.dismiss(t.id) : notifier.cancel(t.id),
  );
}

/// Where `t` stands: how far it is while files move, or why it failed.
String _status(AppLocalizations l10n, OutgoingTransfer t) {
  if (t.status == SendStatus.failed) return failureText(l10n, t);
  if (t.status != SendStatus.sending || t.isText || t.isReconnecting) {
    return sendStatusText(l10n, t);
  }
  return [
    l10n.sizeProgress(
      formatBytes(l10n, t.sentBytes),
      formatBytes(l10n, t.totalSize),
    ),
    if (t.meter.steadySpeed case final speed?) formatSpeed(l10n, speed),
  ].join(' · ');
}

/// The same files or text for several devices, with how each of them is doing.
class GroupTransferCard extends ConsumerWidget {
  const GroupTransferCard({required this.group, super.key});

  final TransferGroup group;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final notifier = ref.read(sendQueueProvider.notifier);
    final l10n = context.l10n;
    final transfers = group.transfers;
    final batch = transfers.first.batch!;
    return Card.outlined(
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ListTile(
            leading: const Icon(Icons.devices),
            title: Text(
              sentItems(l10n, transfers.first),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            subtitle: Text(l10n.sentToSome(group.sent, transfers.length)),
            trailing: IconButton(
              tooltip: group.isOver ? l10n.removeFromList : l10n.cancelAll,
              icon: const Icon(Icons.close),
              onPressed: () => group.isOver
                  ? notifier.dismissBatch(batch)
                  : notifier.cancelBatch(batch),
            ),
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => SendGroupScreen(batch: batch),
              ),
            ),
          ),
          if (group.percent case final percent? when !group.isOver)
            SmoothProgress(value: percent / 100)
          else
            const Divider(height: 1),
          for (final t in transfers)
            GroupTransferRow(key: ValueKey(t.id), transfer: t),
          if (group.retriable > 1)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
              child: Align(
                alignment: Alignment.centerRight,
                child: FilledButton.tonal(
                  onPressed: () => notifier.retryBatch(batch),
                  child: Text(l10n.tryCountAgain(group.retriable)),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// One device among several that get the same. Opens the details when tapped.
class GroupTransferRow extends ConsumerWidget {
  const GroupTransferRow({
    required this.transfer,
    this.codeShown = false,
    super.key,
  });

  final OutgoingTransfer transfer;

  /// Whether the code to compare is on the same page already.
  final bool codeShown;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = transfer;
    final theme = Theme.of(context);
    final trusted = ref.watch(trustedProvider)[t.device.fingerprint];
    final failed = t.status == SendStatus.failed;
    final button = codeShown && t.status == SendStatus.confirming
        ? null
        : _nextStep(context, ref, t);
    return LayoutBuilder(
      builder: (context, box) {
        final below =
            button != null &&
            box.maxWidth <
                MediaQuery.textScalerOf(context).scale(TransferTile._narrow);
        return InkWell(
          onTap: () => Navigator.of(
            context,
          ).push(MaterialPageRoute<void>(builder: (_) => SendScreen(id: t.id))),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              ListTile(
                dense: true,
                leading: Icon(
                  _icon(t),
                  color: failed
                      ? theme.colorScheme.error
                      : t.status == SendStatus.done
                      ? theme.colorScheme.primary
                      : null,
                ),
                title: Text(
                  trusted?.displayName ?? t.device.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                subtitle: Text(
                  _status(context.l10n, t),
                  maxLines: 4,
                  overflow: TextOverflow.ellipsis,
                ),
                trailing: below
                    ? null
                    : button ?? (t.isOver ? null : _close(context, ref, t)),
              ),
              if (below)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                  child: Align(alignment: Alignment.centerRight, child: button),
                ),
              if (t.status == SendStatus.sending && !t.isText)
                SmoothProgress(value: t.isReconnecting ? null : t.fraction),
            ],
          ),
        );
      },
    );
  }
}
