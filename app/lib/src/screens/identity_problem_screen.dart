import 'package:material_ui/material_ui.dart';

import '../brand.dart';
import '../identity_store.dart';
import '../l10n.dart';
import '../widgets/common.dart';

/// Shown instead of the app when this device's identity exists but cannot be read.
///
/// Way2Go never makes a new identity behind the user's back: devices that trusted this one
/// would then see it change. The user can try again (for example after unlocking the phone)
/// or reset the identity on purpose.
class IdentityProblemApp extends StatelessWidget {
  const IdentityProblemApp({
    required this.problem,
    required this.onRetry,
    required this.onReset,
    this.language = AppLanguage.system,
    super.key,
  });

  final IdentityProblem problem;

  /// The saved language setting.
  final AppLanguage language;

  /// Tries to start again.
  final Future<void> Function() onRetry;

  /// Replaces the identity and starts again.
  final Future<void> Function() onReset;

  @override
  Widget build(BuildContext context) => EarlyApp(
    language: language,
    home: IdentityProblemScreen(
      problem: problem,
      onRetry: onRetry,
      onReset: onReset,
    ),
  );
}

/// The page inside [IdentityProblemApp].
class IdentityProblemScreen extends StatefulWidget {
  const IdentityProblemScreen({
    required this.problem,
    required this.onRetry,
    required this.onReset,
    super.key,
  });

  final IdentityProblem problem;
  final Future<void> Function() onRetry;
  final Future<void> Function() onReset;

  @override
  State<IdentityProblemScreen> createState() => _IdentityProblemScreenState();
}

class _IdentityProblemScreenState extends State<IdentityProblemScreen> {
  bool _busy = false;

  String _what(AppLocalizations l10n) => switch (widget.problem) {
    IdentityProblem.unreadable => l10n.identityUnreadable,
    IdentityProblem.missing => l10n.identityMissing,
    IdentityProblem.damaged => l10n.identityDamaged,
  };

  Future<void> _run(Future<void> Function() action) async {
    setState(() => _busy = true);
    await action();
    // On success the whole app is replaced; this only runs if it failed again.
    if (mounted) setState(() => _busy = false);
  }

  Future<void> _confirmReset() async {
    final reset = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(context.l10n.resetIdentityTitle),
        content: Text(context.l10n.resetIdentityBody),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(context.l10n.keepIdentity),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(context).colorScheme.error,
              foregroundColor: Theme.of(context).colorScheme.onError,
            ),
            onPressed: () => Navigator.pop(context, true),
            child: Text(context.l10n.resetIdentity),
          ),
        ],
      ),
    );
    if (reset ?? false) await _run(widget.onReset);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = context.l10n;
    return Scaffold(
      appBar: AppBar(title: const Way2GoTitle()),
      body: Readable(
        child: ListView(
          padding: const EdgeInsets.all(24),
          children: [
            Icon(
              Icons.key_off_outlined,
              size: 40,
              color: theme.colorScheme.error,
            ),
            const SizedBox(height: 16),
            Text(l10n.identityProblemTitle, style: theme.textTheme.titleLarge),
            const SizedBox(height: 8),
            Text(_what(l10n), key: const Key('identity-problem')),
            const SizedBox(height: 8),
            Text(l10n.identityProblemAdvice),
            const SizedBox(height: 24),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                FilledButton(
                  onPressed: _busy ? null : () => _run(widget.onRetry),
                  child: Text(l10n.tryAgain),
                ),
                OutlinedButton(
                  onPressed: _busy ? null : _confirmReset,
                  child: Text(l10n.resetIdentity),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
