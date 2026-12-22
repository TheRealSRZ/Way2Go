import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../state/settings.dart';
import '../state/updates.dart';
import '../update_check.dart';

/// Looks for a new version when the app starts, when it comes back to the front and when the
/// user turns the setting on. [UpdatesNotifier.checkIfDue] decides whether anything happens.
class UpdateWatcher extends ConsumerStatefulWidget {
  const UpdateWatcher({required this.child, super.key});

  final Widget child;

  @override
  ConsumerState<UpdateWatcher> createState() => _UpdateWatcherState();
}

class _UpdateWatcherState extends ConsumerState<UpdateWatcher> {
  late final AppLifecycleListener _listener;

  @override
  void initState() {
    super.initState();
    _listener = AppLifecycleListener(onResume: _check);
    // After the first frame, so the app is on screen before anything else happens.
    WidgetsBinding.instance.addPostFrameCallback((_) => _check());
  }

  @override
  void dispose() {
    _listener.dispose();
    super.dispose();
  }

  void _check() {
    if (mounted) unawaited(ref.read(updatesProvider.notifier).checkIfDue());
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(
      settingsProvider.select((s) => s.checkUpdates),
      (_, on) => on ? _check() : null,
    );
    return widget.child;
  }
}

/// Says on the home screen that a new version is out, until the user dismisses it.
class UpdateCard extends ConsumerWidget {
  const UpdateCard({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final version = ref.watch(announcedVersionProvider);
    if (version == null) return const SizedBox.shrink();
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Card.outlined(
        key: const Key('update-card'),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(
                    Icons.new_releases_outlined,
                    color: theme.colorScheme.primary,
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      'Way2Go $version is out',
                      style: theme.textTheme.titleSmall,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              Padding(
                padding: const EdgeInsets.only(left: 36),
                child: Text(
                  'You have ${ref.watch(appVersionProvider)}. Way2Go never '
                  'installs updates by itself, so download the new version '
                  'when you are ready.',
                  style: theme.textTheme.bodySmall,
                ),
              ),
              Align(
                alignment: Alignment.centerRight,
                child: Wrap(
                  alignment: WrapAlignment.end,
                  children: [
                    TextButton(
                      onPressed: ref.read(updatesProvider.notifier).dismiss,
                      child: const Text('Dismiss'),
                    ),
                    const _SeeWhatsNew(),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SeeWhatsNew extends ConsumerWidget {
  const _SeeWhatsNew();

  @override
  Widget build(BuildContext context, WidgetRef ref) => TextButton(
    onPressed: () async {
      final messenger = ScaffoldMessenger.of(context);
      if (await ref.read(changelogOpenerProvider)()) return;
      messenger.showSnackBar(
        const SnackBar(
          content: Text(
            'Way2Go could not open your browser. Visit $changelogAddress to '
            'see what is new.',
          ),
        ),
      );
    },
    child: const Text("See what's new"),
  );
}

/// The update settings: the switch, and the installed version with a button to check now.
class UpdateSettings extends ConsumerStatefulWidget {
  const UpdateSettings({required this.onChanged, super.key});

  /// Applies the switch, with the settings screen's own error handling.
  final ValueChanged<bool> onChanged;

  @override
  ConsumerState<UpdateSettings> createState() => _UpdateSettingsState();
}

class _UpdateSettingsState extends ConsumerState<UpdateSettings>
    with AutomaticKeepAliveClientMixin {
  UpdateAnswer? _answer;
  bool _checking = false;

  /// Keeps the answer when the user scrolls away from it.
  @override
  bool get wantKeepAlive => true;

  Future<void> _check() async {
    setState(() {
      _checking = true;
      _answer = null;
    });
    final answer = await ref.read(updatesProvider.notifier).checkNow();
    if (!mounted) return;
    setState(() {
      _checking = false;
      _answer = answer;
    });
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final installed = ref.watch(appVersionProvider);
    final newer = ref.watch(newerVersionProvider);
    final status = switch (_answer) {
      _ when _checking => 'Asking GitHub…',
      UpdateAnswer.unreachable =>
        'Way2Go could not reach GitHub. Check your internet connection and '
            'try again.',
      _ when newer != null =>
        'Way2Go $newer is out. Way2Go never installs updates by itself, so '
            'download the new version when you are ready.',
      UpdateAnswer.upToDate => 'You have the newest version',
      _ => 'Check now asks GitHub once',
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SwitchListTile(
          key: const Key('check-updates-switch'),
          secondary: const Icon(Icons.update),
          title: const Text('Check for new versions'),
          subtitle: const Text(
            'About once a day, Way2Go asks GitHub whether there is a newer '
            'version. GitHub sees your IP address, but nothing about your '
            'files or devices.',
          ),
          value: ref.watch(settingsProvider.select((s) => s.checkUpdates)),
          onChanged: widget.onChanged,
        ),
        ListTile(
          leading: const Icon(Icons.new_releases_outlined),
          title: Text('Version $installed is installed'),
          subtitle: Semantics(liveRegion: true, child: Text(status)),
          trailing: TextButton(
            onPressed: _checking ? null : _check,
            child: const Text('Check now'),
          ),
        ),
        if (newer != null && !_checking && _answer != UpdateAnswer.unreachable)
          const Padding(
            padding: EdgeInsets.only(left: 44),
            child: _SeeWhatsNew(),
          ),
      ],
    );
  }
}
