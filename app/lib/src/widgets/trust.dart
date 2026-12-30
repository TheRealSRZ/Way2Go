import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../l10n.dart';
import '../rust/api/types.dart';
import '../screens/trusted_devices_screen.dart';
import '../state/trusted.dart';
import 'common.dart';

/// A small "Trusted" label for devices the user has verified.
class TrustedBadge extends StatelessWidget {
  const TrustedBadge({super.key});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(Icons.verified_user, size: 16, color: theme.colorScheme.primary),
        const SizedBox(width: 4),
        Text(
          context.l10n.trusted,
          key: const Key('trusted-badge'),
          style: theme.textTheme.labelMedium?.copyWith(
            color: theme.colorScheme.primary,
          ),
        ),
      ],
    );
  }
}

/// Warns that a device is using the name of a trusted device with another identity, or that a
/// trusted device answered with another identity.
class IdentityChangedCard extends StatelessWidget {
  const IdentityChangedCard({required this.trusted, super.key});

  /// The trusted device whose identity no longer matches.
  final TrustedDevice trusted;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Card(
      key: const Key('identity-changed'),
      color: colors.errorContainer,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.gpp_bad_outlined, color: colors.onErrorContainer),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    context.l10n.identityChangedText,
                    style: theme.textTheme.titleSmall?.copyWith(
                      color: colors.onErrorContainer,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              context.l10n.identityChangedAdvice(trusted.displayName),
              style: theme.textTheme.bodySmall?.copyWith(
                color: colors.onErrorContainer,
              ),
            ),
            const SizedBox(height: 8),
            Align(
              alignment: Alignment.centerRight,
              child: TextButton(
                style: TextButton.styleFrom(
                  foregroundColor: colors.onErrorContainer,
                ),
                onPressed: () => openTrustedDevices(context),
                child: Text(context.l10n.openTrustedDevices),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Asks before sending to a device that uses a trusted device's name with another identity.
/// Way2Go does not send to it from here: the user removes the old entry first.
Future<void> showIdentityChangedDialog(
  BuildContext context,
  TrustedDevice trusted,
) => showDialog<void>(
  context: context,
  builder: (context) => AlertDialog(
    icon: const Icon(Icons.gpp_bad_outlined),
    title: Text(context.l10n.identityChanged),
    content: SingleChildScrollView(
      child: Text(
        '${context.l10n.identityChangedText}\n\n'
        '${context.l10n.identityChangedAdvice(trusted.displayName)}',
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: Text(context.l10n.close),
      ),
      FilledButton(
        onPressed: () {
          Navigator.pop(context);
          openTrustedDevices(context);
        },
        child: Text(context.l10n.openTrustedDevices),
      ),
    ],
  ),
);

/// Opens the trusted devices page.
void openTrustedDevices(BuildContext context) {
  Navigator.of(
    context,
  ).push(MaterialPageRoute<void>(builder: (_) => const TrustedDevicesScreen()));
}

/// The verification code for one connection, with what to do about it.
///
/// For a device that is not trusted yet: the code, large, and "Codes match, trust this
/// device". For a trusted device: the Trusted label, and the code on request. When the
/// device uses a trusted device's name with another identity, no trust button: the user must
/// remove the old entry first.
///
/// While the sender's user compares codes ([comparing]) both screens show the code, trusted or
/// not, and nothing else to decide.
class VerificationPanel extends ConsumerStatefulWidget {
  const VerificationPanel({
    required this.code,
    required this.fingerprint,
    required this.name,
    required this.kind,
    this.comparing = false,
    super.key,
  });

  /// This connection's code.
  final String code;

  /// The other device's fingerprint, proven over the same connection as [code].
  final String fingerprint;

  /// The name the other device gave.
  final String name;

  final DeviceKind kind;

  /// Whether the transfer waits for the sender's user to compare this code.
  final bool comparing;

  @override
  ConsumerState<VerificationPanel> createState() => _VerificationPanelState();
}

class _VerificationPanelState extends ConsumerState<VerificationPanel> {
  bool _showCode = false;
  bool _saving = false;

  Future<void> _trust() async {
    final l10n = context.l10n;
    setState(() => _saving = true);
    String? problem;
    try {
      await ref
          .read(trustedProvider.notifier)
          .trust(
            fingerprint: widget.fingerprint,
            name: widget.name,
            kind: widget.kind,
          );
    } on TrustListFull {
      problem = l10n.trustListFull(TrustedDevicesNotifier.limit);
    } on Object {
      problem = l10n.trustNotSaved;
    }
    if (!mounted) return;
    setState(() => _saving = false);
    if (problem != null) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(problem)));
    }
  }

  @override
  Widget build(BuildContext context) {
    final trustedList = ref.watch(trustedProvider);
    final trusted = trustedList[widget.fingerprint];
    final notifier = ref.read(trustedProvider.notifier);
    final impersonated = notifier.impersonated(widget.fingerprint, widget.name);
    final theme = Theme.of(context);
    final l10n = context.l10n;

    if (trusted != null && !widget.comparing) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const TrustedBadge(),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  l10n.verifiedBefore(trusted.displayName),
                  style: theme.textTheme.bodySmall,
                ),
              ),
            ],
          ),
          TextButton(
            onPressed: () => setState(() => _showCode = !_showCode),
            child: Text(_showCode ? l10n.hideCode : l10n.showCode),
          ),
          if (_showCode)
            VerificationCodeCard(code: widget.code, otherName: widget.name),
        ],
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (impersonated != null) ...[
          IdentityChangedCard(trusted: impersonated),
          const SizedBox(height: 8),
        ],
        VerificationCodeCard(code: widget.code, otherName: widget.name),
        if (impersonated == null && !widget.comparing) ...[
          const SizedBox(height: 8),
          Text(
            l10n.trustOnlyIf(widget.name),
            style: theme.textTheme.bodySmall,
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 8),
          Center(
            // An offer can put this page on screen at any moment, right under a finger.
            child: CarefulButton(
              key: ValueKey((widget.fingerprint, widget.code)),
              icon: Icons.verified_user_outlined,
              label: l10n.codesMatchTrust,
              onPressed: _saving ? null : _trust,
            ),
          ),
        ],
      ],
    );
  }
}
