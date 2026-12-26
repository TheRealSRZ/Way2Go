import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../format.dart';
import '../l10n.dart';
import '../rust/api/types.dart';
import '../state/outgoing.dart';
import '../state/trusted.dart';
import '../widgets/common.dart';
import '../widgets/trust.dart';

/// Progress of one outgoing transfer.
class SendScreen extends ConsumerWidget {
  const SendScreen({required this.id, super.key});

  /// Which one, see [OutgoingTransfer.id].
  final int id;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = ref.watch(
      sendQueueProvider.select(
        (queue) => queue.where((t) => t.id == id).firstOrNull,
      ),
    );
    if (t == null) {
      return Scaffold(appBar: AppBar(), body: const SizedBox.shrink());
    }
    final notifier = ref.read(sendQueueProvider.notifier);
    final theme = Theme.of(context);
    final l10n = context.l10n;
    final trusted = ref.watch(trustedProvider)[t.device.fingerprint];
    final name = trusted?.displayName ?? t.device.name;
    final code = t.verificationCode;
    final proven = t.peerFingerprint;

    void close() {
      notifier.dismiss(id);
      Navigator.of(context).pop();
    }

    return Scaffold(
      appBar: AppBar(title: Text(l10n.sendToDevice(name))),
      body: Readable(
        child: ListView.builder(
          padding: const EdgeInsets.all(16),
          // Builds only the files on screen, however many there are.
          itemCount: 1 + t.files.length,
          itemBuilder: (context, i) {
            if (i > 0) {
              final f = t.files[i - 1];
              return FileProgressTile(
                file: f,
                bytes: t.sent[f.id] ?? 0,
                done: t.confirmed.contains(f.id),
              );
            }
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Icon(deviceIcon(t.device.kind), size: 32),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(name, style: theme.textTheme.titleMedium),
                          if (trusted != null) const TrustedBadge(),
                          Text(
                            sendStatusText(l10n, t),
                            key: const Key('send-status'),
                            style: theme.textTheme.bodyMedium,
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                // First, because it is what people look for once files move.
                if (!t.isText &&
                    (t.status == SendStatus.sending ||
                        t.status == SendStatus.done))
                  OverallProgress(
                    done: t.sentBytes,
                    total: t.totalSize,
                    bytesPerSecond:
                        t.status == SendStatus.sending && !t.isReconnecting
                        ? t.meter.steadySpeed
                        : null,
                    timeLeft:
                        t.status == SendStatus.sending && !t.isReconnecting
                        ? t.meter.timeLeft(t.totalSize)
                        : null,
                  ),
                if (!t.isText &&
                    (t.status == SendStatus.sending ||
                        t.status == SendStatus.done))
                  const SizedBox(height: 16),
                if (code != null &&
                    proven != null &&
                    (t.status == SendStatus.confirming ||
                        t.status == SendStatus.waiting ||
                        t.status == SendStatus.sending ||
                        t.status == SendStatus.done))
                  VerificationPanel(
                    code: code,
                    fingerprint: proven,
                    name: t.device.name,
                    kind: t.device.kind,
                    comparing: t.status == SendStatus.confirming,
                  ),
                if (t.status == SendStatus.confirming)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Text(
                      l10n.receiverDoesNotKnow(name),
                      style: theme.textTheme.bodySmall,
                      textAlign: TextAlign.center,
                    ),
                  ),
                if (t.status == SendStatus.preparing ||
                    t.status == SendStatus.connecting ||
                    t.status == SendStatus.waiting)
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: 16),
                    child: LinearProgressIndicator(),
                  ),
                if (t.status == SendStatus.failed)
                  if (trusted != null && t.failure == SendFailure.wrongDevice)
                    IdentityChangedCard(trusted: trusted)
                  else
                    _FailureCard(transfer: t),
                const SizedBox(height: 16),
                if (t.files.isNotEmpty)
                  Text(
                    '${l10n.fileCount(t.files.length)} · '
                    '${formatBytes(l10n, t.totalSize)}',
                    style: theme.textTheme.labelLarge,
                  ),
                if (t.isText)
                  Text(l10n.kindText, style: theme.textTheme.labelLarge),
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
            children: [
              if (!t.isOver)
                OutlinedButton(
                  onPressed: () {
                    notifier.cancel(id);
                    // One that had not started is gone from the list now.
                    if (t.isQueued) Navigator.of(context).pop();
                  },
                  child: Text(
                    t.isQueued ? l10n.removeFromQueue : l10n.cancelTransfer,
                  ),
                ),
              if (t.status == SendStatus.confirming) ...[
                FilledButton(
                  onPressed: () => notifier.confirmCode(id),
                  child: Text(l10n.codesMatchSend),
                ),
              ],
              if (t.status == SendStatus.failed) ...[
                TextButton(onPressed: close, child: Text(l10n.close)),
                if (t.failure == SendFailure.pinRequired)
                  FilledButton(
                    onPressed: () => askPinAndRetry(context, ref, t),
                    child: Text(l10n.enterPin),
                  )
                else if (t.canRetry)
                  FilledButton(
                    onPressed: () => notifier.retry(id),
                    child: Text(l10n.tryAgain),
                  ),
              ],
              if (t.status == SendStatus.done ||
                  t.status == SendStatus.cancelled)
                FilledButton(onPressed: close, child: Text(l10n.done)),
            ],
          ),
        ),
      ),
    );
  }
}

/// Where a transfer stands, in a few words.
String sendStatusText(AppLocalizations l10n, OutgoingTransfer t) =>
    switch (t.status) {
      SendStatus.queued => l10n.sendQueued,
      SendStatus.preparing => l10n.sendPreparing,
      SendStatus.connecting => l10n.sendConnecting,
      SendStatus.confirming => l10n.sendConfirming(t.device.name),
      SendStatus.waiting => l10n.sendWaiting(t.device.name),
      SendStatus.sending when t.isReconnecting => l10n.sendReconnecting,
      SendStatus.sending => l10n.sendSending,
      SendStatus.done when t.isText => l10n.textSent,
      SendStatus.done => l10n.sendDone(
        t.files.length,
        formatBytes(l10n, t.totalSize),
      ),
      SendStatus.cancelled => l10n.transferCancelled,
      SendStatus.failed => l10n.transferFailed,
    };

/// Asks for the receiver's PIN, then tries `t` again with it.
Future<void> askPinAndRetry(
  BuildContext context,
  WidgetRef ref,
  OutgoingTransfer t,
) async {
  final queue = ref.read(sendQueueProvider.notifier);
  final pin = await showDialog<String>(
    context: context,
    builder: (_) => _PinDialog(name: t.device.name),
  );
  if (pin != null && pin.isNotEmpty) queue.retry(t.id, pin: pin);
}

class _PinDialog extends StatefulWidget {
  const _PinDialog({required this.name});

  final String name;

  @override
  State<_PinDialog> createState() => _PinDialogState();
}

class _PinDialogState extends State<_PinDialog> {
  final _controller = TextEditingController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(context.l10n.pinFor(widget.name)),
    content: TextField(
      controller: _controller,
      autofocus: true,
      obscureText: true,
      keyboardType: TextInputType.number,
      decoration: InputDecoration(labelText: context.l10n.pin),
      onSubmitted: (v) => Navigator.of(context).pop(v),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.of(context).pop(),
        child: Text(context.l10n.cancel),
      ),
      FilledButton(
        onPressed: () => Navigator.of(context).pop(_controller.text),
        child: Text(context.l10n.sendWithPin),
      ),
    ],
  );
}

class _FailureCard extends StatelessWidget {
  const _FailureCard({required this.transfer});

  final OutgoingTransfer transfer;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = context.l10n;
    // A technical detail from the core, in English.
    final detail = transfer.failureMessage ?? '';
    return Card.outlined(
      child: ListTile(
        leading: Icon(Icons.error_outline, color: theme.colorScheme.error),
        title: Text(failureText(l10n, transfer)),
        subtitle:
            transfer.failure == SendFailure.other ||
                transfer.failure == SendFailure.fileError
            ? Text(detail.isEmpty ? l10n.failNoReason : detail)
            : null,
      ),
    );
  }
}

/// What went wrong and what to do about it.
String failureText(AppLocalizations l10n, OutgoingTransfer t) {
  final name = t.device.name;
  return switch (t.failure) {
    SendFailure.declined => l10n.failDeclined(name),
    SendFailure.busy => l10n.failBusy(name),
    SendFailure.pinRequired => l10n.failPinRequired(name),
    SendFailure.rateLimited => l10n.failRateLimited,
    SendFailure.wrongDevice => l10n.failWrongDevice(t.device.ip, name),
    SendFailure.incompatible => l10n.failIncompatible(name),
    SendFailure.outdated => l10n.failOutdated,
    SendFailure.cannotVerify => l10n.failCannotVerify(name),
    SendFailure.textNotSupported => l10n.failTextNotSupported(name),
    SendFailure.noSpace => l10n.failNoSpace,
    SendFailure.unreachable => l10n.failUnreachable(name, t.device.ip),
    SendFailure.fileError => l10n.failFileError,
    SendFailure.ownDevice => l10n.failOwnDevice,
    SendFailure.other || null => l10n.failOther,
  };
}
