import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../l10n.dart';
import '../state/settings.dart';

/// Hides this device or shows it again, and says so if that did not work.
Future<void> changeHidden(
  BuildContext context,
  WidgetRef ref, {
  required bool on,
}) async {
  final messenger = ScaffoldMessenger.of(context);
  final failed = on ? context.l10n.hidingFailed : context.l10n.showingFailed;
  try {
    await ref.read(settingsProvider.notifier).setHidden(on: on);
  } on Object {
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(failed)));
  }
}
