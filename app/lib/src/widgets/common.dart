import 'package:material_ui/material_ui.dart';

import '../format.dart';
import '../rust/api/types.dart';

/// Icon for a kind of device.
IconData deviceIcon(DeviceKind kind) => switch (kind) {
  DeviceKind.desktop => Icons.computer,
  DeviceKind.phone => Icons.smartphone,
  DeviceKind.tablet => Icons.tablet_android,
};

/// Keeps content at a readable width on wide Windows windows.
class Readable extends StatelessWidget {
  const Readable({required this.child, super.key});

  final Widget child;

  @override
  Widget build(BuildContext context) => Align(
    alignment: Alignment.topCenter,
    child: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 640),
      child: child,
    ),
  );
}

/// The verification code, large, with what to do with it.
class VerificationCodeCard extends StatelessWidget {
  const VerificationCodeCard({
    required this.code,
    required this.otherName,
    super.key,
  });

  final String code;
  final String otherName;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card.outlined(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          children: [
            Text('Verification code', style: theme.textTheme.labelLarge),
            const SizedBox(height: 8),
            SelectableText(
              groupCode(code),
              key: const Key('verification-code'),
              textAlign: TextAlign.center,
              style: theme.textTheme.headlineMedium?.copyWith(
                fontFamily: 'monospace',
                letterSpacing: 2,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              'Check that $otherName shows the same code. If it does not, '
              'someone may be in between: cancel.',
              textAlign: TextAlign.center,
              style: theme.textTheme.bodySmall,
            ),
          ],
        ),
      ),
    );
  }
}

/// One file with its own progress bar.
class FileProgressTile extends StatelessWidget {
  const FileProgressTile({
    required this.file,
    required this.bytes,
    this.done = false,
    this.error,
    super.key,
  });

  final TransferFile file;
  final int bytes;
  final bool done;
  final String? error;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final size = file.size.toInt();
    final Widget trailing;
    if (error != null) {
      trailing = Icon(Icons.error_outline, color: theme.colorScheme.error);
    } else if (done) {
      trailing = Icon(Icons.check_circle, color: theme.colorScheme.primary);
    } else {
      trailing = Text(formatBytes(size), style: theme.textTheme.bodySmall);
    }
    return ListTile(
      dense: true,
      leading: const Icon(Icons.insert_drive_file_outlined),
      title: Text(
        '${file.folder ?? ''}${file.name}',
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      subtitle: error != null
          ? Text(
              'Failed: $error',
              style: TextStyle(color: theme.colorScheme.error),
            )
          : done || bytes == 0
          ? null
          : Padding(
              padding: const EdgeInsets.only(top: 4),
              child: LinearProgressIndicator(
                value: size == 0 ? 1 : bytes / size,
              ),
            ),
      trailing: trailing,
    );
  }
}

/// Overall progress: bar, bytes, speed and time left.
class OverallProgress extends StatelessWidget {
  const OverallProgress({
    required this.done,
    required this.total,
    this.bytesPerSecond,
    this.timeLeft,
    super.key,
  });

  final int done;
  final int total;
  final double? bytesPerSecond;
  final Duration? timeLeft;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final details = [
      '${formatBytes(done)} of ${formatBytes(total)}',
      if (bytesPerSecond != null) formatSpeed(bytesPerSecond!),
      if (timeLeft != null) '${formatDuration(timeLeft!)} left',
    ].join(' · ');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        LinearProgressIndicator(value: total == 0 ? null : done / total),
        const SizedBox(height: 8),
        Text(details, style: theme.textTheme.bodyMedium),
      ],
    );
  }
}
