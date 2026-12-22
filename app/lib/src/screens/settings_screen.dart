import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../brand.dart';
import '../desktop/desktop_settings.dart';
import '../desktop/desktop_shell.dart';
import '../platform.dart';
import '../state/history.dart';
import '../state/providers.dart';
import '../state/settings.dart';
import '../state/trusted.dart';
import '../state/updates.dart';
import '../widgets/common.dart';
import '../widgets/trust.dart';
import '../widgets/updates.dart';
import 'guide_screen.dart';

/// Asks the user for a folder to save into. Returns its path, or null if they cancelled.
/// Throws [FolderNotUsable] when the folder cannot be written to.
typedef FolderPicker = Future<String?> Function();

/// The folder picker the settings screen uses. Tests override it.
final folderPickerProvider = Provider<FolderPicker>((ref) => pickSaveFolder);

/// The chosen folder cannot hold received files.
class FolderNotUsable implements Exception {
  const FolderNotUsable();
}

/// Lets the user choose a folder, and checks Way2Go can write there.
Future<String?> pickSaveFolder() async {
  final uri = await FilePicker.pickDirectory(
    dialogTitle: 'Choose where received files go',
  );
  if (uri == null) return null;
  final String? path;
  if (Platform.isAndroid) {
    final downloads = await const AndroidPlatform().publicDownloadsDir();
    path = androidTreeUriToPath(
      uri,
      primaryRoot: downloads == null
          ? '/storage/emulated/0'
          : Directory(downloads).parent.path,
      downloads: downloads,
    );
  } else {
    path = uri.scheme == 'file' ? uri.toFilePath() : null;
  }
  if (path == null || !await isWritableDir(Directory(path))) {
    throw const FolderNotUsable();
  }
  return path;
}

/// Device name, save folder, PIN, theme and history.
class SettingsScreen extends ConsumerWidget {
  const SettingsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final settings = ref.watch(settingsProvider);
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('Settings')),
      body: Readable(
        child: ListView(
          padding: const EdgeInsets.symmetric(vertical: 8),
          children: [
            const _Heading('This device'),
            ListTile(
              leading: const Icon(Icons.badge_outlined),
              title: const Text('Device name'),
              subtitle: Text(settings.deviceName),
              trailing: const Icon(Icons.edit_outlined),
              onTap: () => _rename(context, ref),
            ),
            const _Heading('Receiving'),
            SwitchListTile(
              key: const Key('receive-switch'),
              secondary: const Icon(Icons.download_outlined),
              title: const Text('Receive files'),
              subtitle: Text(
                settings.receiving
                    ? 'Other devices can find this one and offer you files'
                    : 'Off. Other devices cannot find this one or send to it. '
                          'You can still send.',
              ),
              value: settings.receiving,
              onChanged: (on) => _apply(
                context,
                ref,
                settings.copyWith(receiving: on),
                error:
                    'Way2Go could not start receiving. Close other copies of '
                    'Way2Go and try again.',
              ),
            ),
            ListTile(
              leading: const Icon(Icons.folder_outlined),
              title: const Text('Save received files to'),
              subtitle: Text(settings.saveDir),
              trailing: const Icon(Icons.edit_outlined),
              onTap: () => _chooseFolder(context, ref),
            ),
            SwitchListTile(
              secondary: const Icon(Icons.pin_outlined),
              title: const Text('Ask senders for a PIN'),
              subtitle: Text(
                settings.pin.isEmpty
                    ? 'Anyone on your network can offer you files'
                    : 'Senders must enter your PIN first. It is kept in this '
                          "device's secure storage.",
              ),
              value: settings.pin.isNotEmpty,
              onChanged: (on) => on
                  ? _setPin(context, ref)
                  : _apply(context, ref, settings.copyWith(pin: '')),
            ),
            if (settings.pin.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(left: 72),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton(
                    onPressed: () => _setPin(context, ref),
                    child: const Text('Change PIN'),
                  ),
                ),
              ),
            SwitchListTile(
              key: const Key('only-trusted-switch'),
              secondary: const Icon(Icons.verified_user_outlined),
              title: const Text('Only accept from trusted devices'),
              subtitle: const Text(
                'Offers from other devices are declined without asking',
              ),
              value: settings.onlyTrusted,
              onChanged: (on) =>
                  _apply(context, ref, settings.copyWith(onlyTrusted: on)),
            ),
            ListTile(
              leading: const Icon(Icons.devices_outlined),
              title: const Text('Trusted devices'),
              subtitle: Text(_trustedCount(ref.watch(trustedProvider).length)),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => openTrustedDevices(context),
            ),
            if (ref.watch(desktopShellProvider) != null) ...[
              const _Heading('In the background'),
              DesktopSettings(onChanged: (next) => _apply(context, ref, next)),
            ],
            const _Heading('Appearance'),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
              child: SegmentedButton<ThemeMode>(
                segments: const [
                  ButtonSegment(
                    value: ThemeMode.system,
                    label: Text('System'),
                    icon: Icon(Icons.brightness_auto_outlined),
                  ),
                  ButtonSegment(
                    value: ThemeMode.light,
                    label: Text('Light'),
                    icon: Icon(Icons.light_mode_outlined),
                  ),
                  ButtonSegment(
                    value: ThemeMode.dark,
                    label: Text('Dark'),
                    icon: Icon(Icons.dark_mode_outlined),
                  ),
                ],
                selected: {settings.themeMode},
                onSelectionChanged: (mode) => _apply(
                  context,
                  ref,
                  settings.copyWith(themeMode: mode.single),
                ),
              ),
            ),
            const _Heading('History'),
            SwitchListTile(
              secondary: const Icon(Icons.history),
              title: const Text('Keep a transfer history'),
              subtitle: const Text(
                'Names of the first file or folder, the other device and how '
                'each transfer ended. Stays on this device.',
              ),
              value: settings.keepHistory,
              onChanged: (on) =>
                  _apply(context, ref, settings.copyWith(keepHistory: on)),
            ),
            if (settings.keepHistory)
              Padding(
                padding: const EdgeInsets.fromLTRB(72, 0, 16, 8),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Keep entries for',
                      style: theme.textTheme.labelMedium,
                    ),
                    const SizedBox(height: 4),
                    SegmentedButton<HistoryRetention>(
                      key: const Key('history-retention'),
                      segments: const [
                        ButtonSegment(
                          value: HistoryRetention.forever,
                          label: Text('Forever'),
                        ),
                        ButtonSegment(
                          value: HistoryRetention.month,
                          label: Text('30 days'),
                        ),
                        ButtonSegment(
                          value: HistoryRetention.week,
                          label: Text('7 days'),
                        ),
                      ],
                      selected: {settings.historyRetention},
                      onSelectionChanged: (choice) => _apply(
                        context,
                        ref,
                        settings.copyWith(historyRetention: choice.single),
                      ),
                    ),
                  ],
                ),
              ),
            ListTile(
              leading: const Icon(Icons.delete_outline),
              title: const Text('Clear history'),
              enabled: ref.watch(historyProvider).isNotEmpty,
              onTap: () => confirmClearHistory(context, ref),
            ),
            if (ref.watch(updateCheckAvailableProvider)) ...[
              const _Heading('Updates'),
              UpdateSettings(
                onChanged: (on) =>
                    _apply(context, ref, settings.copyWith(checkUpdates: on)),
              ),
            ],
            const _Heading('About'),
            ListTile(
              leading: const Icon(Icons.help_outline),
              title: const Text('How Way2Go works'),
              subtitle: const Text('A short guide to connecting and sending'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => openGuide(context),
            ),
            ListTile(
              leading: const Way2GoLogo(size: 24),
              title: Text('Way2Go ${ref.watch(appVersionProvider)}'),
              subtitle: Text(
                [
                  'Free software under the GNU GPL v3',
                  ref.watch(cryptoSummaryProvider),
                ].where((s) => s.isNotEmpty).join('\n'),
              ),
              isThreeLine: ref.watch(cryptoSummaryProvider).isNotEmpty,
            ),
            ListTile(
              leading: const Icon(Icons.description_outlined),
              title: const Text('Open-source licences'),
              onTap: () => showLicensePage(
                context: context,
                applicationName: 'Way2Go',
                applicationVersion: '${ref.read(appVersionProvider)}',
                applicationIcon: const Padding(
                  padding: EdgeInsets.all(8),
                  child: Way2GoLogo(size: 48),
                ),
              ),
            ),
            const SizedBox(height: 16),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Text(
                'Changes apply to the next transfer.',
                style: theme.textTheme.bodySmall,
              ),
            ),
            const SizedBox(height: 16),
          ],
        ),
      ),
    );
  }

  Future<void> _rename(BuildContext context, WidgetRef ref) async {
    final current = ref.read(settingsProvider);
    final name = await showDialog<String>(
      context: context,
      builder: (_) => _TextDialog(
        title: 'Device name',
        label: 'Name',
        initial: current.deviceName,
        helper: 'Other devices see this name',
        maxLength: AppSettings.maxNameLength,
        validate: (text) =>
            text.trim().isEmpty ? 'Enter a name for this device' : null,
        action: 'Rename',
      ),
    );
    if (name != null && context.mounted) {
      await _apply(context, ref, current.copyWith(deviceName: name.trim()));
    }
  }

  Future<void> _setPin(BuildContext context, WidgetRef ref) async {
    final current = ref.read(settingsProvider);
    final pin = await showDialog<String>(
      context: context,
      builder: (_) => _TextDialog(
        title: current.pin.isEmpty ? 'Set a PIN' : 'Change PIN',
        label: 'PIN',
        initial: '',
        helper: '4 to 8 digits. Tell it to people who send you files.',
        maxLength: 8,
        digitsOnly: true,
        validate: (text) =>
            RegExp(r'^\d{4,8}$').hasMatch(text) ? null : 'Enter 4 to 8 digits',
        action: 'Save PIN',
      ),
    );
    if (pin != null && context.mounted) {
      await _apply(
        context,
        ref,
        current.copyWith(pin: pin),
        error: 'Way2Go could not save the PIN in secure storage. Try again.',
      );
    }
  }

  Future<void> _chooseFolder(BuildContext context, WidgetRef ref) async {
    final current = ref.read(settingsProvider);
    final String? folder;
    try {
      folder = await ref.read(folderPickerProvider)();
    } on FolderNotUsable {
      if (context.mounted) {
        _tell(
          context,
          Platform.isAndroid
              ? 'Way2Go cannot save files in that folder. Choose a folder '
                    'inside Download or Documents.'
              : 'Way2Go cannot save files in that folder. Choose a folder '
                    'you can create files in.',
        );
      }
      return;
    }
    if (folder != null && context.mounted) {
      await _apply(context, ref, current.copyWith(saveDir: folder));
    }
  }

  Future<void> _apply(
    BuildContext context,
    WidgetRef ref,
    AppSettings next, {
    String? error,
  }) async {
    try {
      await ref.read(settingsProvider.notifier).apply(next);
    } on Object {
      if (context.mounted) {
        _tell(
          context,
          error ??
              'Way2Go could not use that setting. Check the folder exists and '
                  'that you can create files in it.',
        );
      }
    }
  }

  void _tell(BuildContext context, String message) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }
}

String _trustedCount(int n) => switch (n) {
  0 => 'None yet',
  1 => '1 device',
  _ => '$n devices',
};

/// Asks before clearing the history, and clears it if the user agrees.
Future<void> confirmClearHistory(BuildContext context, WidgetRef ref) async {
  final clear = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: const Text('Clear transfer history?'),
      content: const Text(
        'This removes the list of past transfers from this device. '
        'Received files stay where they are.',
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, false),
          child: const Text('Keep history'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, true),
          child: const Text('Clear history'),
        ),
      ],
    ),
  );
  if (clear ?? false) ref.read(historyProvider.notifier).clear();
}

class _Heading extends StatelessWidget {
  const _Heading(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 20, 16, 4),
      child: Text(
        text,
        style: theme.textTheme.labelLarge?.copyWith(
          color: theme.colorScheme.primary,
        ),
      ),
    );
  }
}

/// A one-field dialog that pops with the text when it is valid.
class _TextDialog extends StatefulWidget {
  const _TextDialog({
    required this.title,
    required this.label,
    required this.initial,
    required this.helper,
    required this.maxLength,
    required this.validate,
    required this.action,
    this.digitsOnly = false,
  });

  final String title;
  final String label;
  final String initial;
  final String helper;
  final int maxLength;
  final String? Function(String) validate;
  final String action;
  final bool digitsOnly;

  @override
  State<_TextDialog> createState() => _TextDialogState();
}

class _TextDialogState extends State<_TextDialog> {
  late final _controller = TextEditingController(text: widget.initial);
  String? _error;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    final error = widget.validate(_controller.text);
    if (error != null) {
      setState(() => _error = error);
      return;
    }
    Navigator.of(context).pop(_controller.text);
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(widget.title),
    content: TextField(
      controller: _controller,
      autofocus: true,
      maxLength: widget.maxLength,
      keyboardType: widget.digitsOnly ? TextInputType.number : null,
      inputFormatters: widget.digitsOnly
          ? [FilteringTextInputFormatter.digitsOnly]
          : null,
      onChanged: (_) {
        if (_error != null) setState(() => _error = null);
      },
      onSubmitted: (_) => _submit(),
      decoration: InputDecoration(
        labelText: widget.label,
        helperText: widget.helper,
        helperMaxLines: 2,
        errorText: _error,
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.of(context).pop(),
        child: const Text('Cancel'),
      ),
      FilledButton(onPressed: _submit, child: Text(widget.action)),
    ],
  );
}
