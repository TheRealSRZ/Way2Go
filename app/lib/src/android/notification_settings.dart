import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../l10n.dart';
import 'background_transfers.dart';

/// The settings row that says whether Android shows Way2Go's notifications, and opens the Android
/// page to change that. Nothing where [backgroundHostProvider] is null.
class AndroidNotificationSettings extends ConsumerStatefulWidget {
  const AndroidNotificationSettings({super.key});

  @override
  ConsumerState<AndroidNotificationSettings> createState() =>
      _AndroidNotificationSettingsState();
}

class _AndroidNotificationSettingsState
    extends ConsumerState<AndroidNotificationSettings> {
  bool _allowed = true;
  late final AppLifecycleListener _lifecycle;

  @override
  void initState() {
    super.initState();
    // The user may come back from the Android settings with another answer.
    _lifecycle = AppLifecycleListener(onResume: () => unawaited(_check()));
    unawaited(_check());
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    super.dispose();
  }

  Future<void> _check() async {
    final allowed = await ref
        .read(backgroundHostProvider)
        ?.notificationsAllowed();
    if (!mounted || allowed == null || allowed == _allowed) return;
    setState(() => _allowed = allowed);
  }

  @override
  Widget build(BuildContext context) {
    final host = ref.watch(backgroundHostProvider);
    if (host == null) return const SizedBox.shrink();
    final l10n = context.l10n;
    return ListTile(
      key: const Key('android-notifications'),
      leading: Icon(
        _allowed
            ? Icons.notifications_outlined
            : Icons.notifications_off_outlined,
      ),
      title: Text(l10n.notifications),
      subtitle: Text(
        _allowed ? l10n.notificationsAndroidHelp : l10n.notificationsAndroidOff,
      ),
      trailing: const Icon(Icons.open_in_new),
      onTap: () => unawaited(host.openNotificationSettings()),
    );
  }
}
