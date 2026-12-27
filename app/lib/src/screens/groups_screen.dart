import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../format.dart';
import '../l10n.dart';
import '../state/device_groups.dart';
import '../state/trusted.dart';
import '../widgets/common.dart';
import '../widgets/several_devices.dart' show memberNames;
import '../widgets/trust.dart';

/// The user's groups of devices: make, change and delete them.
class GroupsScreen extends ConsumerWidget {
  const GroupsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final groups = ref.watch(deviceGroupsProvider);
    final trusted = ref.watch(trustedProvider);
    final theme = Theme.of(context);
    final l10n = context.l10n;
    void edit(DeviceGroup? group) => Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => GroupEditScreen(group: group)),
    );
    return Scaffold(
      appBar: AppBar(title: Text(l10n.groups)),
      body: Readable(
        child: ListView(
          padding: const EdgeInsets.symmetric(vertical: 8),
          children: [
            if (groups.isEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(32, 32, 32, 8),
                child: Column(
                  children: [
                    Icon(
                      Icons.group_work_outlined,
                      size: 40,
                      color: theme.colorScheme.outline,
                    ),
                    const SizedBox(height: 12),
                    Text(
                      l10n.noGroupsTitle,
                      textAlign: TextAlign.center,
                      style: theme.textTheme.titleSmall,
                    ),
                  ],
                ),
              ),
            for (final g in groups)
              ListTile(
                leading: const Icon(Icons.group_work_outlined),
                title: Text(g.name),
                subtitle: Text(
                  memberNames(trusted, g.members),
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                ),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => edit(g),
              ),
            Padding(
              padding: const EdgeInsets.all(16),
              child: Text(
                l10n.groupsExplained,
                textAlign: groups.isEmpty ? TextAlign.center : null,
                style: theme.textTheme.bodySmall,
              ),
            ),
          ],
        ),
      ),
      bottomNavigationBar: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: OverflowBar(
            alignment: MainAxisAlignment.end,
            children: [
              FilledButton.icon(
                icon: const Icon(Icons.add),
                label: Text(l10n.newGroup),
                onPressed: () => edit(null),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Makes a group, or changes `group`.
class GroupEditScreen extends ConsumerStatefulWidget {
  const GroupEditScreen({this.group, this.chosen = const [], super.key});

  /// The one to change, or null for a new one.
  final DeviceGroup? group;

  /// Who is ticked in a new group to begin with.
  final List<GroupMember> chosen;

  @override
  ConsumerState<GroupEditScreen> createState() => _GroupEditScreenState();
}

class _GroupEditScreenState extends ConsumerState<GroupEditScreen> {
  late final _name = TextEditingController(text: widget.group?.name ?? '');
  late final Map<String, GroupMember> _chosen = {
    for (final m in widget.group?.members ?? widget.chosen) m.fingerprint: m,
  };

  /// Everyone who was in the list since the page opened. Nobody leaves it, so that a row never moves
  /// away under a finger when a device goes quiet.
  late final Map<String, GroupMember> _known = {..._chosen};
  String? _nameError;
  bool _tooFew = false;
  bool _saving = false;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final l10n = context.l10n;
    final groups = ref.read(deviceGroupsProvider.notifier);
    final name = _name.text.trim();
    final nameError = name.isEmpty
        ? l10n.groupNameEmpty
        : groups.isTaken(name, id: widget.group?.id)
        ? l10n.groupNameTaken
        : null;
    final tooFew = _chosen.length < DeviceGroup.minMembers;
    setState(() {
      _nameError = nameError;
      _tooFew = tooFew;
    });
    if (nameError != null || tooFew) return;
    await _run(
      () => groups.put(
        id: widget.group?.id,
        name: name,
        members: _chosen.values.toList(),
      ),
    );
  }

  Future<void> _delete(DeviceGroup group) async {
    final sure = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(context.l10n.deleteGroupTitle(group.name)),
        content: Text(context.l10n.deleteGroupBody),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(context.l10n.keepGroup),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(context.l10n.deleteGroup),
          ),
        ],
      ),
    );
    if (sure != true || !mounted) return;
    await _run(() => ref.read(deviceGroupsProvider.notifier).remove(group.id));
  }

  /// Makes a change and closes the page, or says why that did not work.
  Future<void> _run(Future<void> Function() change) async {
    final l10n = context.l10n;
    setState(() => _saving = true);
    String? problem;
    try {
      await change();
    } on GroupListFull {
      problem = l10n.groupListFull(DeviceGroupsNotifier.limit);
    } on Object {
      problem = l10n.changeNotSaved;
    }
    if (!mounted) return;
    if (problem == null) {
      Navigator.of(context).pop();
      return;
    }
    setState(() => _saving = false);
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(problem)));
  }

  @override
  Widget build(BuildContext context) {
    final trusted = ref.watch(trustedProvider);
    final nearby = ref.watch(sendableProvider);
    for (final m in [
      for (final d in trusted.values) GroupMember.ofTrusted(d),
      for (final d in nearby.values) GroupMember.of(d),
    ]) {
      _known.putIfAbsent(m.fingerprint, () => m);
    }
    String nameOf(GroupMember m) =>
        trusted[m.fingerprint]?.displayName ?? m.name;
    final candidates = _known.values.toList()
      ..sort(
        (a, b) => nameOf(a).toLowerCase().compareTo(nameOf(b).toLowerCase()),
      );
    final group = widget.group;
    final theme = Theme.of(context);
    final l10n = context.l10n;
    final full = _chosen.length >= DeviceGroup.maxMembers;
    return Scaffold(
      appBar: AppBar(
        title: Text(group == null ? l10n.newGroup : l10n.editGroup),
      ),
      body: Readable(
        child: ListView(
          padding: const EdgeInsets.symmetric(vertical: 16),
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: TextField(
                controller: _name,
                autofocus: group == null,
                maxLength: DeviceGroup.maxNameLength,
                onChanged: (_) {
                  if (_nameError != null) setState(() => _nameError = null);
                },
                decoration: InputDecoration(
                  labelText: l10n.groupName,
                  errorText: _nameError,
                  errorMaxLines: 3,
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
              child: Text(
                l10n.groupNeedsDevices,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: _tooFew ? theme.colorScheme.error : null,
                ),
              ),
            ),
            for (final m in candidates)
              CheckboxListTile(
                key: ValueKey(m.fingerprint),
                secondary: Icon(deviceIcon(m.kind)),
                title: Text(nameOf(m), overflow: TextOverflow.ellipsis),
                subtitle: trusted.containsKey(m.fingerprint)
                    ? const TrustedBadge()
                    : Text(shortFingerprint(m.fingerprint)),
                value: _chosen.containsKey(m.fingerprint),
                onChanged: full && !_chosen.containsKey(m.fingerprint)
                    ? null
                    : (on) => setState(() {
                        on!
                            ? _chosen[m.fingerprint] = m
                            : _chosen.remove(m.fingerprint);
                        _tooFew = false;
                      }),
              ),
            Padding(
              padding: const EdgeInsets.all(16),
              child: Text(
                l10n.groupsExplained,
                style: theme.textTheme.bodySmall,
              ),
            ),
          ],
        ),
      ),
      bottomNavigationBar: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: OverflowBar(
            alignment: MainAxisAlignment.end,
            overflowAlignment: OverflowBarAlignment.end,
            spacing: 8,
            overflowSpacing: 8,
            children: [
              if (group != null)
                OutlinedButton(
                  onPressed: _saving ? null : () => _delete(group),
                  child: Text(l10n.deleteGroup),
                ),
              FilledButton(
                onPressed: _saving ? null : _save,
                child: Text(l10n.saveGroup),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
