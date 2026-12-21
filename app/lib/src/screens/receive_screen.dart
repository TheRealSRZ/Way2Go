import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../format.dart';
import '../state/incoming.dart';
import '../state/providers.dart';
import '../state/trusted.dart';
import '../widgets/common.dart';
import '../widgets/trust.dart';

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
    final saveDir = ref.watch(saveDirProvider);
    final trusted = ref.watch(trustedProvider)[t.fingerprint];

    void close() {
      notifier.dismiss();
      Navigator.of(context).pop();
    }

    return Scaffold(
      appBar: AppBar(
        title: Text('From ${trusted?.displayName ?? t.senderName}'),
      ),
      body: Readable(
        child: ListView(
          padding: const EdgeInsets.all(16),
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
                        _headline(t),
                        key: const Key('receive-status'),
                        style: theme.textTheme.titleMedium,
                      ),
                      if (trusted != null)
                        const TrustedBadge()
                      else
                        Text(
                          'Not verified yet · Fingerprint '
                          '${shortFingerprint(t.fingerprint)}',
                          style: theme.textTheme.bodySmall,
                        ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 16),
            if (t.status != IncomingStatus.cancelled)
              VerificationPanel(
                code: t.verificationCode,
                fingerprint: t.fingerprint,
                name: t.senderName,
                kind: t.senderKind,
              ),
            const SizedBox(height: 8),
            if (t.status == IncomingStatus.receiving ||
                t.status == IncomingStatus.finished)
              OverallProgress(
                done: t.receivedBytes,
                total: t.totalSize,
                bytesPerSecond:
                    t.status == IncomingStatus.receiving && !t.waitingForSender
                    ? t.meter.bytesPerSecond
                    : null,
                timeLeft:
                    t.status == IncomingStatus.receiving && !t.waitingForSender
                    ? t.meter.timeLeft(t.totalSize)
                    : null,
              ),
            if (t.status == IncomingStatus.finished && saveDir.isNotEmpty) ...[
              const SizedBox(height: 12),
              Text('Saved in', style: theme.textTheme.labelMedium),
              SelectableText(saveDir),
            ],
            const SizedBox(height: 16),
            Text(
              '${fileCount(t.files.length)} · ${formatBytes(t.totalSize)}',
              style: theme.textTheme.labelLarge,
            ),
            for (final f in t.files.take(200))
              FileProgressTile(
                file: f,
                bytes: t.received[f.id] ?? 0,
                done: t.saved.containsKey(f.id),
                error: t.failed[f.id],
              ),
            if (t.files.length > 200) Text('…and ${t.files.length - 200} more'),
          ],
        ),
      ),
      bottomNavigationBar: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: switch (t.status) {
              IncomingStatus.asking => [
                OutlinedButton(
                  onPressed: () {
                    notifier.decline();
                    close();
                  },
                  child: const Text('Decline'),
                ),
                const SizedBox(width: 8),
                FilledButton(
                  onPressed: notifier.accept,
                  child: const Text('Accept'),
                ),
              ],
              IncomingStatus.receiving => [
                OutlinedButton(
                  onPressed: notifier.cancel,
                  child: const Text('Cancel transfer'),
                ),
              ],
              IncomingStatus.finished || IncomingStatus.cancelled => [
                FilledButton(onPressed: close, child: const Text('Done')),
              ],
            },
          ),
        ),
      ),
    );
  }

  String _headline(IncomingTransfer t) {
    final what = '${fileCount(t.files.length)} (${formatBytes(t.totalSize)})';
    return switch (t.status) {
      IncomingStatus.asking => '${t.senderName} wants to send you $what',
      IncomingStatus.receiving when t.waitingForSender =>
        'Waiting for the sender to reconnect…',
      IncomingStatus.receiving => 'Receiving $what',
      IncomingStatus.finished when t.failed.isEmpty => 'Received $what',
      IncomingStatus.finished =>
        'Received ${t.saved.length} of ${fileCount(t.files.length)}; '
            '${t.failed.length} failed',
      IncomingStatus.cancelled when t.cancelledByPeer =>
        '${t.senderName} cancelled the transfer',
      IncomingStatus.cancelled => 'Transfer cancelled',
    };
  }
}
