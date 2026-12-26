import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../format.dart';
import '../l10n.dart';
import '../rust/api/types.dart';
import '../state/incoming.dart';
import '../state/providers.dart';
import '../state/received_texts.dart';
import '../state/trusted.dart';
import '../widgets/common.dart';
import '../widgets/risk.dart';
import '../widgets/trust.dart';
import 'received_text_screen.dart';

/// Opens [ReceiveScreen], of which there is never more than one: it always shows the current
/// transfer, so a second one would only bury the first.
class ReceiveRoute {
  Route<void>? _route;

  /// Brings the screen to the front.
  void show(NavigatorState navigator) {
    final open = _route;
    if (open != null && open.isCurrent) return;
    if (open != null && open.isActive) navigator.removeRoute(open);
    final route = MaterialPageRoute<void>(
      builder: (_) => const ReceiveScreen(),
    );
    _route = route;
    unawaited(navigator.push(route));
  }

  /// Opens `text`, which this user has just accepted, in the place of the screen, or with `keep` on
  /// top of it.
  void showText(
    NavigatorState navigator,
    IncomingMessage text, {
    required bool keep,
  }) {
    final open = _route;
    final route = MaterialPageRoute<void>(
      builder: (_) => ReceivedTextScreen(message: text),
    );
    if (!keep && open != null && open.isCurrent) {
      unawaited(navigator.pushReplacement(route));
    } else {
      unawaited(navigator.push(route));
    }
  }

  /// Whether `route` is this screen.
  bool owns(Route<dynamic> route) => identical(route, _route);
}

final receiveRouteProvider = Provider<ReceiveRoute>((ref) => ReceiveRoute());

/// The incoming offer prompt, then the transfer's progress.
class ReceiveScreen extends ConsumerWidget {
  const ReceiveScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = ref.watch(incomingProvider);
    if (t == null) {
      return Scaffold(appBar: AppBar(), body: const SizedBox.shrink());
    }
    final notifier = ref.read(incomingProvider.notifier);
    final theme = Theme.of(context);
    final l10n = context.l10n;
    final saveDir = ref.watch(saveDirProvider);
    final trusted = ref.watch(trustedProvider)[t.fingerprint];

    void close() {
      notifier.dismiss();
      // Stays open for a transfer that was waiting for its sender behind this one.
      if (ref.read(incomingProvider) == null) Navigator.of(context).pop();
    }

    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.fromDevice(trusted?.displayName ?? t.senderName)),
      ),
      body: Readable(
        child: ListView.builder(
          // Each question starts at the top. Without a key, an offer that replaces another would
          // open where that one was scrolled to, with its warning out of sight.
          key: ValueKey((t.session, t.status == IncomingStatus.verifying)),
          padding: const EdgeInsets.all(16),
          // Builds only the files on screen, however many there are.
          itemCount: 1 + t.files.length,
          itemBuilder: (context, i) {
            if (i > 0) {
              final f = t.files[i - 1];
              return FileProgressTile(
                file: f,
                bytes: t.received[f.id] ?? 0,
                done: t.saved.containsKey(f.id),
                error: t.failed[f.id],
                markRisk: true,
              );
            }
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Icon(deviceIcon(t.senderKind), size: 32),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            _headline(l10n, t),
                            key: const Key('receive-status'),
                            style: theme.textTheme.titleMedium,
                          ),
                          if (trusted != null)
                            const TrustedBadge()
                          else
                            Text(
                              l10n.notVerified(shortFingerprint(t.fingerprint)),
                              style: theme.textTheme.bodySmall,
                            ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                // First, because it is what people look for once files move.
                if (!t.isText &&
                    (t.status == IncomingStatus.receiving ||
                        t.status == IncomingStatus.finished))
                  OverallProgress(
                    done: t.receivedBytes,
                    total: t.totalSize,
                    bytesPerSecond:
                        t.status == IncomingStatus.receiving &&
                            !t.waitingForSender
                        ? t.meter.steadySpeed
                        : null,
                    timeLeft:
                        t.status == IncomingStatus.receiving &&
                            !t.waitingForSender
                        ? t.meter.timeLeft(t.totalSize)
                        : null,
                  ),
                if (t.status == IncomingStatus.finished &&
                    !t.isText &&
                    saveDir.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  Text(l10n.savedIn, style: theme.textTheme.labelMedium),
                  SelectableText(saveDir),
                ],
                if (t.status == IncomingStatus.receiving ||
                    t.status == IncomingStatus.finished)
                  const SizedBox(height: 16),
                // Above the code, which most users have just compared: at large text sizes only one
                // of the two is on screen, and this is news.
                if (t.status == IncomingStatus.asking)
                  RiskWarning(files: t.files, trusted: trusted != null),
                if (t.status != IncomingStatus.cancelled)
                  VerificationPanel(
                    code: t.verificationCode,
                    fingerprint: t.fingerprint,
                    name: t.senderName,
                    kind: t.senderKind,
                    comparing: t.status == IncomingStatus.verifying,
                  ),
                if (t.status == IncomingStatus.asking && !t.enoughSpace)
                  Card.outlined(
                    key: const Key('no-space'),
                    child: ListTile(
                      leading: Icon(
                        Icons.error_outline,
                        color: theme.colorScheme.error,
                      ),
                      title: Text(l10n.notEnoughSpaceTitle),
                      subtitle: Text(l10n.notEnoughSpaceBody(t.senderName)),
                    ),
                  ),
                const SizedBox(height: 16),
                if (t.files.isNotEmpty)
                  Text(
                    '${l10n.fileCount(t.files.length)} · '
                    '${formatBytes(l10n, t.totalSize)}',
                    style: theme.textTheme.labelLarge,
                  ),
                if (t.textChars case final chars?)
                  Text(
                    l10n.textLength(chars),
                    style: theme.textTheme.labelLarge,
                  ),
              ],
            );
          },
        ),
      ),
      bottomNavigationBar: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(16),
          // Puts the buttons below each other when they do not fit side by side.
          child: OverflowBar(
            alignment: MainAxisAlignment.end,
            overflowAlignment: OverflowBarAlignment.end,
            spacing: 8,
            overflowSpacing: 8,
            children: switch (t.status) {
              IncomingStatus.verifying || IncomingStatus.asking => [
                OutlinedButton(
                  onPressed: () {
                    notifier.decline(t.session);
                    close();
                  },
                  child: Text(l10n.decline),
                ),
                if (t.status == IncomingStatus.asking && t.enoughSpace) ...[
                  _AcceptButton(
                    // A new offer gets a new button, which starts disabled again.
                    key: ValueKey(t.session),
                    // Not the obvious choice for a program that poses as something else.
                    quiet:
                        trusted == null &&
                        t.files.firstOrNull?.risk == FileRisk.disguised,
                    onPressed: () => notifier.accept(t.session),
                  ),
                ],
              ],
              IncomingStatus.receiving => [
                OutlinedButton(
                  onPressed: notifier.cancel,
                  child: Text(l10n.cancelTransfer),
                ),
              ],
              IncomingStatus.finished || IncomingStatus.cancelled => [
                FilledButton(onPressed: close, child: Text(l10n.done)),
              ],
            },
          ),
        ),
      ),
    );
  }

  String _headline(AppLocalizations l10n, IncomingTransfer t) {
    final files = t.files.length;
    final size = formatBytes(l10n, t.totalSize);
    return switch (t.status) {
      IncomingStatus.verifying => l10n.wantsToSendSomething(t.senderName),
      IncomingStatus.asking when t.isText => l10n.wantsToSendText(t.senderName),
      IncomingStatus.receiving ||
      IncomingStatus.finished when t.isText => l10n.textArrived,
      IncomingStatus.asking => l10n.wantsToSend(t.senderName, files, size),
      IncomingStatus.receiving when t.waitingForSender => l10n.waitingForSender,
      IncomingStatus.receiving => l10n.receiving(files, size),
      IncomingStatus.finished when t.failed.isEmpty => l10n.received(
        files,
        size,
      ),
      IncomingStatus.finished => l10n.receivedSomeFailed(
        t.saved.length,
        files,
        t.failed.length,
      ),
      IncomingStatus.cancelled when t.cancelledByPeer => l10n.cancelledBySender(
        t.senderName,
      ),
      IncomingStatus.cancelled => l10n.transferCancelled,
    };
  }
}

/// Accept, which does nothing for the first moment: a tap meant for what was on screen just
/// before must not accept an offer the user has not seen. The moment starts again whenever the
/// app comes back to the front, for example when a click on a notification or the tray icon
/// opens the window with the button right under the pointer.
class _AcceptButton extends StatefulWidget {
  const _AcceptButton({
    required this.onPressed,
    required this.quiet,
    super.key,
  });

  final VoidCallback onPressed;

  /// Whether to look no more important than Decline.
  final bool quiet;

  @override
  State<_AcceptButton> createState() => _AcceptButtonState();
}

class _AcceptButtonState extends State<_AcceptButton> {
  static const _delay = Duration(milliseconds: 500);

  late final AppLifecycleListener _lifecycle;
  Timer? _timer;
  bool _ready = false;

  @override
  void initState() {
    super.initState();
    _wait();
    _lifecycle = AppLifecycleListener(onShow: _wait, onResume: _wait);
  }

  void _wait() {
    _timer?.cancel();
    _timer = Timer(_delay, () => setState(() => _ready = true));
    if (_ready) setState(() => _ready = false);
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final onPressed = _ready ? widget.onPressed : null;
    final label = Text(context.l10n.accept);
    return widget.quiet
        ? OutlinedButton(onPressed: onPressed, child: label)
        : FilledButton(onPressed: onPressed, child: label);
  }
}
