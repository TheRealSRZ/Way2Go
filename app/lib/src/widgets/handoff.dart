import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../format.dart';
import '../handoff.dart';
import '../l10n.dart';
import '../screens/browser_share_screen.dart';
import '../screens/receive_screen.dart';
import '../state/incoming.dart';
import '../state/ready_files.dart';
import 'text.dart';

/// Returns to the home screen, where the devices are, whenever files are shared or dropped.
///
/// An offer that is waiting for an answer, a transfer being received, or a page that browsers can
/// download from stays on top: the files wait on the home screen behind it.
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
      var sharing = false;
      Navigator.of(context).popUntil(
        (route) =>
            route.isFirst ||
            (receiving && receiveRoute.owns(route)) ||
            (sharing = keepsBrowserShare(ref, route)),
      );
      if (sharing) {
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(
            SnackBar(content: Text(context.l10n.browserOthersWait)),
          );
      }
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
    final l10n = context.l10n;
    final problem = files.problem;
    final title = switch (files) {
      ReadyFiles(isPreparing: true) => l10n.itemsPreparing(files.preparing),
      ReadyFiles(problem: HandoffProblem.noFiles) => l10n.shareNoFilesTitle,
      ReadyFiles(problem: HandoffProblem.textTooLong) => l10n.textTooLongTitle,
      ReadyFiles(problem: != null) => l10n.shareFailedTitle,
      ReadyFiles(text: != null) => l10n.textReady,
      _ => l10n.itemsReady(files.paths.length),
    };
    final body = switch (problem) {
      HandoffProblem.noFiles => l10n.shareNoFilesBody,
      HandoffProblem.textTooLong => l10n.textTooLongBody,
      HandoffProblem.unreadable => l10n.shareUnreadableBody,
      HandoffProblem.noSpace => l10n.shareNoSpaceBody,
      null when files.isPreparing => null,
      null when files.text != null => l10n.chooseDeviceForText,
      null => _chooseDevice(l10n, files.paths),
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
                            ? files.text == null
                                  ? Icons.upload_file
                                  : Icons.notes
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
                        // File names can be long; an explanation is shown in full.
                        maxLines: problem == null ? 4 : null,
                        overflow: problem == null
                            ? TextOverflow.ellipsis
                            : null,
                      ),
                    ),
                  if (files.text case final text?) TextPreview(text: text),
                  if (files.skipped > 0)
                    Padding(
                      padding: const EdgeInsets.only(left: 36, top: 4),
                      child: Text(
                        l10n.itemsSkipped(files.skipped),
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.error,
                        ),
                      ),
                    ),
                  Align(
                    alignment: Alignment.centerRight,
                    child: TextButton(
                      onPressed: ref.read(readyFilesProvider.notifier).clear,
                      child: Text(
                        problem == null ? l10n.dontSend : l10n.dismiss,
                      ),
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

  /// Says what is next, with the first few names, so the user can tell these are the right
  /// files.
  static String _chooseDevice(AppLocalizations l10n, List<String> paths) {
    final names = [for (final p in paths.take(3)) baseName(p)];
    final more = paths.length - names.length;
    return more > 0
        ? l10n.chooseDeviceBelowMore(names.join(', '), more)
        : l10n.chooseDeviceBelow(names.join(', '));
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
                          context.l10n.dropToSend,
                          style: Theme.of(context).textTheme.titleLarge,
                          textAlign: TextAlign.center,
                        ),
                        const SizedBox(height: 4),
                        Text(
                          context.l10n.dropThenChoose,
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
