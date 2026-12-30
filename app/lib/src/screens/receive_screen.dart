import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../desktop/wide.dart' show TransferLayout;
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
class ReceiveScreen extends ConsumerStatefulWidget {
  const ReceiveScreen({super.key});

  @override
  ConsumerState<ReceiveScreen> createState() => _ReceiveScreenState();
}

class _ReceiveScreenState extends ConsumerState<ReceiveScreen> {
  /// The transfer that ended on this page, while another one that nobody was asked about runs. That
  /// one shows on the home screen: if it took over this page, "Done" would turn into "Cancel
  /// transfer" just as the user taps it.
  IncomingTransfer? _ended;

  void _changed(IncomingTransfer? previous, IncomingTransfer? next) {
    if (next == null || next.isPrompt) {
      if (_ended != null) setState(() => _ended = null);
    } else if (_ended == null &&
        previous != null &&
        previous.session != next.session &&
        previous.isOver &&
        next.autoAccepted) {
      setState(() => _ended = previous);
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<IncomingTransfer?>(incomingProvider, _changed);
    final t = _ended ?? ref.watch(incomingProvider);
    if (t == null) {
      return Scaffold(appBar: AppBar(), body: const SizedBox.shrink());
    }
    final notifier = ref.read(incomingProvider.notifier);
    final theme = Theme.of(context);
    final l10n = context.l10n;
    final saveDir = ref.watch(saveDirProvider);
    final trusted = ref.watch(trustedProvider)[t.fingerprint];

    void close() {
      if (_ended != null) {
        // The other one goes on, or waits on the home screen until it was seen.
        Navigator.of(context).pop();
        return;
      }
      notifier.dismiss();
      // Stays open for a transfer that was waiting for its sender behind this one.
      if (ref.read(incomingProvider) == null) Navigator.of(context).pop();
    }

    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.fromDevice(trusted?.displayName ?? t.senderName)),
      ),
      body: TransferLayout(
        // Each question starts at the top. Without a key, an offer that replaces another would
        // open where that one was scrolled to, with its warning out of sight.
        key: ValueKey((t.session, t.status == IncomingStatus.verifying)),
        alone: t.files.isEmpty,
        title: switch (t.textChars) {
          final chars? => l10n.textLength(chars),
          null when t.files.isEmpty => null,
          null =>
            '${l10n.fileCount(t.files.length)} · '
                '${formatBytes(l10n, t.totalSize)}',
        },
        itemCount: t.files.length,
        itemBuilder: (context, i) {
          final f = t.files[i];
          return FileProgressTile(
            file: f,
            bytes: t.received[f.id] ?? 0,
            done: t.saved.containsKey(f.id),
            note: t.alreadyHere.contains(f.id)
                ? l10n.alreadyOnThisDevice
                : null,
            error: t.failed[f.id],
            markRisk: true,
          );
        },
        header: Column(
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
                        incomingHeadline(l10n, t),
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
                      if (t.autoAccepted)
                        Text(
                          l10n.acceptedAutomatically,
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
                    t.status == IncomingStatus.receiving && !t.waitingForSender
                    ? t.meter.steadySpeed
                    : null,
                timeLeft:
                    t.status == IncomingStatus.receiving && !t.waitingForSender
                    ? t.timeLeft
                    : null,
              ),
            if (t.status == IncomingStatus.finished && t.alreadyHere.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(l10n.someAlreadyHere(t.alreadyHere.length)),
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
          ],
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
                  CarefulButton(
                    // A new offer gets a new button, which starts disabled again.
                    key: ValueKey(t.session),
                    // Not the obvious choice for a program that poses as something else.
                    quiet:
                        trusted == null &&
                        t.files.firstOrNull?.risk == FileRisk.disguised,
                    onPressed: () => notifier.accept(t.session),
                    label: l10n.accept,
                  ),
                ],
              ],
              IncomingStatus.receiving => [
                // It takes the place of "Accept", where a double click would hit it.
                CarefulButton(
                  key: ValueKey(('cancel', t.session)),
                  quiet: true,
                  onPressed: notifier.cancel,
                  label: l10n.cancelTransfer,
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
}

/// The icon of an incoming transfer in a list.
IconData incomingIcon(IncomingTransfer t) => !t.isNews
    ? Icons.download
    : t.status == IncomingStatus.finished && t.failed.isEmpty
    ? Icons.check_circle_outline
    : Icons.error_outline;

/// Where an incoming transfer stands, in one line.
String incomingHeadline(AppLocalizations l10n, IncomingTransfer t) {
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
    IncomingStatus.finished when t.failed.isEmpty => l10n.received(files, size),
    IncomingStatus.finished => l10n.receivedSomeFailed(
      t.saved.length,
      files,
      t.failed.length,
    ),
    IncomingStatus.cancelled when t.cancelledByPeer => l10n.cancelledBySender(
      t.senderName,
    ),
    IncomingStatus.cancelled when t.isNews => l10n.noticeStoppedEarly(
      t.senderName,
    ),
    IncomingStatus.cancelled => l10n.transferCancelled,
  };
}
