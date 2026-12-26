import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../handoff.dart';

/// Files shared to or dropped on Way2Go, or text, that wait for the user to pick a device.
class ReadyFiles {
  const ReadyFiles({
    this.paths = const [],
    this.text,
    this.shareId,
    this.preparing = 0,
    this.skipped = 0,
    this.problem,
  });

  /// Files and folders to send. Empty while [preparing] or after a [problem].
  final List<String> paths;

  /// Text to send instead of files.
  final String? text;

  /// The Android share these are copies of. See [FileHandoff.discard].
  final int? shareId;

  /// How many shared files are still being copied; 0 once done.
  final int preparing;

  /// Shared items that could not be read and are left out.
  final int skipped;

  final HandoffProblem? problem;

  bool get isPreparing => preparing > 0;

  bool get isReady => paths.isNotEmpty || text != null;
}

/// Holds the latest [ReadyFiles]; new ones replace files nobody sent.
class ReadyFilesNotifier extends Notifier<ReadyFiles?> {
  @override
  ReadyFiles? build() {
    final handoff = ref.watch(fileHandoffProvider);
    if (handoff != null) unawaited(handoff.listen(_onEvent));
    return null;
  }

  void _onEvent(HandoffEvent event) {
    switch (event) {
      case HandoffDragging(:final over):
        ref.read(draggingProvider.notifier).set(over: over);
      case HandoffPreparing(:final shareId, :final count):
        _replace(ReadyFiles(shareId: shareId, preparing: count));
      case HandoffReady(
        :final paths,
        :final text,
        :final shareId,
        :final skipped,
      ):
        _replace(
          ReadyFiles(
            paths: paths,
            text: text,
            shareId: shareId,
            skipped: skipped,
          ),
        );
      case HandoffFailed(:final problem):
        _replace(ReadyFiles(problem: problem));
    }
  }

  /// Holds text the user wrote until they pick a device.
  void writeText(String text) => _replace(ReadyFiles(text: text));

  void _replace(ReadyFiles? next) {
    final old = state?.shareId;
    if (old != null && old != next?.shareId) discardShare(old);
    state = next;
  }

  /// Hands the files over to a transfer, which must call [discardShare] when it is over.
  ReadyFiles? take() {
    final files = state;
    if (files == null || !files.isReady) return null;
    state = null;
    return files;
  }

  /// Forgets the files without sending them.
  void clear() => _replace(null);

  /// Deletes the copies made for an Android share.
  void discardShare(int shareId) {
    final handoff = ref.read(fileHandoffProvider);
    if (handoff != null) unawaited(handoff.discard(shareId));
  }
}

final readyFilesProvider = NotifierProvider<ReadyFilesNotifier, ReadyFiles?>(
  ReadyFilesNotifier.new,
);

/// Whether files are being dragged over the window right now.
class DraggingNotifier extends Notifier<bool> {
  @override
  bool build() => false;

  void set({required bool over}) => state = over;
}

final draggingProvider = NotifierProvider<DraggingNotifier, bool>(
  DraggingNotifier.new,
);
