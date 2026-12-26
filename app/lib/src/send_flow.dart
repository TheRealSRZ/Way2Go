import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'l10n.dart';
import 'rust/api/types.dart';
import 'screens/write_text_screen.dart';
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

/// What a send can hold.
enum SendKind { files, folder, text }

/// Asks what to send. Returns null if the user cancelled.
typedef KindChooser = Future<SendKind?> Function(BuildContext context);

/// How [sendTo] asks what to send, or null to go straight to the files. Windows has to ask anyway,
/// because its dialogs show either files or folders. On Android that would be one more tap for
/// every file, so text starts with a button of its own on the home screen. Tests override it.
final kindChooserProvider = Provider<KindChooser?>(
  (ref) => Platform.isWindows ? chooseKind : null,
);

/// Files, a folder, or text (without `text`, only the first two).
Future<SendKind?> chooseKind(BuildContext context, {bool text = true}) =>
    showModalBottomSheet<SendKind>(
      context: context,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.insert_drive_file_outlined),
              title: Text(context.l10n.chooseFiles),
              onTap: () => Navigator.pop(context, SendKind.files),
            ),
            ListTile(
              leading: const Icon(Icons.folder_outlined),
              title: Text(context.l10n.chooseFolder),
              onTap: () => Navigator.pop(context, SendKind.folder),
            ),
            if (text)
              ListTile(
                leading: const Icon(Icons.notes),
                title: Text(context.l10n.writeTextOrPasteLink),
                onTap: () => Navigator.pop(context, SendKind.text),
              ),
          ],
        ),
      ),
    );

/// Files on Android; files or a folder on Windows.
Future<List<String>?> pickPaths(BuildContext context) async {
  final kind = Platform.isWindows
      ? await chooseKind(context, text: false)
      : SendKind.files;
  if (kind == null || !context.mounted) return null;
  return _pick(context, folder: kind == SendKind.folder);
}

Future<List<String>?> _pick(
  BuildContext context, {
  required bool folder,
}) async {
  final l10n = context.l10n;
  if (folder) {
    final uri = await FilePicker.pickDirectory(
      dialogTitle: l10n.chooseFolderTitle,
    );
    return uri == null || uri.scheme != 'file' ? null : [uri.toFilePath()];
  }
  if (!context.mounted) return null;
  final files = await _pickFiles(context, l10n.chooseFilesTitle);
  final paths = [
    for (final f in files)
      if (f.path != null) f.path!,
  ];
  return paths.isEmpty ? null : paths;
}

/// Asks for files. On Android the picker then copies each one (see `picked_copies.dart`), which can
/// take a while for a long video, so a dialog says what is going on.
Future<List<PlatformFile>> _pickFiles(
  BuildContext context,
  String title,
) async {
  final navigator = Navigator.of(context, rootNavigator: true);
  Timer? wait;
  Route<void>? busy;
  try {
    return await FilePicker.pickFiles(
      dialogTitle: title,
      onFileLoading: (status) {
        if (status != FilePickerStatus.picking || wait != null) return;
        // Small files are ready before anyone could read it.
        wait = Timer(const Duration(milliseconds: 300), () {
          if (!context.mounted) return;
          final route = busy = DialogRoute<void>(
            context: context,
            barrierDismissible: false,
            builder: (_) => const PreparingDialog(),
          );
          unawaited(navigator.push(route));
        });
      },
    );
  } finally {
    wait?.cancel();
    final route = busy;
    if (route != null && route.isActive) navigator.removeRoute(route);
  }
}

/// Shown while picked files are being copied. Goes away by itself.
class PreparingDialog extends StatelessWidget {
  const PreparingDialog({super.key});

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: false,
    child: AlertDialog(
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(context.l10n.sendPreparing),
          const SizedBox(height: 16),
          const LinearProgressIndicator(),
        ],
      ),
    ),
  );
}

/// Takes the files or text waiting on the home screen, or else asks what to send, puts it in line
/// for `device` and opens the progress screen.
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
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(context.l10n.sharedFilesPreparing)));
    return;
  }
  final handedOver = ref.read(readyFilesProvider.notifier).take();
  final (paths, text) = handedOver == null
      ? await _askWhat(context, ref, device)
      : (handedOver.paths, handedOver.text);
  if (paths == null || !context.mounted) return;
  final id = ref
      .read(sendQueueProvider.notifier)
      .add(
        device,
        paths,
        text: text,
        verified: verified,
        shareId: handedOver?.shareId,
      );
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

/// Asks what to send to `device`: paths, or none and a text. Without paths, the user cancelled.
Future<(List<String>?, String?)> _askWhat(
  BuildContext context,
  WidgetRef ref,
  NearbyDevice device,
) async {
  final ask = ref.read(kindChooserProvider);
  if (ask == null) return (await ref.read(pathPickerProvider)(context), null);
  final kind = await ask(context);
  if (kind == null || !context.mounted) return (null, null);
  if (kind == SendKind.text) {
    final name =
        ref.read(trustedProvider)[device.fingerprint]?.displayName ??
        device.name;
    final text = await writeText(context, deviceName: name);
    return (text == null ? null : const <String>[], text);
  }
  return (await _pick(context, folder: kind == SendKind.folder), null);
}
