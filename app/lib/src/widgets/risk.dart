import 'package:material_ui/material_ui.dart';

import '../l10n.dart';
import '../rust/api/types.dart';

/// Says, before the user accepts, that an offer has files that can run code: how many, of what
/// kind, and what to do. It informs and blocks nothing, and takes no space for ordinary offers.
///
/// Expects the files in the order of [riskyFirst], and stops reading at the first ordinary one.
class RiskWarning extends StatelessWidget {
  const RiskWarning({required this.files, required this.trusted, super.key});

  final List<TransferFile> files;

  /// Whether the sender is a trusted device. That proves who sends, not that a file is harmless, so
  /// the warning stays but speaks more softly.
  final bool trusted;

  @override
  Widget build(BuildContext context) {
    final counts = <FileRisk, int>{};
    var total = 0;
    for (final f in files) {
      final risk = f.risk;
      if (risk == null) break;
      counts[risk] = (counts[risk] ?? 0) + 1;
      total++;
    }
    if (total == 0) return const SizedBox.shrink();
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final l10n = context.l10n;
    final text = trusted ? colors.onSurface : colors.onErrorContainer;
    final body = theme.textTheme.bodyMedium?.copyWith(color: text);
    return Card.outlined(
      key: const Key('risk-warning'),
      color: trusted ? null : colors.errorContainer,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(
              Icons.warning_amber,
              color: trusted ? colors.primary : colors.onErrorContainer,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Semantics(
                    header: true,
                    child: Text(
                      l10n.riskTitle(total),
                      style: theme.textTheme.titleMedium?.copyWith(color: text),
                    ),
                  ),
                  for (final MapEntry(key: risk, value: count)
                      in counts.entries)
                    Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child: Text(switch (risk) {
                        FileRisk.disguised => l10n.riskDisguised(count),
                        FileRisk.program => l10n.riskPrograms(count),
                        FileRisk.androidApp => l10n.riskAndroidApps(count),
                        FileRisk.macros => l10n.riskMacros(count),
                        FileRisk.diskImage => l10n.riskDiskImages(count),
                      }, style: body),
                    ),
                  const SizedBox(height: 8),
                  Text(
                    trusted ? l10n.riskAdviceTrusted : l10n.riskAdvice,
                    style: body,
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
