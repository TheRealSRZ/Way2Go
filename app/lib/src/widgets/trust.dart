import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../rust/api/types.dart';
import '../screens/trusted_devices_screen.dart';
import '../state/trusted.dart';
import 'common.dart';

/// The words of the identity-change warning, the same everywhere it appears.
const identityChangedText =
    "This device's identity changed. It may be a different device or someone "
    'impersonating it.';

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
          'Trusted',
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
                    identityChangedText,
                    style: theme.textTheme.titleSmall?.copyWith(
                      color: colors.onErrorContainer,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              _advice(trusted),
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
                child: const Text('Open trusted devices'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

String _advice(TrustedDevice trusted) =>
    'It is not the ${trusted.displayName} you verified. Do not send or accept '
    'files unless you are sure. If ${trusted.displayName} was reset or '
    'reinstalled, remove it from trusted devices, then compare the codes again.';

/// Asks before sending to a device that uses a trusted device's name with another identity.
/// Way2Go does not send to it from here: the user removes the old entry first.
Future<void> showIdentityChangedDialog(
  BuildContext context,
  TrustedDevice trusted,
) => showDialog<void>(
  context: context,
  builder: (context) => AlertDialog(
    icon: const Icon(Icons.gpp_bad_outlined),
    title: const Text('Identity changed'),
    content: Text('$identityChangedText\n\n${_advice(trusted)}'),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Close'),
      ),
      FilledButton(
        onPressed: () {
          Navigator.pop(context);
          openTrustedDevices(context);
        },
        child: const Text('Open trusted devices'),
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
      problem =
          'You trust ${TrustedDevicesNotifier.limit} devices already. Remove one '
          'you no longer use, then try again.';
    } on Object {
      problem = 'Way2Go could not save the trusted device. Try again.';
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
                  'You verified ${trusted.displayName} before. Way2Go checked '
                  'its identity.',
                  style: theme.textTheme.bodySmall,
                ),
              ),
            ],
          ),
          TextButton(
            onPressed: () => setState(() => _showCode = !_showCode),
            child: Text(
              _showCode ? 'Hide verification code' : 'Show verification code',
            ),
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
            'Trust ${widget.name} only if its screen shows exactly this code. '
            'Next time, Way2Go checks its identity for you.',
            style: theme.textTheme.bodySmall,
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 8),
          Center(
            child: FilledButton.tonalIcon(
              icon: const Icon(Icons.verified_user_outlined),
              label: const Text('Codes match, trust this device'),
              onPressed: _saving ? null : _trust,
            ),
          ),
        ],
      ],
    );
  }
}
