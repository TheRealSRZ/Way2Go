import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../format.dart';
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
        title: const Text('History'),
        actions: [
          IconButton(
            tooltip: 'Clear history',
            icon: const Icon(Icons.delete_outline),
            onPressed: entries.isEmpty
                ? null
                : () => confirmClearHistory(context, ref),
          ),
        ],
      ),
      body: Readable(
        child: entries.isEmpty
            ? _Empty(keep: keep)
            : ListView.builder(
                padding: const EdgeInsets.symmetric(vertical: 8),
                itemCount: entries.length,
                itemBuilder: (context, i) => _EntryTile(entry: entries[i]),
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
    return Padding(
      padding: const EdgeInsets.all(32),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.history, size: 40, color: theme.colorScheme.outline),
          const SizedBox(height: 12),
          Text('No transfers yet', style: theme.textTheme.titleSmall),
          const SizedBox(height: 4),
          Text(
            keep
                ? 'Files and folders you send or receive are listed here.'
                : 'History is turned off. Turn it on in Settings to list '
                      'transfers here.',
            textAlign: TextAlign.center,
            style: theme.textTheme.bodySmall,
          ),
          if (!keep) ...[
            const SizedBox(height: 12),
            OutlinedButton.icon(
              icon: const Icon(Icons.settings_outlined),
              label: const Text('Open settings'),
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
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final sent = entry.direction == TransferDirection.sent;
    final ok =
        entry.outcome == TransferOutcome.completed ||
        entry.outcome == TransferOutcome.partial;
    final details = [
      '${sent ? 'To' : 'From'} ${entry.peerName}',
      if (entry.fileCount > 0)
        entry.fileCount == 1 ? '1 file' : '${entry.fileCount} files',
      if (entry.totalBytes > 0) formatBytes(entry.totalBytes),
      formatWhen(context, entry.time),
    ].join(' · ');
    return ListTile(
      leading: CircleAvatar(
        backgroundColor: ok
            ? colors.primaryContainer
            : colors.surfaceContainerHighest,
        foregroundColor: ok
            ? colors.onPrimaryContainer
            : colors.onSurfaceVariant,
        child: Icon(sent ? Icons.upload : Icons.download),
      ),
      title: Text(entry.label, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: Text(details),
      trailing: _OutcomeLabel(entry: entry),
    );
  }
}

class _OutcomeLabel extends StatelessWidget {
  const _OutcomeLabel({required this.entry});

  final HistoryEntry entry;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final sent = entry.direction == TransferDirection.sent;
    final (text, icon, color) = switch (entry.outcome) {
      TransferOutcome.completed => (
        sent ? 'Sent' : 'Received',
        Icons.check_circle,
        colors.primary,
      ),
      TransferOutcome.partial => (
        'Incomplete',
        Icons.error_outline,
        colors.tertiary,
      ),
      TransferOutcome.declined => (
        'Declined',
        Icons.block,
        colors.onSurfaceVariant,
      ),
      TransferOutcome.cancelled => (
        'Cancelled',
        Icons.cancel_outlined,
        colors.onSurfaceVariant,
      ),
      TransferOutcome.failed => ('Failed', Icons.error_outline, colors.error),
    };
    return Column(
      mainAxisAlignment: MainAxisAlignment.center,
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        Icon(icon, size: 20, color: color),
        const SizedBox(height: 2),
        Text(text, style: theme.textTheme.labelSmall?.copyWith(color: color)),
      ],
    );
  }
}

/// "Today, 2:05 PM", "Yesterday, 9:12 AM", "Dec 3, 6:40 PM" or "Dec 3, 2025, 6:40 PM", in
/// the device's language.
String formatWhen(BuildContext context, DateTime time, {DateTime? now}) {
  final l10n = MaterialLocalizations.of(context);
  final clock = l10n.formatTimeOfDay(
    TimeOfDay.fromDateTime(time),
    alwaysUse24HourFormat: MediaQuery.alwaysUse24HourFormatOf(context),
  );
  final today = DateUtils.dateOnly(now ?? DateTime.now());
  final day = DateUtils.dateOnly(time);
  final String date;
  if (day == today) {
    date = 'Today';
  } else if (day == today.subtract(const Duration(days: 1))) {
    date = 'Yesterday';
  } else if (day.year == today.year) {
    date = l10n.formatShortMonthDay(time);
  } else {
    date = l10n.formatShortDate(time);
  }
  return '$date, $clock';
}
