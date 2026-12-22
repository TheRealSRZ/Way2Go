import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../format.dart';
import '../handoff.dart';
import '../screens/receive_screen.dart';
import '../state/incoming.dart';
import '../state/ready_files.dart';

/// Returns to the home screen, where the devices are, whenever files are shared or dropped.
///
/// An offer that is waiting for an answer, or a transfer being received, stays on top: the
/// files wait on the home screen behind it.
class HandoffWatcher extends ConsumerWidget {
  const HandoffWatcher({required this.child, super.key});

  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.listen<ReadyFiles?>(readyFilesProvider, (previous, next) {
      if (next == null) return;
      // The home screen already showed this share while it was being copied.
      if (previous != null &&
          previous.shareId != null &&
          previous.shareId == next.shareId) {
        return;
      }
      final incoming = ref.read(incomingProvider);
      final receiving =
          incoming != null &&
          (incoming.isPrompt || incoming.status == IncomingStatus.receiving);
      final receiveRoute = ref.read(receiveRouteProvider);
      Navigator.of(context).popUntil(
        (route) => route.isFirst || (receiving && receiveRoute.owns(route)),
      );
    });
    return child;
  }
}

/// The files waiting for a device, above the device list.
class ReadyFilesCard extends ConsumerWidget {
  const ReadyFilesCard({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final files = ref.watch(readyFilesProvider);
    if (files == null) return const SizedBox.shrink();
    final theme = Theme.of(context);
    final problem = files.problem;
    final title = switch (files) {
      ReadyFiles(isPreparing: true) =>
        'Getting ${itemCount(files.preparing)} ready…',
      ReadyFiles(problem: HandoffProblem.noFiles) => 'No files in that share',
      ReadyFiles(problem: != null) => 'The shared files could not be read',
      _ => '${itemCount(files.paths.length)} ready to send',
    };
    final body = switch (problem) {
      HandoffProblem.noFiles =>
        'Way2Go sends files. To send text or a link, save it as a file first.',
      HandoffProblem.unreadable =>
        'The other app did not let Way2Go read them. Save the files to this '
            'phone, then share them from the Files app.',
      HandoffProblem.noSpace =>
        'This phone needs free space for a temporary copy of shared files. '
            'Free some space, or pick a device below and choose the files there.',
      null when files.isPreparing => null,
      null => 'Choose a device below. ${_names(files.paths)}',
    };
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Card.filled(
        key: const Key('ready-files'),
        clipBehavior: Clip.antiAlias,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (files.isPreparing) const LinearProgressIndicator(),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(
                        problem == null
                            ? Icons.upload_file
                            : Icons.error_outline,
                        color: problem == null
                            ? theme.colorScheme.primary
                            : theme.colorScheme.error,
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Text(title, style: theme.textTheme.titleSmall),
                      ),
                    ],
                  ),
                  if (body != null)
                    Padding(
                      padding: const EdgeInsets.only(left: 36, top: 4),
                      child: Text(
                        body,
                        style: theme.textTheme.bodySmall,
                        maxLines: 4,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  if (files.skipped > 0)
                    Padding(
                      padding: const EdgeInsets.only(left: 36, top: 4),
                      child: Text(
                        '${itemCount(files.skipped)} could not be read and '
                        '${files.skipped == 1 ? 'is' : 'are'} left out.',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.error,
                        ),
                      ),
                    ),
                  Align(
                    alignment: Alignment.centerRight,
                    child: TextButton(
                      onPressed: ref.read(readyFilesProvider.notifier).clear,
                      child: Text(problem == null ? "Don't send" : 'Dismiss'),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// The first few names, so the user can tell these are the right files.
  static String _names(List<String> paths) {
    final names = [for (final p in paths.take(3)) baseName(p)];
    final more = paths.length - names.length;
    return '${names.join(', ')}${more > 0 ? ' and $more more' : ''}';
  }
}

/// Covers the window while files are dragged over it, whatever screen is open.
class DropOverlay extends ConsumerWidget {
  const DropOverlay({required this.child, super.key});

  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final dragging = ref.watch(draggingProvider);
    final colors = Theme.of(context).colorScheme;
    return Stack(
      fit: StackFit.expand,
      children: [
        child,
        if (dragging)
          IgnorePointer(
            child: ColoredBox(
              color: colors.surface.withValues(alpha: 0.92),
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    border: Border.all(color: colors.primary, width: 2),
                    borderRadius: BorderRadius.circular(16),
                  ),
                  child: Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.upload_file,
                          size: 48,
                          color: colors.primary,
                        ),
                        const SizedBox(height: 16),
                        Text(
                          'Drop to send with Way2Go',
                          style: Theme.of(context).textTheme.titleLarge,
                          textAlign: TextAlign.center,
                        ),
                        const SizedBox(height: 4),
                        Text(
                          'You choose the device next.',
                          style: Theme.of(context).textTheme.bodyMedium,
                          textAlign: TextAlign.center,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}
