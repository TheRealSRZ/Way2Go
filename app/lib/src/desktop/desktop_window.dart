import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../l10n.dart';
import '../notices.dart';
import '../state/browser_share.dart';
import '../state/incoming.dart';
import '../state/language.dart';
import '../state/outgoing.dart';
import '../state/progress.dart';
import '../state/settings.dart';
import 'desktop_shell.dart';

/// Keeps Way2Go running in the notification area when its window is closed, and tells the user
/// what happens while the window is not in front.
///
/// The window produces no frames while it is hidden, so nothing here waits for one: this
/// listens to the transfers themselves, and shows the window before it asks anything.
///
/// Does nothing where [desktopShellProvider] is null.
class DesktopWindow extends ConsumerStatefulWidget {
  const DesktopWindow({required this.child, super.key});

  final Widget child;

  @override
  ConsumerState<DesktopWindow> createState() => _DesktopWindowState();
}

class _DesktopWindowState extends ConsumerState<DesktopWindow> {
  /// How long other devices get to hear that their transfer was stopped before Way2Go ends.
  static const _goodbye = Duration(milliseconds: 500);

  DesktopShell? _shell;
  final _feed = NoticeFeed();

  /// Passes on what the progress notification says, at most once a second.
  late final _progress = EventBatcher<TransferNotice>(
    _showProgress,
    interval: const Duration(seconds: 1),
  );

  /// What the progress notification was last told to say, or null while there is none.
  TransferNotice? _running;

  /// The question on screen, if any. There is never more than one.
  Route<bool>? _question;
  bool _quitting = false;

  @override
  void initState() {
    super.initState();
    final shell = ref.read(desktopShellProvider);
    if (shell == null) return;
    _shell = shell;
    unawaited(
      shell.start(labels: _labels(), onClose: _onClose, onQuit: _onQuit),
    );
    ref
      ..listenManual(incomingProvider, (_, _) => _tell())
      ..listenManual(sendQueueProvider, (_, _) => _tell())
      ..listenManual(browserShareProvider, (_, _) => _tell())
      ..listenManual(
        settingsProvider.select((s) => s.notifications),
        (_, _) => _tell(),
      );
    listenToLanguage(ref, () => unawaited(shell.setLabels(_labels())));
  }

  @override
  void dispose() {
    final shell = _shell;
    if (shell != null) {
      _progress.dispose();
      unawaited(shell.stop());
    }
    super.dispose();
  }

  TrayLabels _labels() {
    final l10n = stringsNow(ref.read);
    return TrayLabels(
      tooltip: 'Way2Go',
      open: l10n.trayOpen,
      quit: l10n.trayQuit,
    );
  }

  /// Shows how the running transfer is doing, and a notification for whatever is new. An offer or
  /// a code to compare is already on screen while the window is in front, so the shell skips it
  /// then.
  void _tell() {
    final l10n = stringsNow(ref.read);
    final incoming = ref.read(incomingProvider);
    final queue = ref.read(sendQueueProvider);
    final notices = _feed.next(l10n, incoming, queue);
    final wanted = ref.read(settingsProvider).notifications;
    // First, because Windows shows one notification at a time: the end of a transfer would wait
    // until its progress has left the screen.
    _tellProgress(
      wanted
          ? describeTransfers(
                  l10n,
                  incoming,
                  queue.where((t) => t.isActive).firstOrNull,
                  waiting: queue.where((t) => t.isQueued).length,
                ) ??
                describeBrowserShare(l10n, ref.read(browserShareProvider))
          : null,
    );
    if (!wanted) return;
    for (final notice in notices) {
      unawaited(
        _shell!.notify(
          title: notice.title,
          text: notice.text,
          evenInFront: notice.kind == NoticeKind.ended,
        ),
      );
    }
  }

  /// Keeps the progress notification up to date. There is none until files move: connecting and
  /// comparing codes happen in the window.
  void _tellProgress(TransferNotice? notice) {
    if (notice?.percent == null) {
      if (_running == null) return;
      _running = null;
      _progress.flush();
      unawaited(_shell!.endProgress());
    } else if (notice != _running) {
      _running = notice;
      _progress.add(notice!);
    }
  }

  void _showProgress(List<TransferNotice> notices) {
    // What was still waiting when the transfer ended.
    if (_running == null) return;
    final notice = notices.last;
    unawaited(
      _shell!.showProgress(
        title: notice.title,
        text: notice.textBesidePercent,
        percent: notice.percent!,
      ),
    );
  }

  /// The user closed the window.
  CloseAnswer _onClose() {
    if (_quitting) return CloseAnswer.quit;
    // Already asking. The question must be answered, or dismissed.
    if (_question?.isCurrent ?? false) return CloseAnswer.stay;
    switch (ref.read(settingsProvider).whenClosed) {
      case WhenClosed.keep:
        return CloseAnswer.hide;
      case WhenClosed.quit:
        unawaited(_quit());
      case WhenClosed.ask:
        unawaited(_askWhatClosingDoes());
    }
    return CloseAnswer.stay;
  }

  /// The user picked Quit from the icon's menu.
  void _onQuit() => unawaited(_quit());

  Future<void> _askWhatClosingDoes() async {
    final keep = await _ask(
      (context) => AlertDialog(
        key: const Key('keep-running'),
        title: Text(context.l10n.keepRunningTitle),
        content: Text(context.l10n.keepRunningBody),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(context.l10n.quit),
          ),
          FilledButton(
            autofocus: true,
            onPressed: () => Navigator.pop(context, true),
            child: Text(context.l10n.keepRunning),
          ),
        ],
      ),
    );
    if (keep == null || !mounted) return;
    final settings = ref.read(settingsProvider);
    try {
      await ref
          .read(settingsProvider.notifier)
          .apply(
            settings.copyWith(
              whenClosed: keep ? WhenClosed.keep : WhenClosed.quit,
            ),
          );
    } on Object {
      // The answer could not be saved. It still counts now; Way2Go asks again next time.
    }
    if (!mounted) return;
    if (keep) {
      await _shell!.hide();
    } else {
      await _quit();
    }
  }

  /// Ends the app. Asks first if that would stop a transfer.
  Future<void> _quit() async {
    if (_quitting) return;
    if (_isBusy) {
      if (_question?.isCurrent ?? false) {
        // Bring up the question that is already there.
        await _shell!.show();
        return;
      }
      final sure = await _ask(
        (context) => AlertDialog(
          key: const Key('quit-while-busy'),
          title: Text(context.l10n.quitWhileBusyTitle),
          content: Text(context.l10n.quitWhileBusyBody),
          actions: [
            TextButton(
              autofocus: true,
              onPressed: () => Navigator.pop(context, false),
              child: Text(context.l10n.keepOpen),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text(context.l10n.quitAndStop),
            ),
          ],
        ),
      );
      if (sure != true || !mounted || _quitting) return;
    }
    _quitting = true;
    if (_stopTransfers()) await Future<void>.delayed(_goodbye);
    await _shell!.quit();
  }

  /// Whether a transfer is running or in line.
  bool get _isBusy =>
      ref.read(incomingProvider)?.running != null ||
      ref.read(sendQueueProvider).any((t) => !t.isOver) ||
      (ref.read(browserShareProvider)?.isDownloading ?? false);

  /// Cancels every transfer and turns down an offer, so that the other devices need not find out
  /// for themselves. Returns whether there was anything to stop.
  bool _stopTransfers() {
    final downloading = ref.read(browserShareProvider)?.isDownloading ?? false;
    ref.read(browserShareProvider.notifier).stop();
    final incoming = ref.read(incomingProvider);
    final receiving =
        incoming != null && (incoming.isPrompt || incoming.running != null);
    if (receiving) ref.read(incomingProvider.notifier).stopAll();
    final sends = [
      for (final t in ref.read(sendQueueProvider))
        if (!t.isOver) t,
    ];
    // Those in line first, or the next one would start when the running one stops.
    final queue = ref.read(sendQueueProvider.notifier);
    for (final t in [
      ...sends.where((t) => t.isQueued),
      ...sends.where((t) => t.isActive),
    ]) {
      queue.cancel(t.id);
    }
    return downloading || receiving || sends.isNotEmpty;
  }

  /// Opens the window and asks. Returns null if the question went away without an answer.
  Future<bool?> _ask(WidgetBuilder builder) {
    final navigator = Navigator.of(context);
    // One that something else covered, such as an offer, would never be seen again.
    final covered = _question;
    if (covered != null && covered.isActive) navigator.removeRoute(covered);
    unawaited(_shell!.show());
    final route = DialogRoute<bool>(context: context, builder: builder);
    _question = route;
    return navigator.push(route);
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
