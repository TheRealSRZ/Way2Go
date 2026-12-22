import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../notices.dart';
import '../state/incoming.dart';
import '../state/outgoing.dart';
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
      ..listenManual(sendQueueProvider, (_, _) => _tell());
  }

  @override
  void dispose() {
    final shell = _shell;
    if (shell != null) unawaited(shell.stop());
    super.dispose();
  }

  TrayLabels _labels() => const TrayLabels(
    tooltip: 'Way2Go',
    open: 'Open Way2Go',
    quit: 'Quit Way2Go',
  );

  /// Shows a notification for whatever is new. The shell skips it while the window is in front.
  void _tell() {
    final notices = _feed.next(
      ref.read(incomingProvider),
      ref.read(sendQueueProvider),
    );
    if (!ref.read(settingsProvider).notifications) return;
    for (final notice in notices) {
      unawaited(_shell!.notify(title: notice.title, text: notice.text));
    }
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
        title: const Text('Keep Way2Go running?'),
        content: const Text(
          'Way2Go can stay in the notification area, next to the clock, so '
          'this PC can still receive files. Or quit, and receive nothing until '
          'you open it again.\n\n'
          'You can change this in Settings.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Quit'),
          ),
          FilledButton(
            autofocus: true,
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Keep running'),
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
          title: const Text('Quit and stop the transfers?'),
          content: const Text(
            'Way2Go is still sending or receiving files. If you quit now, '
            'those transfers stop.',
          ),
          actions: [
            TextButton(
              autofocus: true,
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Keep Way2Go open'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Quit and stop'),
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
      ref.read(sendQueueProvider).any((t) => !t.isOver);

  /// Cancels every transfer and turns down an offer, so that the other devices need not find out
  /// for themselves. Returns whether there was anything to stop.
  bool _stopTransfers() {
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
    return receiving || sends.isNotEmpty;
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
