import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../format.dart';
import '../json_store.dart';
import '../rust/api/types.dart';
import 'incoming.dart';
import 'outgoing.dart';
import 'settings.dart';

/// Which way a transfer went.
enum TransferDirection { sent, received }

/// How a transfer ended.
enum TransferOutcome {
  /// Every file arrived.
  completed,

  /// Some files arrived and some failed.
  partial,

  /// The receiver said no or did not answer.
  declined,

  /// Cancelled on either side.
  cancelled,

  /// Nothing arrived.
  failed,
}

/// One finished transfer, as the history page shows it.
///
/// Kept deliberately small: no file paths, addresses or fingerprints. Only the name of the
/// first file or folder, how many there were, their total size, the other device's name and
/// how it ended.
@immutable
class HistoryEntry {
  const HistoryEntry({
    required this.time,
    required this.direction,
    required this.peerName,
    required this.peerKind,
    required this.label,
    required this.fileCount,
    required this.totalBytes,
    required this.outcome,
  });

  final DateTime time;
  final TransferDirection direction;

  /// The other device's name.
  final String peerName;
  final DeviceKind peerKind;

  /// The first file or folder, with "and N more" if there were others.
  final String label;
  final int fileCount;
  final int totalBytes;
  final TransferOutcome outcome;

  Map<String, Object?> toJson() => {
    't': time.toUtc().toIso8601String(),
    'dir': direction.name,
    'peer': peerName,
    'kind': peerKind.name,
    'label': label,
    'files': fileCount,
    'bytes': totalBytes,
    'outcome': outcome.name,
  };

  /// Reads one saved entry; null if it is damaged.
  static HistoryEntry? fromJson(Object? json) {
    if (json is! Map) return null;
    final time = DateTime.tryParse('${json['t']}');
    final direction = _byName(TransferDirection.values, json['dir']);
    final outcome = _byName(TransferOutcome.values, json['outcome']);
    final kind = _byName(DeviceKind.values, json['kind']) ?? DeviceKind.desktop;
    final files = json['files'];
    final bytes = json['bytes'];
    if (time == null || direction == null || outcome == null) return null;
    return HistoryEntry(
      time: time.toLocal(),
      direction: direction,
      peerName: '${json['peer'] ?? ''}',
      peerKind: kind,
      label: '${json['label'] ?? ''}',
      fileCount: files is int ? files : 0,
      totalBytes: bytes is int ? bytes : 0,
      outcome: outcome,
    );
  }

  static T? _byName<T extends Enum>(List<T> values, Object? name) {
    for (final v in values) {
      if (v.name == name) return v;
    }
    return null;
  }
}

/// Describes what was sent without listing it: "Holiday" or "report.pdf and 2 more".
String describeItems(List<TransferFile> files) {
  final tops = <String>[];
  for (final f in files) {
    final folder = f.folder;
    final top = folder != null && folder.isNotEmpty
        ? folder
              .split('/')
              .firstWhere((s) => s.isNotEmpty, orElse: () => f.name)
        : f.name;
    if (!tops.contains(top)) tops.add(top);
  }
  if (tops.isEmpty) return 'Nothing';
  if (tops.length == 1) return tops.first;
  return '${tops.first} and ${tops.length - 1} more';
}

/// The same for paths picked on this device, before the file list is known.
String describePaths(List<String> paths) {
  final names = [for (final p in paths) baseName(p)];
  if (names.isEmpty) return 'Nothing';
  if (names.length == 1) return names.first;
  return '${names.first} and ${names.length - 1} more';
}

/// Where the history is saved. Overridden in `main` and in tests.
final historyStoreProvider = Provider<JsonStore>((ref) => MemoryJsonStore());

/// The history the app started with, newest first. Overridden in `main` and in tests.
final initialHistoryProvider = Provider<List<HistoryEntry>>((ref) => const []);

/// Reads the saved history, newest first.
Future<List<HistoryEntry>> loadHistory(JsonStore store) async {
  final json = await store.read();
  if (json is! List) return const [];
  return [for (final item in json) ?HistoryEntry.fromJson(item)];
}

/// The current time. Tests override it.
final clockProvider = Provider<DateTime Function()>((ref) => DateTime.now);

/// Past transfers, newest first. Adds an entry whenever a transfer on this device ends, and
/// drops entries older than the user's [HistoryRetention].
class HistoryNotifier extends Notifier<List<HistoryEntry>> {
  /// The most entries kept; older ones drop off.
  static const limit = 200;

  /// The latest attempt to send that has its entry. Attempts end one after another.
  int _lastSend = 0;

  /// Incoming sessions that have their entry.
  final Set<String> _recorded = {};

  @override
  List<HistoryEntry> build() {
    ref.listen(
      settingsProvider.select((s) => s.historyRetention),
      (_, _) => prune(),
    );
    ref.listen(sendQueueProvider, (_, next) {
      for (final t in next) {
        if (!t.isOver || t.run <= _lastSend) continue;
        _lastSend = t.run;
        final entry = _fromOutgoing(t);
        if (entry != null) add(entry);
      }
    });
    ref.listen(incomingProvider, (previous, next) {
      for (final t in [next?.paused, next]) {
        // Without files it never got as far as an offer.
        if (t == null || t.files.isEmpty) continue;
        if (t.status != IncomingStatus.finished &&
            t.status != IncomingStatus.cancelled) {
          continue;
        }
        if (!_recorded.add(t.session)) continue;
        add(
          _fromIncoming(
            t,
            wasAsking:
                previous?.session == t.session &&
                previous?.status == IncomingStatus.asking,
          ),
        );
      }
    });
    final initial = ref.watch(initialHistoryProvider);
    final pruned = _pruned(initial);
    if (pruned.length != initial.length) _save(pruned);
    return pruned;
  }

  /// Adds an entry, if the user keeps history.
  void add(HistoryEntry entry) {
    if (!ref.read(settingsProvider).keepHistory) return;
    _replace(_pruned([entry, ...state]));
  }

  /// Forgets every entry.
  void clear() => _replace(const []);

  /// Drops entries that have aged past the retention period, for an app left open for days.
  void prune() {
    final pruned = _pruned(state);
    if (pruned.length != state.length) _replace(pruned);
  }

  /// Entries within the retention period and the size limit.
  List<HistoryEntry> _pruned(List<HistoryEntry> entries) {
    final keep = ref.read(settingsProvider).historyRetention.keep;
    final cutoff = keep == null
        ? null
        : ref.read(clockProvider)().subtract(keep);
    return [
      for (final e in entries)
        if (cutoff == null || e.time.isAfter(cutoff)) e,
    ].take(limit).toList();
  }

  void _replace(List<HistoryEntry> next) {
    state = next;
    _save(next);
  }

  void _save(List<HistoryEntry> entries) {
    ref.read(historyStoreProvider).write([
      for (final e in entries) e.toJson(),
    ]).ignore();
  }

  HistoryEntry? _fromOutgoing(OutgoingTransfer t) {
    final TransferOutcome outcome;
    switch (t.status) {
      case SendStatus.done:
        outcome = TransferOutcome.completed;
      case SendStatus.cancelled:
        outcome = TransferOutcome.cancelled;
      case SendStatus.failed:
        switch (t.failure) {
          // The send screen asks for the PIN and tries again; that try gets the entry.
          case SendFailure.pinRequired:
          // Nothing was attempted.
          case SendFailure.ownDevice:
            return null;
          case SendFailure.declined:
            outcome = TransferOutcome.declined;
          default:
            outcome = TransferOutcome.failed;
        }
      default:
        return null;
    }
    return HistoryEntry(
      time: ref.read(clockProvider)(),
      direction: TransferDirection.sent,
      peerName: t.device.name,
      peerKind: t.device.kind,
      label: t.files.isEmpty ? describePaths(t.paths) : describeItems(t.files),
      fileCount: t.files.isEmpty ? t.paths.length : t.files.length,
      totalBytes: t.totalSize,
      outcome: outcome,
    );
  }

  HistoryEntry _fromIncoming(IncomingTransfer t, {required bool wasAsking}) {
    final TransferOutcome outcome;
    if (t.status == IncomingStatus.finished) {
      outcome = t.failed.isEmpty
          ? TransferOutcome.completed
          : t.saved.isEmpty
          ? TransferOutcome.failed
          : TransferOutcome.partial;
    } else if (wasAsking && !t.cancelledByPeer) {
      outcome = TransferOutcome.declined;
    } else {
      outcome = TransferOutcome.cancelled;
    }
    return HistoryEntry(
      time: ref.read(clockProvider)(),
      direction: TransferDirection.received,
      peerName: t.senderName,
      peerKind: t.senderKind,
      label: describeItems(t.files),
      fileCount: t.files.length,
      totalBytes: t.totalSize,
      outcome: outcome,
    );
  }
}

final historyProvider = NotifierProvider<HistoryNotifier, List<HistoryEntry>>(
  HistoryNotifier.new,
);
