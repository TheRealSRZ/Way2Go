import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../desktop/wide.dart' show TransferLayout;
import '../l10n.dart';
import '../state/outgoing.dart';
import '../state/trusted.dart';
import '../widgets/common.dart';
import '../widgets/trust.dart';
import 'transfers_screen.dart';

/// The same files or text on their way to several devices.
///
/// The code to compare is on this page, one device after another, so that nobody has to go back and
/// forth between the devices.
class SendGroupScreen extends ConsumerWidget {
  const SendGroupScreen({required this.batch, super.key});

  /// Which ones, see [OutgoingTransfer.batch].
  final int batch;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final group = TransferGroup.ofBatch(ref.watch(sendQueueProvider), batch);
    if (group.transfers.isEmpty) {
      return Scaffold(appBar: AppBar(), body: const SizedBox.shrink());
    }
    final notifier = ref.read(sendQueueProvider.notifier);
    final trusted = ref.watch(trustedProvider);
    final theme = Theme.of(context);
    final l10n = context.l10n;
    final transfers = group.transfers;
    final confirming = group.confirming;
    final code = confirming?.verificationCode;
    final proven = confirming?.peerFingerprint;

    void close() {
      notifier.dismissBatch(batch);
      Navigator.of(context).pop();
    }

    return Scaffold(
      appBar: AppBar(title: Text(l10n.sendToCount(transfers.length))),
      body: TransferLayout(
        title: l10n.devices,
        itemCount: transfers.length,
        itemBuilder: (context, i) => GroupTransferRow(
          key: ValueKey(transfers[i].id),
          transfer: transfers[i],
          codeShown: true,
        ),
        header: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              sentItems(l10n, transfers.first),
              style: theme.textTheme.titleMedium,
            ),
            const SizedBox(height: 4),
            Text(
              l10n.sentToSome(group.sent, transfers.length),
              key: const Key('group-status'),
              style: theme.textTheme.bodyMedium,
            ),
            const SizedBox(height: 16),
            if (confirming != null && code != null && proven != null) ...[
              Text(
                l10n.sendConfirming(
                  trusted[proven]?.displayName ?? confirming.device.name,
                ),
                style: theme.textTheme.titleSmall,
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 8),
              VerificationPanel(
                // Nothing of the device before carries over.
                key: ValueKey(confirming.run),
                code: code,
                fingerprint: proven,
                name: confirming.device.name,
                kind: confirming.device.kind,
                comparing: true,
              ),
              const SizedBox(height: 8),
              Text(
                l10n.receiverDoesNotKnow(confirming.device.name),
                style: theme.textTheme.bodySmall,
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 12),
              OverflowBar(
                alignment: MainAxisAlignment.center,
                overflowAlignment: OverflowBarAlignment.center,
                spacing: 8,
                overflowSpacing: 8,
                children: [
                  OutlinedButton(
                    onPressed: () => notifier.cancel(confirming.id),
                    child: Text(l10n.skipDevice),
                  ),
                  // The next code can take the place of this one right after it was confirmed.
                  CarefulButton(
                    key: ValueKey(confirming.run),
                    onPressed: () => notifier.confirmCode(confirming.id),
                    label: l10n.codesMatchSend,
                  ),
                ],
              ),
              const SizedBox(height: 16),
            ],
            if (group.percent != null)
              OverallProgress(
                done: group.sentBytes,
                total: group.totalBytes,
                bytesPerSecond: group.steadySpeed,
              )
            else if (!group.isOver && confirming == null)
              const LinearProgressIndicator(),
          ],
        ),
      ),
      bottomNavigationBar: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: OverflowBar(
            alignment: MainAxisAlignment.end,
            overflowAlignment: OverflowBarAlignment.end,
            spacing: 8,
            overflowSpacing: 8,
            children: [
              if (!group.isOver)
                OutlinedButton(
                  onPressed: () => notifier.cancelBatch(batch),
                  child: Text(l10n.cancelAll),
                )
              else if (group.failed > 0)
                TextButton(onPressed: close, child: Text(l10n.close))
              else
                FilledButton(onPressed: close, child: Text(l10n.done)),
              // One alone has a button of its own in the list.
              if (group.retriable > 1)
                FilledButton(
                  onPressed: () => notifier.retryBatch(batch),
                  child: Text(l10n.tryCountAgain(group.retriable)),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
