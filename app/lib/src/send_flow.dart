import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'rust/api/types.dart';
import 'screens/send_screen.dart';
import 'screens/transfers_screen.dart';
import 'state/outgoing.dart';
import 'state/ready_files.dart';
import 'state/trusted.dart';
import 'widgets/trust.dart';

/// Asks the user what to send. Returns file or folder paths, or null if they cancelled.
typedef PathPicker = Future<List<String>?> Function(BuildContext context);

/// The picker the app uses. Tests override it.
final pathPickerProvider = Provider<PathPicker>((ref) => pickPaths);

/// Files on Android; files or a folder on Windows.
Future<List<String>?> pickPaths(BuildContext context) async {
  var folder = false;
  if (Platform.isWindows) {
    final choice = await showModalBottomSheet<bool>(
      context: context,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.insert_drive_file_outlined),
              title: const Text('Choose files'),
              onTap: () => Navigator.pop(context, false),
            ),
            ListTile(
              leading: const Icon(Icons.folder_outlined),
              title: const Text('Choose a folder'),
              onTap: () => Navigator.pop(context, true),
            ),
          ],
        ),
      ),
    );
    if (choice == null) return null;
    folder = choice;
  }
  if (folder) {
    final uri = await FilePicker.pickDirectory(
      dialogTitle: 'Choose a folder to send',
    );
    return uri == null || uri.scheme != 'file' ? null : [uri.toFilePath()];
  }
  final files = await FilePicker.pickFiles(dialogTitle: 'Choose files to send');
  final paths = [
    for (final f in files)
      if (f.path != null) f.path!,
  ];
  return paths.isEmpty ? null : paths;
}

/// Takes the files that were shared to or dropped on Way2Go, or else asks for some, puts them in
/// line for `device` and opens the progress screen.
///
/// A device using the name of a trusted device with another identity is not sent to: the
/// user is warned instead, and must remove the trusted entry and verify again.
///
/// `verified` is for a device whose QR code or link the user just scanned: its fingerprint is
/// known to be right, so there is no code to compare.
Future<void> sendTo(
  BuildContext context,
  WidgetRef ref,
  NearbyDevice device, {
  bool replace = false,
  bool verified = false,
}) async {
  final impersonated = ref
      .read(trustedProvider.notifier)
      .impersonated(device.fingerprint, device.name);
  if (impersonated != null) {
    await showIdentityChangedDialog(context, impersonated);
    return;
  }
  final ready = ref.read(readyFilesProvider);
  if (ready != null && ready.isPreparing) {
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text(
          'The shared files are still being prepared. Pick the device again '
          'in a moment.',
        ),
      ),
    );
    return;
  }
  final handedOver = ref.read(readyFilesProvider.notifier).take();
  final paths =
      handedOver?.paths ?? await ref.read(pathPickerProvider)(context);
  if (paths == null || !context.mounted) return;
  final id = ref
      .read(sendQueueProvider.notifier)
      .add(device, paths, verified: verified, shareId: handedOver?.shareId);
  // One that has to wait its turn is better seen among the others.
  final waits = ref
      .read(sendQueueProvider)
      .any((t) => t.id == id && t.isQueued);
  final route = MaterialPageRoute<void>(
    builder: (_) => waits ? const TransfersScreen() : SendScreen(id: id),
  );
  if (replace) {
    await Navigator.of(context).pushReplacement(route);
  } else {
    await Navigator.of(context).push(route);
  }
}
