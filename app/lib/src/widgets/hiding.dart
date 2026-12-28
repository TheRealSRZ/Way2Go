import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../l10n.dart';
import '../state/hiding.dart';
import '../state/settings.dart';

/// What it means that this device is hidden, with the other settings as they are.
String hiddenExplained(AppLocalizations l10n, AppSettings settings) =>
    !settings.receiving
    ? l10n.hiddenBodyNotReceiving
    : settings.onlyTrusted
    ? l10n.hiddenBodyOnlyTrusted
    : l10n.hiddenBody;

/// Hides this device or shows it again, and says so if that did not work.
Future<void> changeHidden(
  BuildContext context,
  WidgetRef ref, {
  required bool on,
}) async {
  final messenger = ScaffoldMessenger.of(context);
  final l10n = context.l10n;
  var failed = false;
  try {
    await ref.read(settingsProvider.notifier).setHidden(on: on);
  } on Object {
    failed = true;
  }
  if (!context.mounted) return;
  final message = switch (ref.read(hidingProvider)) {
    // As it was before.
    HidingStatus.off when failed && on => l10n.hidingFailed,
    HidingStatus.hidden when failed && !on => l10n.showingFailed,
    HidingStatus.unsure => l10n.hidingUnsureTitle,
    _ => failed ? l10n.hidingUnsureTitle : null,
  };
  if (message == null) return;
  messenger
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(message)));
}
