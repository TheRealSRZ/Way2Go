import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../brand.dart';
import '../android/background_transfers.dart' show backgroundHostProvider;
import '../android/notification_settings.dart';
import '../desktop/desktop_settings.dart';
import '../desktop/desktop_shell.dart';
import '../desktop/wide.dart';
import '../l10n.dart';
import '../platform.dart';
import '../state/device_groups.dart';
import '../state/history.dart';
import '../state/language.dart';
import '../state/providers.dart';
import '../state/settings.dart';
import '../state/trusted.dart';
import '../state/updates.dart';
import '../widgets/common.dart';
import '../widgets/hiding.dart';
import '../widgets/trust.dart';
import '../widgets/updates.dart';
import 'groups_screen.dart';
import 'guide_screen.dart';

/// Asks the user for a folder to save into. Returns its path, or null if they cancelled.
/// Throws [FolderNotUsable] when the folder cannot be written to.
typedef FolderPicker = Future<String?> Function();

/// The folder picker the settings screen uses. Tests override it.
final folderPickerProvider = Provider<FolderPicker>(
  (ref) =>
      () => pickSaveFolder(stringsNow(ref.read)),
);

/// The chosen folder cannot hold received files.
class FolderNotUsable implements Exception {
  const FolderNotUsable();
}

/// Lets the user choose a folder, and checks Way2Go can write there.
Future<String?> pickSaveFolder(AppLocalizations l10n) async {
  final uri = await FilePicker.pickDirectory(
    dialogTitle: l10n.saveFolderPicker,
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
  if (path == null || !await canSaveIn(Directory(path))) {
    throw const FolderNotUsable();
  }
  return path;
}

/// Device name, save folder, PIN, theme, language and history.
class SettingsScreen extends ConsumerWidget {
  const SettingsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final settings = ref.watch(settingsProvider);
    final theme = Theme.of(context);
    final l10n = context.l10n;
    final columns = desktopColumns(context, ref);
    final wide = columns > 1;
    final device = (
      l10n.thisDevice,
      <Widget>[
        ListTile(
          leading: const Icon(Icons.badge_outlined),
          title: Text(l10n.deviceName),
          subtitle: Text(settings.deviceName),
          trailing: const Icon(Icons.edit_outlined),
          onTap: () => _rename(context, ref),
        ),
        SwitchListTile(
          key: const Key('hidden-switch'),
          secondary: const Icon(Icons.visibility_off_outlined),
          title: Text(l10n.hideThisDevice),
          subtitle: Text(
            settings.hidden
                ? hiddenExplained(l10n, settings)
                : l10n.hideThisDeviceOff,
          ),
          value: settings.hidden,
          onChanged: (on) => changeHidden(context, ref, on: on),
        ),
      ],
    );
    final receiving = (
      l10n.sectionReceiving,
      <Widget>[
        SwitchListTile(
          key: const Key('receive-switch'),
          secondary: const Icon(Icons.download_outlined),
          title: Text(l10n.receiveFiles),
          subtitle: Text(
            !settings.receiving
                ? l10n.receiveFilesOff
                : settings.hidden
                ? settings.onlyTrusted
                      ? l10n.receiveFilesHiddenOnlyTrusted
                      : l10n.receiveFilesHidden
                : l10n.receiveFilesOn,
          ),
          value: settings.receiving,
          onChanged: (on) => _apply(
            context,
            ref,
            settings.copyWith(receiving: on),
            error: l10n.receivingFailed,
          ),
        ),
        ListTile(
          leading: const Icon(Icons.folder_outlined),
          title: Text(l10n.saveFolder),
          subtitle: Text(settings.saveDir),
          trailing: const Icon(Icons.edit_outlined),
          onTap: () => _chooseFolder(context, ref),
        ),
        SwitchListTile(
          secondary: const Icon(Icons.pin_outlined),
          title: Text(l10n.askForPin),
          subtitle: Text(
            settings.pin.isEmpty ? l10n.askForPinOff : l10n.askForPinOn,
          ),
          value: settings.pin.isNotEmpty,
          onChanged: (on) => on
              ? _setPin(context, ref)
              : _apply(context, ref, settings.copyWith(pin: '')),
        ),
        if (settings.pin.isNotEmpty)
          Padding(
            padding: EdgeInsets.only(left: wide ? 44 : 72),
            child: Align(
              alignment: Alignment.centerLeft,
              child: TextButton(
                onPressed: () => _setPin(context, ref),
                child: Text(l10n.changePin),
              ),
            ),
          ),
        SwitchListTile(
          key: const Key('only-trusted-switch'),
          secondary: const Icon(Icons.verified_user_outlined),
          title: Text(l10n.onlyTrusted),
          subtitle: Text(l10n.onlyTrustedHelp),
          value: settings.onlyTrusted,
          onChanged: (on) =>
              _apply(context, ref, settings.copyWith(onlyTrusted: on)),
        ),
        ListTile(
          leading: const Icon(Icons.devices_outlined),
          title: Text(l10n.trustedDevices),
          subtitle: Text(l10n.trustedCount(ref.watch(trustedProvider).length)),
          trailing: const Icon(Icons.chevron_right),
          onTap: () => openTrustedDevices(context),
        ),
        ListTile(
          leading: const Icon(Icons.group_work_outlined),
          title: Text(l10n.groups),
          subtitle: Text(
            l10n.groupCount(ref.watch(deviceGroupsProvider).length),
          ),
          trailing: const Icon(Icons.chevron_right),
          onTap: () => Navigator.of(
            context,
          ).push(MaterialPageRoute<void>(builder: (_) => const GroupsScreen())),
        ),
      ],
    );
    final background = (
      l10n.sectionBackground,
      <Widget>[
        if (ref.watch(desktopShellProvider) != null)
          DesktopSettings(
            compact: wide,
            onChanged: (next) => _apply(context, ref, next),
          ),
        if (ref.watch(backgroundHostProvider) != null)
          const AndroidNotificationSettings(),
      ],
    );
    final appearance = (
      l10n.sectionAppearance,
      <Widget>[
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
          child: Choices(
            compact: wide,
            choices: [
              (
                value: ThemeMode.system,
                label: l10n.themeSystem,
                icon: Icons.brightness_auto_outlined,
              ),
              (
                value: ThemeMode.light,
                label: l10n.themeLight,
                icon: Icons.light_mode_outlined,
              ),
              (
                value: ThemeMode.dark,
                label: l10n.themeDark,
                icon: Icons.dark_mode_outlined,
              ),
            ],
            selected: settings.themeMode,
            onChanged: (mode) =>
                _apply(context, ref, settings.copyWith(themeMode: mode)),
          ),
        ),
        ListTile(
          key: const Key('language'),
          leading: const Icon(Icons.language),
          title: Text(l10n.language),
          subtitle: Text(_languageName(l10n, settings.language)),
          trailing: const Icon(Icons.edit_outlined),
          onTap: () => _chooseLanguage(context, ref),
        ),
      ],
    );
    final history = (
      l10n.history,
      <Widget>[
        SwitchListTile(
          secondary: const Icon(Icons.history),
          title: Text(l10n.keepTransferHistory),
          subtitle: Text(l10n.keepTransferHistoryHelp),
          value: settings.keepHistory,
          onChanged: (on) =>
              _apply(context, ref, settings.copyWith(keepHistory: on)),
        ),
        if (settings.keepHistory)
          Padding(
            padding: EdgeInsets.fromLTRB(wide ? 16 : 72, 0, 16, 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(l10n.keepEntriesFor, style: theme.textTheme.labelMedium),
                const SizedBox(height: 4),
                Choices(
                  key: const Key('history-retention'),
                  compact: wide,
                  choices: [
                    (
                      value: HistoryRetention.forever,
                      label: l10n.keepForever,
                      icon: null,
                    ),
                    (
                      value: HistoryRetention.month,
                      label: l10n.keepDays(30),
                      icon: null,
                    ),
                    (
                      value: HistoryRetention.week,
                      label: l10n.keepDays(7),
                      icon: null,
                    ),
                  ],
                  selected: settings.historyRetention,
                  onChanged: (choice) => _apply(
                    context,
                    ref,
                    settings.copyWith(historyRetention: choice),
                  ),
                ),
              ],
            ),
          ),
        ListTile(
          leading: const Icon(Icons.delete_outline),
          title: Text(l10n.clearHistory),
          enabled: ref.watch(historyProvider).isNotEmpty,
          onTap: () => confirmClearHistory(context, ref),
        ),
      ],
    );
    final updates = (
      l10n.sectionUpdates,
      <Widget>[
        if (ref.watch(updateCheckAvailableProvider))
          UpdateSettings(
            onChanged: (on) =>
                _apply(context, ref, settings.copyWith(checkUpdates: on)),
          ),
      ],
    );
    final about = (
      l10n.sectionAbout,
      <Widget>[
        ListTile(
          leading: const Icon(Icons.help_outline),
          title: Text(l10n.howWay2GoWorks),
          subtitle: Text(l10n.guideSubtitle),
          trailing: const Icon(Icons.chevron_right),
          onTap: () => openGuide(context),
        ),
        ListTile(
          leading: const Way2GoLogo(size: 24),
          title: Text('Way2Go ${ref.watch(appVersionProvider)}'),
          subtitle: Text(
            [
              l10n.appLicence,
              ref.watch(cryptoSummaryProvider),
            ].where((s) => s.isNotEmpty).join('\n'),
          ),
          isThreeLine: ref.watch(cryptoSummaryProvider).isNotEmpty,
        ),
        ListTile(
          leading: const Icon(Icons.description_outlined),
          title: Text(l10n.openSourceLicences),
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
      ],
    );
    final note = Padding(
      padding: const EdgeInsets.all(16),
      child: Text(l10n.changesNextTransfer, style: theme.textTheme.bodySmall),
    );
    return Scaffold(
      appBar: AppBar(title: Text(l10n.settings)),
      body: wide
          ? _WideSettings(
              columns: columns > 2
                  ? [
                      // So that all of it fits a small laptop without scrolling.
                      [device, appearance, updates],
                      [receiving, about],
                      [background, history],
                    ]
                  : [
                      [device, receiving, background],
                      [appearance, history, updates, about],
                    ],
              note: note,
            )
          : Readable(
              child: ListView(
                padding: const EdgeInsets.symmetric(vertical: 8),
                children: [
                  for (final (title, rows) in [
                    device,
                    receiving,
                    background,
                    appearance,
                    history,
                    updates,
                    about,
                  ])
                    if (rows.isNotEmpty) ...[_Heading(title), ...rows],
                  note,
                ],
              ),
            ),
    );
  }

  Future<void> _rename(BuildContext context, WidgetRef ref) async {
    final current = ref.read(settingsProvider);
    final name = await showDialog<String>(
      context: context,
      builder: (context) => _TextDialog(
        title: context.l10n.deviceName,
        label: context.l10n.deviceNameLabel,
        initial: current.deviceName,
        helper: context.l10n.deviceNameHelp,
        maxLength: AppSettings.maxNameLength,
        validate: (text) =>
            text.trim().isEmpty ? context.l10n.deviceNameEmpty : null,
        action: context.l10n.rename,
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
      builder: (context) => _TextDialog(
        title: current.pin.isEmpty
            ? context.l10n.setPinTitle
            : context.l10n.changePin,
        label: context.l10n.pin,
        initial: '',
        helper: context.l10n.pinHelp,
        maxLength: 8,
        digitsOnly: true,
        validate: (text) => RegExp(r'^\d{4,8}$').hasMatch(text)
            ? null
            : context.l10n.pinInvalid,
        action: context.l10n.savePin,
      ),
    );
    if (pin != null && context.mounted) {
      await _apply(
        context,
        ref,
        current.copyWith(pin: pin),
        error: context.l10n.pinNotSaved,
      );
    }
  }

  Future<void> _chooseLanguage(BuildContext context, WidgetRef ref) async {
    final current = ref.read(settingsProvider);
    final language = await showDialog<AppLanguage>(
      context: context,
      builder: (context) => SimpleDialog(
        title: Text(context.l10n.language),
        children: [
          RadioGroup<AppLanguage>(
            groupValue: current.language,
            onChanged: (choice) => Navigator.pop(context, choice),
            child: Column(
              children: [
                for (final l in AppLanguage.values)
                  RadioListTile(
                    value: l,
                    title: Text(_languageName(context.l10n, l)),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
    if (language != null && context.mounted) {
      await _apply(context, ref, current.copyWith(language: language));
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
              ? context.l10n.folderNotUsableAndroid
              : context.l10n.folderNotUsable,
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
        _tell(context, error ?? context.l10n.settingNotApplied);
      }
    }
  }

  void _tell(BuildContext context, String message) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }
}

/// Each language in its own words, so that nobody has to read the wrong one to find theirs.
String _languageName(AppLocalizations l10n, AppLanguage language) =>
    language.ownName ?? l10n.languageSystem;

/// Asks before clearing the history, and clears it if the user agrees.
Future<void> confirmClearHistory(BuildContext context, WidgetRef ref) async {
  final clear = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(context.l10n.clearHistoryTitle),
      content: Text(context.l10n.clearHistoryBody),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, false),
          child: Text(context.l10n.keepHistory),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, true),
          child: Text(context.l10n.clearHistory),
        ),
      ],
    ),
  );
  if (clear ?? false) ref.read(historyProvider.notifier).clear();
}

/// All settings at once, a card for each part, so that a wide window has nothing to scroll.
class _WideSettings extends StatelessWidget {
  const _WideSettings({required this.columns, required this.note});

  final List<List<(String, List<Widget>)>> columns;
  final Widget note;

  @override
  Widget build(BuildContext context) => ListTileTheme.merge(
    // Closer together than on a phone, where fingers need the room.
    minVerticalPadding: 4,
    visualDensity: const VisualDensity(vertical: -4),
    child: WideColumns(
      columns: [
        for (final parts in columns)
          [
            for (final (title, rows) in parts)
              if (rows.isNotEmpty)
                Card(
                  clipBehavior: Clip.antiAlias,
                  child: Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Padding(
                          padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
                          child: PanelHeading(title),
                        ),
                        ...rows,
                      ],
                    ),
                  ),
                ),
            if (parts == columns.first) note,
          ],
      ],
    ),
  );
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
        helperMaxLines: 4,
        errorText: _error,
        errorMaxLines: 3,
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.of(context).pop(),
        child: Text(context.l10n.cancel),
      ),
      FilledButton(onPressed: _submit, child: Text(widget.action)),
    ],
  );
}
