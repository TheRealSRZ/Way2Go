import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../brand.dart';
import '../l10n.dart';
import '../rust/api/types.dart';
import '../state/received_texts.dart';
import '../state/trusted.dart';
import '../text_tools.dart';
import '../widgets/common.dart';
import '../widgets/text.dart';

/// Text from another device, after the user accepted it.
class ReceivedTextScreen extends ConsumerWidget {
  const ReceivedTextScreen({required this.message, super.key});

  final IncomingMessage message;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final text = message.text;
    final trusted = ref.watch(trustedProvider)[message.fingerprint];
    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.textFrom(trusted?.displayName ?? message.senderName)),
      ),
      body: Readable(
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            if (text.link case final link?) ...[
              _LinkCard(link: link),
              const SizedBox(height: 16),
            ],
            ReceivedTextBody(text: text.text),
            const SizedBox(height: 16),
            if (text.hidden > 0)
              Padding(
                padding: const EdgeInsets.only(bottom: 4),
                child: Text(
                  l10n.hiddenLeftOut(text.hidden),
                  style: theme.textTheme.bodySmall,
                ),
              ),
            Text(l10n.textNotSaved, style: theme.textTheme.bodySmall),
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
              CopyButton(text: text.text),
              // It takes the place of "Accept", where a double click would hit it, and the text is
              // gone after this.
              CarefulButton(
                key: ValueKey(message.session),
                onPressed: () {
                  Navigator.of(context).pop();
                  ref
                      .read(receivedTextsProvider.notifier)
                      .remove(message.session);
                },
                label: l10n.done,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Where the link leads, and the button that opens it. The site is the one in the address that
/// opens, worked out by the core, and is always shown in full: a long name must not hide its end,
/// which is what counts.
class _LinkCard extends ConsumerWidget {
  const _LinkCard({required this.link});

  final TextLink link;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    return Card.outlined(
      key: const Key('link-card'),
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(l10n.linkLeadsTo, style: theme.textTheme.bodySmall),
            const SizedBox(height: 4),
            Text(
              link.host,
              key: const Key('link-host'),
              textDirection: TextDirection.ltr,
              style: codeStyle(theme.textTheme.titleMedium),
            ),
            const SizedBox(height: 12),
            Align(
              alignment: Alignment.centerRight,
              child: FilledButton.tonalIcon(
                icon: const Icon(Icons.open_in_browser),
                label: Text(l10n.openLink),
                onPressed: () async {
                  final messenger = ScaffoldMessenger.of(context);
                  if (await ref.read(textToolsProvider).openLink(link)) return;
                  messenger
                    ..hideCurrentSnackBar()
                    ..showSnackBar(SnackBar(content: Text(l10n.linkNotOpened)));
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}
