import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../format.dart';
import '../json_store.dart';
import '../l10n.dart';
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
/// how it ended. Of text it only says that it was text, not even how long: it may be a password.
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
    this.more = 0,
    this.alreadyThere = 0,
    this.isText = false,
  });

  final DateTime time;
  final TransferDirection direction;

  /// The other device's name.
  final String peerName;
  final DeviceKind peerKind;

  /// The first file or folder.
  final String label;

  /// How many other files and folders there were. Kept as a number, so the page can say it in
  /// whatever language the app shows.
  final int more;
  final int fileCount;

  /// How many of the files the receiving device had already.
  final int alreadyThere;
  final int totalBytes;
  final TransferOutcome outcome;

  /// Whether this was text rather than files.
  final bool isText;

  ItemSummary get items => ItemSummary(label, more);

  /// Whether the receiving device had every file already, so that nothing changed there.
  bool get nothingNew => fileCount > 0 && alreadyThere >= fileCount;

  /// What was transferred, for a list.
  String itemsText(AppLocalizations l10n) =>
      isText ? l10n.kindText : items.text(l10n);

  Map<String, Object?> toJson() => {
    't': time.toUtc().toIso8601String(),
    'dir': direction.name,
    'peer': peerName,
    'kind': peerKind.name,
    'label': label,
    if (more > 0) 'more': more,
    'files': fileCount,
    if (alreadyThere > 0) 'there': alreadyThere,
    'bytes': totalBytes,
    if (isText) 'text': true,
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
    final there = json['there'];
    final bytes = json['bytes'];
    if (time == null || direction == null || outcome == null) return null;
    var label = '${json['label'] ?? ''}';
    var more = json['more'];
    // Up to version 0.2 the label itself said "Trip and 3 more".
    final old = more == null ? _oldLabel.firstMatch(label) : null;
    if (old != null) {
      label = old.group(1)!;
      more = int.parse(old.group(2)!);
    }
    return HistoryEntry(
      time: time.toLocal(),
      direction: direction,
      peerName: '${json['peer'] ?? ''}',
      peerKind: kind,
      label: label,
      more: more is int && more > 0 ? more : 0,
      fileCount: files is int ? files : 0,
      alreadyThere: there is int && there > 0 ? there : 0,
      totalBytes: bytes is int ? bytes : 0,
      outcome: outcome,
      isText: json['text'] == true,
    );
  }

  static final _oldLabel = RegExp(r'^(.+) and (\d{1,6}) more$', dotAll: true);

  static T? _byName<T extends Enum>(List<T> values, Object? name) {
    for (final v in values) {
      if (v.name == name) return v;
    }
    return null;
  }
}

/// What a transfer holds, without listing it: "Holiday" or "report.pdf and 2 more".
@immutable
class ItemSummary {
  const ItemSummary(this.first, [this.more = 0]);

  /// The files of an offer, where a folder counts as one.
  factory ItemSummary.ofFiles(List<TransferFile> files) => ItemSummary._of({
    for (final f in files)
      (f.folder ?? '')
          .split('/')
          .firstWhere((s) => s.isNotEmpty, orElse: () => f.name),
  });

  /// The same for paths picked on this device, before the file list is known.
  factory ItemSummary.ofPaths(List<String> paths) =>
      ItemSummary._of([for (final p in paths) baseName(p)]);

  factory ItemSummary._of(Iterable<String> names) => names.isEmpty
      ? const ItemSummary('')
      : ItemSummary(names.first, names.length - 1);

  /// The name of the first file or folder, or empty if there is none.
  final String first;

  /// How many others there are.
  final int more;

  String text(AppLocalizations l10n) => first.isEmpty
      ? l10n.nothing
      : more == 0
      ? first
      : l10n.andMore(first, more);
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

  /// Attempts to send that have their entry. They end in any order.
  final Set<int> _sent = {};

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
        if (!t.isOver || !_sent.add(t.run)) continue;
        final entry = _fromOutgoing(t);
        if (entry != null) add(entry);
      }
    });
    ref.listen(incomingProvider, (previous, next) {
      for (final t in [next?.paused, next]) {
        // Without files or text it never got as far as an offer.
        if (t == null || t.files.isEmpty && !t.isText) continue;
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
    final items = t.files.isEmpty
        ? ItemSummary.ofPaths(t.paths)
        : ItemSummary.ofFiles(t.files);
    return HistoryEntry(
      time: ref.read(clockProvider)(),
      direction: TransferDirection.sent,
      peerName: t.device.name,
      peerKind: t.device.kind,
      label: items.first,
      more: items.more,
      fileCount: t.files.isEmpty ? t.paths.length : t.files.length,
      alreadyThere: t.alreadyThere.length,
      totalBytes: t.totalSize,
      outcome: outcome,
      isText: t.isText,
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
    final items = ItemSummary.ofFiles(t.files);
    return HistoryEntry(
      time: ref.read(clockProvider)(),
      direction: TransferDirection.received,
      peerName: t.senderName,
      peerKind: t.senderKind,
      label: items.first,
      more: items.more,
      fileCount: t.files.length,
      alreadyThere: t.alreadyHere.length,
      totalBytes: t.totalSize,
      outcome: outcome,
      isText: t.isText,
    );
  }
}

final historyProvider = NotifierProvider<HistoryNotifier, List<HistoryEntry>>(
  HistoryNotifier.new,
);
