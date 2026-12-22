import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../format.dart';
import '../rust/api/types.dart';
import '../state/outgoing.dart';
import '../state/trusted.dart';
import '../widgets/common.dart';
import '../widgets/trust.dart';

/// Progress of the current outgoing transfer.
class SendScreen extends ConsumerWidget {
  const SendScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = ref.watch(outgoingProvider);
    if (t == null) {
      return Scaffold(appBar: AppBar(), body: const SizedBox.shrink());
    }
    final notifier = ref.read(outgoingProvider.notifier);
    final theme = Theme.of(context);
    final trusted = ref.watch(trustedProvider)[t.device.fingerprint];
    final name = trusted?.displayName ?? t.device.name;
    final code = t.verificationCode;
    final proven = t.peerFingerprint;

    void close() {
      notifier.dismiss();
      Navigator.of(context).pop();
    }

    return Scaffold(
      appBar: AppBar(title: Text('Send to $name')),
      body: Readable(
        child: ListView(
          padding: const EdgeInsets.all(16),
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
                        _statusText(t),
                        key: const Key('send-status'),
                        style: theme.textTheme.bodyMedium,
                      ),
                    ],
                  ),
                ),
              ],
            ),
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
                  '$name does not know what you are sending yet. It finds out '
                  'once you confirm that the codes match.',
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
            if (t.status == SendStatus.sending || t.status == SendStatus.done)
              OverallProgress(
                done: t.sentBytes,
                total: t.totalSize,
                bytesPerSecond:
                    t.status == SendStatus.sending && !t.isReconnecting
                    ? t.meter.bytesPerSecond
                    : null,
                timeLeft: t.status == SendStatus.sending && !t.isReconnecting
                    ? t.meter.timeLeft(t.totalSize)
                    : null,
              ),
            if (t.status == SendStatus.failed)
              if (trusted != null && t.failure == SendFailure.wrongDevice)
                IdentityChangedCard(trusted: trusted)
              else
                _FailureCard(transfer: t),
            const SizedBox(height: 16),
            if (t.files.isNotEmpty) ...[
              Text(
                '${fileCount(t.files.length)} · ${formatBytes(t.totalSize)}',
                style: theme.textTheme.labelLarge,
              ),
              for (final f in t.files.take(200))
                FileProgressTile(
                  file: f,
                  bytes: t.sent[f.id] ?? 0,
                  done: t.confirmed.contains(f.id),
                ),
              if (t.files.length > 200)
                Text('…and ${t.files.length - 200} more'),
            ],
          ],
        ),
      ),
      bottomNavigationBar: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              if (!t.isOver)
                OutlinedButton(
                  onPressed: notifier.cancel,
                  child: const Text('Cancel transfer'),
                ),
              if (t.status == SendStatus.confirming) ...[
                const SizedBox(width: 8),
                FilledButton(
                  onPressed: notifier.confirmCode,
                  child: const Text('Codes match, send'),
                ),
              ],
              if (t.status == SendStatus.failed) ...[
                TextButton(onPressed: close, child: const Text('Close')),
                const SizedBox(width: 8),
                if (t.failure == SendFailure.pinRequired)
                  FilledButton(
                    onPressed: () => _askPin(context, ref, name),
                    child: const Text('Enter PIN'),
                  )
                // Trying again cannot help until the other device is updated.
                else if (t.failure != SendFailure.outdated &&
                    t.failure != SendFailure.cannotVerify)
                  FilledButton(
                    onPressed: notifier.retry,
                    child: const Text('Try again'),
                  ),
              ],
              if (t.status == SendStatus.done ||
                  t.status == SendStatus.cancelled)
                FilledButton(onPressed: close, child: const Text('Done')),
            ],
          ),
        ),
      ),
    );
  }

  String _statusText(OutgoingTransfer t) => switch (t.status) {
    SendStatus.preparing => 'Getting files ready…',
    SendStatus.connecting => 'Connecting securely…',
    SendStatus.confirming =>
      'Compare the code below with the one on ${t.device.name}',
    SendStatus.waiting => 'Waiting for ${t.device.name} to accept…',
    SendStatus.sending when t.isReconnecting => 'Reconnecting…',
    SendStatus.sending => 'Sending…',
    SendStatus.done =>
      'Sent ${fileCount(t.files.length)} (${formatBytes(t.totalSize)})',
    SendStatus.cancelled => 'Transfer cancelled',
    SendStatus.failed => 'Transfer failed',
  };

  Future<void> _askPin(BuildContext context, WidgetRef ref, String name) async {
    final pin = await showDialog<String>(
      context: context,
      builder: (_) => _PinDialog(name: name),
    );
    if (pin != null && pin.isNotEmpty) {
      ref.read(outgoingProvider.notifier).retry(pin: pin);
    }
  }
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
    title: Text('PIN for ${widget.name}'),
    content: TextField(
      controller: _controller,
      autofocus: true,
      obscureText: true,
      keyboardType: TextInputType.number,
      decoration: const InputDecoration(labelText: 'PIN'),
      onSubmitted: (v) => Navigator.of(context).pop(v),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.of(context).pop(),
        child: const Text('Cancel'),
      ),
      FilledButton(
        onPressed: () => Navigator.of(context).pop(_controller.text),
        child: const Text('Send with PIN'),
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
    return Card.outlined(
      child: ListTile(
        leading: Icon(Icons.error_outline, color: theme.colorScheme.error),
        title: Text(failureText(transfer)),
        subtitle:
            transfer.failure == SendFailure.other ||
                transfer.failure == SendFailure.fileError
            ? Text(transfer.failureMessage ?? '')
            : null,
      ),
    );
  }
}

/// What went wrong and what to do about it.
String failureText(OutgoingTransfer t) {
  final name = t.device.name;
  return switch (t.failure) {
    SendFailure.declined =>
      '$name declined, or did not answer within 2 minutes.',
    SendFailure.busy =>
      '$name is receiving another transfer. Try again when it finishes.',
    SendFailure.pinRequired =>
      '$name needs a PIN to receive files. Enter the PIN set on $name.',
    SendFailure.rateLimited => 'Too many tries. Wait a minute, then try again.',
    SendFailure.wrongDevice =>
      'The device at ${t.device.ip} is not $name. It may have changed address, '
          'or another device may be pretending to be it. Refresh the list and try again.',
    SendFailure.incompatible =>
      '$name runs a Way2Go version this one cannot talk to. Update both apps.',
    SendFailure.outdated =>
      'The other device runs an older Way2Go. '
          'Update both devices to 0.2 or later.',
    SendFailure.cannotVerify =>
      '$name runs Way2Go 0.2.0, which cannot show a code to compare before it '
          'knows what you are sending. Update Way2Go on $name, or pair with its '
          'QR code to send now.',
    SendFailure.noSpace => "The other device doesn't have enough free space.",
    SendFailure.unreachable =>
      'Could not reach $name at ${t.device.ip}. Check that both devices are on '
          'the same Wi-Fi or hotspot and that Way2Go is open on $name. If it is a '
          'Windows PC, its Windows Firewall may be blocking Way2Go: its home '
          'screen shows how to allow it.',
    SendFailure.fileError => 'A file could not be read on this device.',
    SendFailure.ownDevice =>
      'That is this device. Pick another device to send to.',
    SendFailure.other || null => 'Something went wrong.',
  };
}
