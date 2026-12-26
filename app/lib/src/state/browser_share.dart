import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge.dart'
    show AnyhowException;

import '../l10n.dart';
import '../picked_copies.dart';
import '../rust/api/browser_share.dart';
import '../rust/api/types.dart';
import 'history.dart';
import 'language.dart';
import 'progress.dart';
import 'ready_files.dart';
import 'settings.dart';

/// Opens the page that browsers download from.
typedef BrowserShareStarter = Future<BrowserShare> Function({
  required List<String> paths,
  required String deviceName,
  required int utcOffset,
});

/// How a share is started. Tests override it.
final browserShareStarterProvider = Provider<BrowserShareStarter>(
  (ref) => BrowserShare.start,
);

/// Where a share stands.
enum BrowserSharePhase {
  /// Reading the file list and opening the page.
  starting,

  /// The page is open.
  open,

  /// Way2Go closed the page, because nobody used it for a while.
  ended,

  /// The page could not be opened.
  failed,
}

/// A download that is running.
typedef BrowserDownload = ({int sent, int size});

/// A browser that opened the page with the right code.
@immutable
class BrowserVisitor {
  const BrowserVisitor({
    required this.id,
    required this.ip,
    required this.quantumSafe,
    this.browser,
    this.system,
    this.running = const {},
    this.finished = const {},
    this.stopped = const {},
    this.finishedAt,
  });

  final int id;
  final String ip;

  /// Whether its connection also protects against a future quantum computer.
  final bool quantumSafe;

  /// What it seems to be, such as "Safari" and "iPhone". Never its own words: the core knows a
  /// few names and gives one of those.
  final String? browser;
  final String? system;

  /// What it is downloading, by the file's place in the list. A null key stands for all files as
  /// one ZIP, here and below.
  final Map<int?, BrowserDownload> running;

  /// What it has downloaded.
  final Set<int?> finished;

  /// What broke off and did not start again.
  final Set<int?> stopped;

  /// When the last download finished.
  final DateTime? finishedAt;

  /// "Safari (iPhone)", which is the same in every language, or as much of it as is known.
  String name(AppLocalizations l10n) => switch ((browser, system)) {
    (final browser?, final system?) => '$browser ($system)',
    (final only?, null) || (null, final only?) => only,
    (null, null) => l10n.browserUnknown,
  };

  DeviceKind get kind => switch (system) {
    'iPhone' || 'Android' => DeviceKind.phone,
    'iPad' => DeviceKind.tablet,
    _ => DeviceKind.desktop,
  };
}

/// Files that browsers can download from this device.
@immutable
class BrowserShareState {
  const BrowserShareState({
    required this.phase,
    required this.paths,
    this.shareId,
    this.code = '',
    this.files = const [],
    this.totalSize = 0,
    this.links = const [],
    this.visitors = const {},
    this.failureMessage,
  });

  final BrowserSharePhase phase;

  /// What the user picked.
  final List<String> paths;

  /// The Android share [paths] are temporary copies of. See [ReadyFiles.shareId].
  final int? shareId;

  /// What to type in the browser.
  final String code;
  final List<TransferFile> files;
  final int totalSize;

  /// One address for each network this device is on.
  final List<BrowserShareLink> links;

  /// Who opened the page, by [BrowserVisitor.id].
  final Map<int, BrowserVisitor> visitors;

  /// Why it could not start, from the core and in English.
  final String? failureMessage;

  bool get isOpen => phase == BrowserSharePhase.open;

  Iterable<BrowserDownload> get running =>
      visitors.values.expand((v) => v.running.values);

  bool get isDownloading => running.isNotEmpty;

  BrowserShareState copyWith({
    BrowserSharePhase? phase,
    List<BrowserShareLink>? links,
    Map<int, BrowserVisitor>? visitors,
  }) => BrowserShareState(
    phase: phase ?? this.phase,
    paths: paths,
    shareId: shareId,
    code: code,
    files: files,
    totalSize: totalSize,
    links: links ?? this.links,
    visitors: visitors ?? this.visitors,
  );
}

/// The page where browsers can download files, or null while there is none.
///
/// It belongs to the screen that shows it: whoever opens that screen calls [start], and [stop]
/// once the screen is gone, so nothing is ever shared out of the user's sight.
class BrowserShareNotifier extends Notifier<BrowserShareState?> {
  /// The most visitors that are listed. Only someone with the code can add one, but a browser may
  /// come back as a new one any number of times.
  static const maxVisitors = 50;

  BrowserShare? _share;
  StreamSubscription<BrowserShareEvent>? _sub;
  late EventBatcher<BrowserShareEvent> _batcher;

  /// Counts shares, so that one that took long to start is not mistaken for the next.
  int _run = 0;

  @override
  BrowserShareState? build() {
    final batcher = _batcher = EventBatcher(_apply);
    ref.onDispose(() {
      _run++;
      batcher.dispose();
      _close();
    });
    return null;
  }

  /// Opens a page for `paths`. `shareId` is the Android share they are copies of, if any.
  Future<void> start(List<String> paths, {int? shareId}) async {
    stop();
    final run = ++_run;
    state = BrowserShareState(
      phase: BrowserSharePhase.starting,
      paths: paths,
      shareId: shareId,
    );
    try {
      final share = await ref.read(browserShareStarterProvider)(
        paths: paths,
        deviceName: ref.read(settingsProvider).deviceName,
        utcOffset: DateTime.now().timeZoneOffset.inSeconds,
      );
      if (run != _run) {
        // The user left in the meantime.
        share.stop();
        return;
      }
      _share = share;
      _sub = share.events().listen(
        _onEvent,
        // The stream ends after the event that says so. Should it break, the page must not stay
        // open unseen.
        onError: (_) => _onEnd(),
        onDone: _onEnd,
      );
      final files = share.files();
      state = BrowserShareState(
        phase: BrowserSharePhase.open,
        paths: paths,
        shareId: shareId,
        code: share.code,
        files: files,
        totalSize: files.fold(0, (sum, f) => sum + f.size.toInt()),
        links: share.links(),
      );
    } on Object catch (e) {
      if (run != _run) return;
      _close();
      state = BrowserShareState(
        phase: BrowserSharePhase.failed,
        paths: paths,
        shareId: shareId,
        failureMessage: _reason(e),
      );
    }
  }

  /// Opens a new page, with a new code, for the files of one that ended or could not open.
  void again() {
    final old = state;
    if (old == null || old.isOpen || old.phase == BrowserSharePhase.starting) {
      return;
    }
    // Not through [stop], which gives up the copies.
    state = null;
    unawaited(start(old.paths, shareId: old.shareId));
  }

  /// Looks up this device's addresses again: it may have joined another network.
  void refreshLinks() {
    final current = state;
    final share = _share;
    if (current == null || share == null || !current.isOpen) return;
    final links = share.links();
    if (!listEquals(links, current.links)) {
      state = current.copyWith(links: links);
    }
  }

  /// Closes the page and forgets it. Downloads that are running stop.
  void stop() {
    final old = state;
    if (old == null) return;
    _run++;
    _batcher.flush();
    _record();
    _close();
    state = null;
    ref.read(pickedCopiesProvider)(old.paths);
    final shareId = old.shareId;
    if (shareId != null) {
      ref.read(readyFilesProvider.notifier).discardShare(shareId);
    }
  }

  void _close() {
    unawaited(_sub?.cancel());
    _sub = null;
    _share?.stop();
    _share = null;
  }

  void _onEvent(BrowserShareEvent event) {
    if (event is BrowserShareEvent_Ended) {
      _onEnd();
    } else {
      _batcher.add(event);
    }
  }

  void _onEnd() {
    if (state?.isOpen != true) return;
    _batcher.flush();
    _record();
    _close();
    state = state?.copyWith(phase: BrowserSharePhase.ended, links: const []);
  }

  /// Takes over a batch of events. Copies what a visitor downloaded once for the whole batch.
  void _apply(List<BrowserShareEvent> events) {
    final current = state;
    if (current == null || !current.isOpen) return;
    final now = ref.read(clockProvider)();
    final visitors = {...current.visitors};
    final changed = <int, _Changes>{};
    _Changes? of(int id) {
      final visitor = visitors[id];
      return visitor == null
          ? null
          : changed.putIfAbsent(id, () => _Changes(visitor));
    }

    for (final event in events) {
      switch (event) {
        case BrowserShareEvent_Opened():
          visitors[event.visitor] = BrowserVisitor(
            id: event.visitor,
            ip: event.ip,
            browser: event.browser,
            system: event.system,
            quantumSafe: event.quantumSafe,
          );
        case BrowserShareEvent_Started(:final visitor, :final file):
          of(visitor)
            ?..running[file] = (
              sent: event.sent.toInt(),
              size: event.size.toInt(),
            )
            ..stopped.remove(file);
        case BrowserShareEvent_Progress(:final visitor, :final file):
          final changes = of(visitor);
          final size = changes?.running[file]?.size;
          if (size != null) {
            changes!.running[file] = (sent: event.sent.toInt(), size: size);
          }
        case BrowserShareEvent_Finished(:final visitor, :final file):
          of(visitor)
            ?..running.remove(file)
            ..stopped.remove(file)
            ..finished.add(file)
            ..finishedAt = now;
        case BrowserShareEvent_Stopped(:final visitor, :final file):
          final changes = of(visitor);
          // Only if it is not there already: browsers may ask for a part twice.
          if (changes?.running.remove(file) != null &&
              !changes!.finished.contains(file)) {
            changes.stopped.add(file);
          }
        case BrowserShareEvent_Ended():
      }
    }
    for (final MapEntry(key: id, value: changes) in changed.entries) {
      visitors[id] = changes.result();
    }
    // The first ones that did nothing go first.
    for (final v in [...visitors.values]) {
      if (visitors.length <= maxVisitors) break;
      if (v.running.isEmpty && v.finished.isEmpty) visitors.remove(v.id);
    }
    for (final v in [...visitors.values]) {
      if (visitors.length <= maxVisitors) break;
      if (v.running.isEmpty) visitors.remove(v.id);
    }
    state = current.copyWith(visitors: visitors);
  }

  /// Puts what each visitor downloaded in the history: one entry for all of it, or one person
  /// saving 200 photos would push everything else out.
  void _record() {
    final share = state;
    if (share == null || !share.isOpen) return;
    final l10n = stringsNow(ref.read);
    for (final v in share.visitors.values) {
      final time = v.finishedAt;
      if (time == null) continue;
      final files = v.finished.contains(null)
          ? share.files
          : [
              for (final i in v.finished)
                if (i != null && i < share.files.length) share.files[i],
            ];
      final items = ItemSummary.ofFiles(files);
      ref
          .read(historyProvider.notifier)
          .add(
            HistoryEntry(
              time: time,
              direction: TransferDirection.sent,
              peerName: v.name(l10n),
              peerKind: v.kind,
              label: items.first,
              more: items.more,
              fileCount: files.length,
              totalBytes: files.fold(0, (sum, f) => sum + f.size.toInt()),
              outcome: TransferOutcome.completed,
            ),
          );
    }
  }

  /// The core's words. Whatever follows the first line is for developers.
  static String _reason(Object error) =>
      (error is AnyhowException ? error.message : '$error').split('\n').first;
}

/// A visitor while a batch of events is taken over.
class _Changes {
  _Changes(this._old)
    : running = {..._old.running},
      finished = {..._old.finished},
      stopped = {..._old.stopped},
      finishedAt = _old.finishedAt;

  final BrowserVisitor _old;
  final Map<int?, BrowserDownload> running;
  final Set<int?> finished;
  final Set<int?> stopped;
  DateTime? finishedAt;

  BrowserVisitor result() => BrowserVisitor(
    id: _old.id,
    ip: _old.ip,
    quantumSafe: _old.quantumSafe,
    browser: _old.browser,
    system: _old.system,
    running: running,
    finished: finished,
    stopped: stopped,
    finishedAt: finishedAt,
  );
}

final browserShareProvider =
    NotifierProvider<BrowserShareNotifier, BrowserShareState?>(
      BrowserShareNotifier.new,
    );
