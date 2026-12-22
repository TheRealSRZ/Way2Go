import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../state/settings.dart';

/// The settings that only make sense on Windows: what closing the window does, and
/// notifications (Android has its own page for those).
class DesktopSettings extends ConsumerWidget {
  const DesktopSettings({required this.onChanged, super.key});

  /// Applies and saves the new settings.
  final ValueChanged<AppSettings> onChanged;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final settings = ref.watch(settingsProvider);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ListTile(
          leading: const Icon(Icons.close),
          title: const Text('When I close the window'),
          subtitle: Text(switch (settings.whenClosed) {
            WhenClosed.ask => 'Way2Go asks what to do',
            WhenClosed.keep =>
              'Way2Go stays in the notification area and can receive files',
            WhenClosed.quit =>
              'Way2Go stops, and receives nothing until you open it',
          }),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(72, 0, 16, 8),
          child: Align(
            alignment: Alignment.centerLeft,
            child: SegmentedButton<WhenClosed>(
              key: const Key('when-closed'),
              segments: const [
                ButtonSegment(value: WhenClosed.ask, label: Text('Ask me')),
                ButtonSegment(
                  value: WhenClosed.keep,
                  label: Text('Keep running'),
                ),
                ButtonSegment(value: WhenClosed.quit, label: Text('Quit')),
              ],
              selected: {settings.whenClosed},
              onSelectionChanged: (choice) =>
                  onChanged(settings.copyWith(whenClosed: choice.single)),
            ),
          ),
        ),
        SwitchListTile(
          key: const Key('notifications-switch'),
          secondary: const Icon(Icons.notifications_outlined),
          title: const Text('Notifications'),
          subtitle: const Text(
            'Tells you about incoming files and finished transfers when '
            'another window is in front',
          ),
          value: settings.notifications,
          onChanged: (on) => onChanged(settings.copyWith(notifications: on)),
        ),
      ],
    );
  }
}
