import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../l10n.dart';
import '../state/settings.dart';
import '../widgets/common.dart';

/// The settings that only make sense on Windows: what closing the window does, and
/// notifications (Android has its own page for those).
class DesktopSettings extends ConsumerWidget {
  const DesktopSettings({
    required this.onChanged,
    this.compact = false,
    super.key,
  });

  /// Whether this is in a narrow column of a wide window.
  final bool compact;

  /// Applies and saves the new settings.
  final void Function(AppSettings Function(AppSettings current)) onChanged;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final settings = ref.watch(settingsProvider);
    final l10n = context.l10n;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ListTile(
          leading: const Icon(Icons.close),
          title: Text(l10n.whenClosed),
          subtitle: Text(switch (settings.whenClosed) {
            WhenClosed.ask => l10n.whenClosedAsk,
            WhenClosed.keep => l10n.whenClosedKeep,
            WhenClosed.quit => l10n.whenClosedQuit,
          }),
        ),
        Padding(
          padding: EdgeInsets.fromLTRB(compact ? 16 : 72, 0, 16, 8),
          child: Align(
            alignment: Alignment.centerLeft,
            child: Choices(
              key: const Key('when-closed'),
              compact: compact,
              choices: [
                (value: WhenClosed.ask, label: l10n.askMe, icon: null),
                (value: WhenClosed.keep, label: l10n.keepRunning, icon: null),
                (value: WhenClosed.quit, label: l10n.quit, icon: null),
              ],
              selected: settings.whenClosed,
              onChanged: (choice) =>
                  onChanged((s) => s.copyWith(whenClosed: choice)),
            ),
          ),
        ),
        SwitchListTile(
          key: const Key('notifications-switch'),
          secondary: const Icon(Icons.notifications_outlined),
          title: Text(l10n.notifications),
          subtitle: Text(l10n.notificationsHelp),
          value: settings.notifications,
          onChanged: (on) => onChanged((s) => s.copyWith(notifications: on)),
        ),
      ],
    );
  }
}
