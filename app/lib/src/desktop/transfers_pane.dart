import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../format.dart';
import '../l10n.dart';
import '../notices.dart' show wantsToSend;
import '../screens/history_screen.dart';
import '../screens/receive_screen.dart';
import '../screens/transfers_screen.dart';
import '../state/history.dart';
import '../state/incoming.dart';
import '../state/outgoing.dart';
import '../state/settings.dart';
import '../state/trusted.dart';
import '../widgets/common.dart';
import 'wide.dart';

/// What is being sent and received right now with all its numbers, and the latest of what went
/// before. In the place of the banners that narrow windows have.
class TransfersPane extends ConsumerWidget {
  const TransfersPane({required this.fills, super.key});

  /// Whether the pane is as high as the space it gets, with as many past transfers as fit.
  /// Otherwise it is only as high as it needs to be, and shows a few.
  final bool fills;

  static const _few = 5;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final incoming = ref.watch(incomingProvider);
    final history = ref.watch(historyProvider);
    final queue = ref.watch(sendQueueProvider);
    // Those that went to several devices stay together until all of them are done.
    final unfinished = {
      for (final t in queue)
        if (t.needsFiles && t.batch != null) t.batch,
    };
    final keepsHistory = ref.watch(
      settingsProvider.select((s) => s.keepHistory),
    );
    final now = <Widget>[
      if (incoming != null &&
          (incoming.isPrompt ||
              incoming.status == IncomingStatus.receiving ||
              // Nothing else says that it came, if past transfers are not kept.
              !keepsHistory && incoming.isNews))
        _IncomingTile(transfer: incoming),
      // What was sent or cancelled is in the list of past transfers.
      ...transferTiles([
        for (final t in queue)
          if (t.needsFiles || unfinished.contains(t.batch)) t,
      ]),
    ];
    final running = ListView.separated(
      shrinkWrap: true,
      primary: false,
      physics: fills ? null : const NeverScrollableScrollPhysics(),
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
      itemCount: now.length,
      separatorBuilder: (_, _) => const SizedBox(height: 8),
      itemBuilder: (_, i) => now[i],
    );
    final recentHeading = Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
      child: Text(l10n.recentTransfers, style: theme.textTheme.labelLarge),
    );
    final heading = Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 8, 0),
      child: Row(
        children: [
          Expanded(child: PanelHeading(l10n.transfers)),
          // As high as the button, so that the heading stays where it is.
          const SizedBox(height: 40),
          if (history.isNotEmpty)
            TextButton(
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute<void>(builder: (_) => const HistoryScreen()),
              ),
              child: Text(l10n.seeAll(history.length)),
            ),
        ],
      ),
    );
    final Widget body;
    if (fills) {
      body = LayoutBuilder(
        builder: (context, box) => Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            heading,
            if (now.isNotEmpty)
              // Many transfers in line scroll, so that the past ones stay in sight.
              ConstrainedBox(
                constraints: BoxConstraints(
                  maxHeight: history.isEmpty
                      ? (box.maxHeight - withText(context, 56)).clamp(
                          0,
                          double.infinity,
                        )
                      : box.maxHeight * 0.6,
                ),
                child: running,
              ),
            if (history.isNotEmpty) ...[
              if (now.isNotEmpty) recentHeading,
              Expanded(
                child: LayoutBuilder(
                  builder: (context, box) => _Recent(
                    entries: history
                        .take(box.maxHeight ~/ _RecentRow.heightIn(context))
                        .toList(),
                  ),
                ),
              ),
            ] else if (now.isEmpty)
              const Expanded(child: _NothingYet()),
          ],
        ),
      );
    } else {
      body = Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          heading,
          if (now.isNotEmpty) running,
          if (now.isNotEmpty && history.isNotEmpty) recentHeading,
          if (history.isNotEmpty)
            _Recent(entries: history.take(_few).toList())
          else if (now.isEmpty)
            const _NothingYet(),
          const SizedBox(height: 8),
        ],
      );
    }
    return Card(
      margin: EdgeInsets.zero,
      clipBehavior: Clip.antiAlias,
      child: body,
    );
  }
}

class _NothingYet extends ConsumerWidget {
  const _NothingYet();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final keep = ref.watch(settingsProvider.select((s) => s.keepHistory));
    final theme = Theme.of(context);
    final l10n = context.l10n;
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.swap_vert, size: 40, color: theme.colorScheme.outline),
            const SizedBox(height: 12),
            Text(
              l10n.noTransfersTitle,
              textAlign: TextAlign.center,
              style: theme.textTheme.titleSmall,
            ),
            const SizedBox(height: 4),
            Text(
              keep ? l10n.noTransfersBody : l10n.historyOffBody,
              textAlign: TextAlign.center,
              style: theme.textTheme.bodySmall,
            ),
          ],
        ),
      ),
    );
  }
}

class _Recent extends StatelessWidget {
  const _Recent({required this.entries});

  final List<HistoryEntry> entries;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [for (final e in entries) _RecentRow(entry: e)],
  );
}

/// One past transfer in two short lines.
class _RecentRow extends StatelessWidget {
  const _RecentRow({required this.entry});

  final HistoryEntry entry;

  /// Fixed, so that the pane can tell how many fit.
  static double heightIn(BuildContext context) => withText(context, 52);

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = context.l10n;
    final sent = entry.direction == TransferDirection.sent;
    final outcome = OutcomeLook.of(context, entry);
    final details = [
      sent ? l10n.toDevice(entry.peerName) : l10n.fromDevice(entry.peerName),
      if (entry.totalBytes > 0) formatBytes(l10n, entry.totalBytes),
      if (entry.alreadyThere > 0 && !entry.nothingNew)
        l10n.countAlreadyThere(entry.alreadyThere),
      formatWhen(context, entry.time),
    ].join(' · ');
    return SizedBox(
      height: heightIn(context),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: MergeSemantics(
          child: Row(
            spacing: 12,
            children: [
              DirectionIcon(entry: entry),
              Expanded(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      entry.itemsText(l10n),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodyMedium,
                    ),
                    Text(
                      details,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              Tooltip(
                message: outcome.text,
                child: Icon(
                  outcome.icon,
                  size: 20,
                  color: outcome.color,
                  semanticLabel: outcome.text,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The transfer coming in. Opens its page when clicked.
class _IncomingTile extends ConsumerWidget {
  const _IncomingTile({required this.transfer});

  final IncomingTransfer transfer;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = transfer;
    final l10n = context.l10n;
    final name =
        ref.watch(trustedProvider)[t.fingerprint]?.displayName ?? t.senderName;
    final moving =
        t.status == IncomingStatus.receiving &&
        !t.isText &&
        !t.waitingForSender;
    final status = t.isNews
        ? incomingHeadline(l10n, t)
        : t.waitingForSender
        ? l10n.waitingForSender
        : [
            l10n.sizeProgress(
              formatBytes(l10n, t.receivedBytes),
              formatBytes(l10n, t.totalSize),
            ),
            if (t.meter.steadySpeed case final speed?) formatSpeed(l10n, speed),
          ].join(' · ');
    return Card.outlined(
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => ref.read(receiveRouteProvider).show(Navigator.of(context)),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            ListTile(
              leading: Icon(incomingIcon(t)),
              title: Text(
                t.isPrompt
                    ? wantsToSend(l10n, t, name)
                    : t.isText
                    ? l10n.kindText
                    : ItemSummary.ofFiles(t.files).text(l10n),
                maxLines: t.isPrompt ? 3 : 1,
                overflow: TextOverflow.ellipsis,
              ),
              subtitle: t.isPrompt
                  ? null
                  : Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          l10n.fromDevice(name),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        Text(status),
                      ],
                    ),
              trailing: const Icon(Icons.chevron_right),
            ),
            if (t.status == IncomingStatus.receiving)
              SmoothProgress(value: moving ? t.fraction : null),
          ],
        ),
      ),
    );
  }
}
