import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../format.dart';
import '../l10n.dart';
import '../screens/history_screen.dart';
import '../state/history.dart';
import '../state/settings.dart';
import '../widgets/common.dart';
import 'wide.dart';

/// The history on a wide window: every transfer on one line, a search, and what it all adds up to.
class HistoryTable extends ConsumerStatefulWidget {
  const HistoryTable({super.key});

  @override
  ConsumerState<HistoryTable> createState() => _HistoryTableState();
}

class _HistoryTableState extends ConsumerState<HistoryTable> {
  final _search = TextEditingController();

  /// Only the ones that went this way, or null for all.
  TransferDirection? _direction;

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  void _showAll() => setState(() {
    _search.clear();
    _direction = null;
  });

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final all = ref.watch(historyProvider);
    final wanted = _search.text.trim().toLowerCase();
    final shown = [
      for (final e in all)
        if ((_direction == null || e.direction == _direction) &&
            (wanted.isEmpty ||
                e.itemsText(l10n).toLowerCase().contains(wanted) ||
                e.peerName.toLowerCase().contains(wanted)))
          e,
    ];
    final table = Card(
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.all(16),
            child: Wrap(
              spacing: 16,
              runSpacing: 12,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                SizedBox(
                  width: withText(context, 320),
                  child: TextField(
                    key: const Key('history-search'),
                    controller: _search,
                    onChanged: (_) => setState(() {}),
                    decoration: InputDecoration(
                      isDense: true,
                      border: const OutlineInputBorder(),
                      prefixIcon: const Icon(Icons.search),
                      labelText: l10n.searchHistory,
                    ),
                  ),
                ),
                SegmentedButton<TransferDirection?>(
                  segments: [
                    ButtonSegment(value: null, label: Text(l10n.filterAll)),
                    ButtonSegment(
                      value: TransferDirection.sent,
                      label: Text(l10n.outcomeSent),
                    ),
                    ButtonSegment(
                      value: TransferDirection.received,
                      label: Text(l10n.outcomeReceived),
                    ),
                  ],
                  selected: {_direction},
                  onSelectionChanged: (picked) =>
                      setState(() => _direction = picked.single),
                ),
              ],
            ),
          ),
          const _HeaderRow(),
          const Divider(height: 1),
          Expanded(
            child: shown.isEmpty
                ? _NoMatch(onShowAll: _showAll)
                : ListView.builder(
                    itemExtent: withText(context, 40),
                    itemCount: shown.length,
                    itemBuilder: (_, i) => _EntryRow(entry: shown[i]),
                  ),
          ),
        ],
      ),
    );
    return FlushCards(
      child: Padding(
        padding: const EdgeInsets.all(wideGap),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: wideGap,
          children: [
            Expanded(child: table),
            if (desktopColumns(context, ref) > 2)
              SizedBox(
                width: withText(context, 300),
                child: SingleChildScrollView(child: _Summary(entries: all)),
              ),
          ],
        ),
      ),
    );
  }
}

/// Lines up the columns of the heading and of every transfer.
class _Cells extends StatelessWidget {
  const _Cells({
    required this.what,
    required this.device,
    required this.files,
    required this.size,
    required this.when,
    required this.result,
    this.icon,
  });

  final Widget? icon;
  final Widget what;
  final Widget device;
  final Widget files;
  final Widget size;
  final Widget when;
  final Widget result;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 16),
    child: Row(
      spacing: 16,
      children: [
        SizedBox(width: 28, child: icon),
        Expanded(flex: 5, child: what),
        Expanded(flex: 2, child: device),
        SizedBox(
          width: withText(context, 48),
          child: Align(alignment: Alignment.centerRight, child: files),
        ),
        SizedBox(
          width: withText(context, 64),
          child: Align(alignment: Alignment.centerRight, child: size),
        ),
        SizedBox(width: withText(context, 156), child: when),
        SizedBox(width: withText(context, 104), child: result),
      ],
    ),
  );
}

class _HeaderRow extends StatelessWidget {
  const _HeaderRow();

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    Widget heading(String text) => Text(
      text,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: theme.textTheme.labelMedium?.copyWith(
        color: theme.colorScheme.onSurfaceVariant,
      ),
    );
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: _Cells(
        what: heading(l10n.deviceNameLabel),
        device: heading(l10n.columnDevice),
        files: heading(l10n.columnFiles),
        size: heading(l10n.columnSize),
        when: heading(l10n.columnWhen),
        result: heading(l10n.columnResult),
      ),
    );
  }
}

class _EntryRow extends StatelessWidget {
  const _EntryRow({required this.entry});

  final HistoryEntry entry;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final quiet = theme.textTheme.bodyMedium?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    final look = OutcomeLook.of(context, entry);
    final name = entry.itemsText(l10n);
    Widget cell(String text) =>
        Text(text, maxLines: 1, overflow: TextOverflow.ellipsis, style: quiet);
    return MergeSemantics(
      child: _Cells(
        icon: DirectionIcon(entry: entry, radius: 14),
        what: Tooltip(
          message: name,
          waitDuration: const Duration(milliseconds: 500),
          excludeFromSemantics: true,
          child: Text(
            name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.bodyMedium,
          ),
        ),
        device: Row(
          spacing: 8,
          children: [
            Icon(
              deviceIcon(entry.peerKind),
              size: 16,
              color: theme.colorScheme.onSurfaceVariant,
            ),
            Expanded(child: cell(entry.peerName)),
          ],
        ),
        files: entry.alreadyThere > 0
            ? Tooltip(
                message: l10n.countAlreadyThere(entry.alreadyThere),
                child: cell('${entry.fileCount}'),
              )
            : cell(entry.fileCount > 0 ? '${entry.fileCount}' : ''),
        size: cell(
          entry.totalBytes > 0 ? formatBytes(l10n, entry.totalBytes) : '',
        ),
        when: cell(formatWhen(context, entry.time)),
        result: Row(
          spacing: 6,
          children: [
            Icon(look.icon, size: 16, color: look.color),
            Expanded(
              child: Text(
                look.text,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodySmall?.copyWith(color: look.color),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _NoMatch extends StatelessWidget {
  const _NoMatch({required this.onShowAll});

  final VoidCallback onShowAll;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.search_off, size: 40, color: theme.colorScheme.outline),
            const SizedBox(height: 12),
            Text(
              context.l10n.nothingMatches,
              textAlign: TextAlign.center,
              style: theme.textTheme.titleSmall,
            ),
            const SizedBox(height: 12),
            OutlinedButton(
              onPressed: onShowAll,
              child: Text(context.l10n.showAllTransfers),
            ),
          ],
        ),
      ),
    );
  }
}

/// How much was sent and received, in all and with each device.
class _Summary extends ConsumerWidget {
  const _Summary({required this.entries});

  final List<HistoryEntry> entries;

  /// The most devices listed, the ones with the most transfers first.
  static const _maxDevices = 8;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final done = [
      for (final e in entries)
        if (e.outcome == TransferOutcome.completed) e,
    ];
    String total(Iterable<HistoryEntry> some) => l10n.totalOf(
      some.length,
      formatBytes(l10n, some.fold(0, (sum, e) => sum + e.totalBytes)),
    );
    final byDevice = <String, List<HistoryEntry>>{};
    for (final e in done) {
      byDevice.putIfAbsent(e.peerName, () => []).add(e);
    }
    final devices = byDevice.entries.toList()
      ..sort((a, b) => b.value.length.compareTo(a.value.length));
    final retention = ref.watch(
      settingsProvider.select((s) => s.historyRetention),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: wideGap,
      children: [
        Panel(
          title: l10n.totals,
          children: [
            Fact(
              label: l10n.outcomeSent,
              value: total(
                done.where((e) => e.direction == TransferDirection.sent),
              ),
            ),
            Fact(
              label: l10n.outcomeReceived,
              value: total(
                done.where((e) => e.direction == TransferDirection.received),
              ),
            ),
            Fact(
              label: l10n.notCompleted,
              value: l10n.transferCount(entries.length - done.length),
            ),
          ],
        ),
        if (devices.isNotEmpty)
          Panel(
            title: l10n.byDevice,
            children: [
              for (final MapEntry(key: name, value: some) in devices.take(
                _maxDevices,
              ))
                Fact(label: name, value: total(some)),
            ],
          ),
        Panel(
          title: l10n.whatIsKept,
          children: [
            Text(
              l10n.keepTransferHistoryHelp,
              style: Theme.of(context).textTheme.bodySmall,
            ),
            Fact(
              label: l10n.keepEntriesFor,
              value: switch (retention) {
                HistoryRetention.forever => l10n.keepForever,
                HistoryRetention.month => l10n.keepDays(30),
                HistoryRetention.week => l10n.keepDays(7),
              },
            ),
          ],
        ),
      ],
    );
  }
}
