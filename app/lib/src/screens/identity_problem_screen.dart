import 'package:material_ui/material_ui.dart';

import '../brand.dart';
import '../identity_store.dart';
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
    super.key,
  });

  final IdentityProblem problem;

  /// Tries to start again.
  final Future<void> Function() onRetry;

  /// Replaces the identity and starts again.
  final Future<void> Function() onReset;

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'Way2Go',
    theme: way2goTheme(Brightness.light),
    darkTheme: way2goTheme(Brightness.dark),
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

  String get _what => switch (widget.problem) {
    IdentityProblem.unreadable =>
      "Way2Go could not open this device's secure storage, where its identity "
          'is kept.',
    IdentityProblem.missing =>
      "This device's identity is missing from secure storage. This can happen "
          'after restoring a backup, or after moving Way2Go to another phone '
          'or PC.',
    IdentityProblem.damaged => "This device's stored identity is damaged.",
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
        title: const Text("Reset this device's identity?"),
        content: const Text(
          'Way2Go makes a new identity for this device. Devices that trusted '
          'it will warn that its identity changed, and must remove it and '
          'compare codes again. Settings, history and received files stay.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Keep current identity'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(context).colorScheme.error,
              foregroundColor: Theme.of(context).colorScheme.onError,
            ),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Reset identity'),
          ),
        ],
      ),
    );
    if (reset ?? false) await _run(widget.onReset);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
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
            Text(
              "This device's identity cannot be used",
              style: theme.textTheme.titleLarge,
            ),
            const SizedBox(height: 8),
            Text(_what, key: const Key('identity-problem')),
            const SizedBox(height: 8),
            const Text(
              'Try again first, for example after unlocking this device. If '
              'that does not help, reset the identity. Way2Go never does that '
              'on its own.',
            ),
            const SizedBox(height: 24),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                FilledButton(
                  onPressed: _busy ? null : () => _run(widget.onRetry),
                  child: const Text('Try again'),
                ),
                OutlinedButton(
                  onPressed: _busy ? null : _confirmReset,
                  child: const Text('Reset identity'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
