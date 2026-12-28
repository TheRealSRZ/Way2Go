import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart' show DateFormat;
import 'package:material_ui/material_ui.dart';

import '../desktop/history_table.dart';
import '../desktop/wide.dart' show desktopColumns;
import '../format.dart';
import '../l10n.dart';
import '../state/history.dart';
import '../state/settings.dart';
import '../widgets/common.dart';
import 'settings_screen.dart';

/// Past transfers on this device, newest first.
class HistoryScreen extends ConsumerStatefulWidget {
  const HistoryScreen({super.key});

  @override
  ConsumerState<HistoryScreen> createState() => _HistoryScreenState();
}

class _HistoryScreenState extends ConsumerState<HistoryScreen> {
  @override
  void initState() {
    super.initState();
    // Entries may have aged out since the app opened.
    Future.microtask(() => ref.read(historyProvider.notifier).prune());
  }

  @override
  Widget build(BuildContext context) {
    final entries = ref.watch(historyProvider);
    final keep = ref.watch(settingsProvider.select((s) => s.keepHistory));
    return Scaffold(
      appBar: AppBar(
        title: Text(context.l10n.history),
        actions: [
          IconButton(
            tooltip: context.l10n.clearHistory,
            icon: const Icon(Icons.delete_outline),
            onPressed: entries.isEmpty
                ? null
                : () => confirmClearHistory(context, ref),
          ),
        ],
      ),
      body: entries.isNotEmpty && desktopColumns(context, ref) > 1
          ? const HistoryTable()
          : Readable(
              child: entries.isEmpty
                  ? _Empty(keep: keep)
                  : ListView.builder(
                      padding: const EdgeInsets.symmetric(vertical: 8),
                      itemCount: entries.length,
                      itemBuilder: (context, i) =>
                          _EntryTile(entry: entries[i]),
                    ),
            ),
    );
  }
}

class _Empty extends StatelessWidget {
  const _Empty({required this.keep});

  final bool keep;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = context.l10n;
    return Padding(
      padding: const EdgeInsets.all(32),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.history, size: 40, color: theme.colorScheme.outline),
          const SizedBox(height: 12),
          Text(l10n.noTransfersTitle, style: theme.textTheme.titleSmall),
          const SizedBox(height: 4),
          Text(
            keep ? l10n.noTransfersBody : l10n.historyOffBody,
            textAlign: TextAlign.center,
            style: theme.textTheme.bodySmall,
          ),
          if (!keep) ...[
            const SizedBox(height: 12),
            OutlinedButton.icon(
              icon: const Icon(Icons.settings_outlined),
              label: Text(l10n.openSettings),
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute<void>(builder: (_) => const SettingsScreen()),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _EntryTile extends StatelessWidget {
  const _EntryTile({required this.entry});

  final HistoryEntry entry;

  @override
  Widget build(BuildContext context) {
    final sent = entry.direction == TransferDirection.sent;
    final l10n = context.l10n;
    final details = [
      sent ? l10n.toDevice(entry.peerName) : l10n.fromDevice(entry.peerName),
      if (entry.fileCount > 0) l10n.fileCount(entry.fileCount),
      if (entry.alreadyThere > 0 && !entry.nothingNew)
        l10n.countAlreadyThere(entry.alreadyThere),
      if (entry.totalBytes > 0) formatBytes(l10n, entry.totalBytes),
      formatWhen(context, entry.time),
    ].join(' · ');
    return ListTile(
      leading: DirectionIcon(entry: entry, radius: 20),
      title: Text(
        entry.itemsText(l10n),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      subtitle: Text(details),
      trailing: _OutcomeLabel(entry: entry),
    );
  }
}

/// Which way a transfer went, in a circle that is brighter if something arrived.
class DirectionIcon extends StatelessWidget {
  const DirectionIcon({required this.entry, this.radius = 16, super.key});

  final HistoryEntry entry;
  final double radius;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final ok =
        entry.outcome == TransferOutcome.completed ||
        entry.outcome == TransferOutcome.partial;
    return CircleAvatar(
      radius: radius,
      backgroundColor: ok
          ? colors.primaryContainer
          : colors.surfaceContainerHighest,
      foregroundColor: ok ? colors.onPrimaryContainer : colors.onSurfaceVariant,
      child: Icon(
        entry.direction == TransferDirection.sent
            ? Icons.upload
            : Icons.download,
        size: radius * 1.2,
      ),
    );
  }
}

/// How a transfer ended: a word, an icon and their colour.
class OutcomeLook {
  const OutcomeLook(this.text, this.icon, this.color);

  factory OutcomeLook.of(BuildContext context, HistoryEntry entry) {
    final colors = Theme.of(context).colorScheme;
    final l10n = context.l10n;
    return switch (entry.outcome) {
      TransferOutcome.completed when entry.nothingNew => OutcomeLook(
        l10n.outcomeAlreadyThere,
        Icons.check_circle,
        colors.primary,
      ),
      TransferOutcome.completed => OutcomeLook(
        entry.direction == TransferDirection.sent
            ? l10n.outcomeSent
            : l10n.outcomeReceived,
        Icons.check_circle,
        colors.primary,
      ),
      TransferOutcome.partial => OutcomeLook(
        l10n.outcomeIncomplete,
        Icons.error_outline,
        colors.tertiary,
      ),
      TransferOutcome.declined => OutcomeLook(
        l10n.outcomeDeclined,
        Icons.block,
        colors.onSurfaceVariant,
      ),
      TransferOutcome.cancelled => OutcomeLook(
        l10n.outcomeCancelled,
        Icons.cancel_outlined,
        colors.onSurfaceVariant,
      ),
      TransferOutcome.failed => OutcomeLook(
        l10n.outcomeFailed,
        Icons.error_outline,
        colors.error,
      ),
    };
  }

  final String text;
  final IconData icon;
  final Color color;
}

class _OutcomeLabel extends StatelessWidget {
  const _OutcomeLabel({required this.entry});

  final HistoryEntry entry;

  @override
  Widget build(BuildContext context) {
    final look = OutcomeLook.of(context, entry);
    return Column(
      mainAxisAlignment: MainAxisAlignment.center,
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        Icon(look.icon, size: 20, color: look.color),
        const SizedBox(height: 2),
        Text(
          look.text,
          style: Theme.of(context).textTheme.labelSmall
              ?.copyWith(color: look.color),
        ),
      ],
    );
  }
}

/// "Today, 2:05 PM", "Yesterday, 9:12 AM", "Dec 3, 6:40 PM" or "Dec 3, 2025, 6:40 PM", in
/// the app's language and with the 12 or 24 hour clock of the device.
String formatWhen(BuildContext context, DateTime time, {DateTime? now}) {
  final l10n = context.l10n;
  final dates = MaterialLocalizations.of(context);
  // Not the clock of MaterialLocalizations, which has "P/M" for the Malay "PTG".
  final locale = Localizations.localeOf(context).toString();
  final format = MediaQuery.alwaysUse24HourFormatOf(context)
      ? 'HH:mm'
      // Chinese says the half of the day first: 下午6:40.
      : l10n.localeName == 'zh'
      ? 'ah:mm'
      : 'h:mm a';
  final clock = DateFormat(
    format,
    DateFormat.localeExists(locale) ? locale : l10n.localeName,
  ).format(time);
  final today = DateUtils.dateOnly(now ?? DateTime.now());
  final day = DateUtils.dateOnly(time);
  if (day == today) return l10n.today(clock);
  if (day == DateUtils.addDaysToDate(today, -1)) return l10n.yesterday(clock);
  return l10n.dateAndTime(
    day.year == today.year
        ? dates.formatShortMonthDay(time)
        : dates.formatShortDate(time),
    clock,
  );
}
