import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../format.dart';
import '../l10n.dart';
import '../screens/history_screen.dart' show formatWhen;
import '../screens/received_text_screen.dart';
import '../state/received_texts.dart';
import '../state/trusted.dart';
import '../text_tools.dart';

/// The first lines of text that is about to be sent. It may come from another app, so the user has
/// to see it before choosing who gets it.
class TextPreview extends StatelessWidget {
  const TextPreview({required this.text, super.key});

  final String text;

  /// More than fits, and little enough to lay out at once.
  static const _maxChars = 400;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(left: 36, top: 8),
      child: Text(
        visibleName(text.trim().characters.take(_maxChars).string),
        key: const Key('text-preview'),
        style: theme.textTheme.bodyMedium,
        maxLines: 4,
        overflow: TextOverflow.ellipsis,
      ),
    );
  }
}

/// The texts that arrived and that the user is not done with, on the home screen. Says who they
/// are from and not what they say, because others may see the screen.
class ReceivedTextsCard extends ConsumerStatefulWidget {
  const ReceivedTextsCard({super.key});

  @override
  ConsumerState<ReceivedTextsCard> createState() => _ReceivedTextsCardState();
}

class _ReceivedTextsCardState extends ConsumerState<ReceivedTextsCard> {
  /// More than this many would push the devices off the screen.
  static const _few = 2;

  bool _all = false;

  @override
  Widget build(BuildContext context) {
    final texts = ref.watch(receivedTextsProvider);
    if (texts.isEmpty) return const SizedBox.shrink();
    final trusted = ref.watch(trustedProvider);
    final l10n = context.l10n;
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Card.filled(
        key: const Key('received-texts'),
        clipBehavior: Clip.antiAlias,
        child: Column(
          children: [
            for (final t in _all ? texts : texts.take(_few))
              ListTile(
                key: ValueKey(t.session),
                leading: const Icon(Icons.notes),
                title: Text(
                  l10n.textFrom(
                    trusted[t.fingerprint]?.displayName ?? t.senderName,
                  ),
                ),
                subtitle: Text(formatWhen(context, t.time)),
                trailing: IconButton(
                  tooltip: l10n.dismiss,
                  icon: const Icon(Icons.close),
                  onPressed: () => ref
                      .read(receivedTextsProvider.notifier)
                      .remove(t.session),
                ),
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => ReceivedTextScreen(message: t),
                  ),
                ),
              ),
            if (!_all && texts.length > _few)
              TextButton(
                onPressed: () => setState(() => _all = true),
                child: Text(l10n.showAllTexts(texts.length)),
              ),
          ],
        ),
      ),
    );
  }
}

/// Copies `text` when pressed, and says so for a moment.
class CopyButton extends ConsumerStatefulWidget {
  const CopyButton({required this.text, super.key});

  final String text;

  @override
  ConsumerState<CopyButton> createState() => _CopyButtonState();
}

class _CopyButtonState extends ConsumerState<CopyButton> {
  Timer? _timer;

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _copy() async {
    await ref.read(textToolsProvider).copy(widget.text);
    if (!mounted) return;
    _timer?.cancel();
    setState(() {
      _timer = Timer(
        const Duration(seconds: 2),
        () => setState(() => _timer = null),
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    final copied = _timer != null;
    return OutlinedButton.icon(
      icon: Icon(copied ? Icons.check : Icons.copy),
      label: Semantics(
        liveRegion: copied,
        child: Text(copied ? context.l10n.textCopied : context.l10n.copyText),
      ),
      onPressed: _copy,
    );
  }
}

/// Text from another device, to read and to select from. Nothing in it can be tapped.
class ReceivedTextBody extends ConsumerWidget {
  const ReceivedTextBody({required this.text, super.key});

  final String text;

  @override
  Widget build(BuildContext context, WidgetRef ref) => SelectableText(
    text,
    key: const Key('received-text'),
    style: Theme.of(context).textTheme.bodyLarge,
    // Only what copies here. The usual menu also hands the selection to other apps and to web
    // searches, and its own Copy would not mark the text as sensitive on Android.
    contextMenuBuilder: (context, state) {
      final selected = state.textEditingValue.selection.textInside(
        state.textEditingValue.text,
      );
      return AdaptiveTextSelectionToolbar.buttonItems(
        anchors: state.contextMenuAnchors,
        buttonItems: [
          if (selected.isNotEmpty)
            ContextMenuButtonItem(
              type: ContextMenuButtonType.copy,
              onPressed: () {
                unawaited(ref.read(textToolsProvider).copy(selected));
                state.hideToolbar();
              },
            ),
          if (state.selectAllEnabled)
            ContextMenuButtonItem(
              type: ContextMenuButtonType.selectAll,
              onPressed: () => state.selectAll(SelectionChangedCause.toolbar),
            ),
        ],
      );
    },
  );
}
