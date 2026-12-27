import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../l10n.dart';
import '../screens/groups_screen.dart';
import '../send_flow.dart';
import '../state/device_groups.dart';
import '../state/trusted.dart';

/// Below the list of devices: the user's groups, and the way to tick several devices. Nothing while
/// there is nobody to choose from, or while the user is ticking.
class SeveralDevicesTiles extends ConsumerWidget {
  const SeveralDevicesTiles({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final sendable = ref.watch(sendableProvider);
    final groups = ref.watch(deviceGroupsProvider);
    if (ref.watch(devicePickProvider) != null || sendable.isEmpty) {
      return const SizedBox.shrink();
    }
    if (sendable.length < 2 && groups.isEmpty) return const SizedBox.shrink();
    final l10n = context.l10n;
    return Column(
      children: [
        const Divider(height: 1),
        for (final g in groups)
          _GroupTile(presence: GroupPresence.of(g, sendable)),
        if (sendable.length > 1)
          ListTile(
            leading: const Icon(Icons.checklist),
            title: Text(l10n.severalDevices),
            subtitle: Text(l10n.severalDevicesHint),
            onTap: ref.read(devicePickProvider.notifier).start,
          ),
      ],
    );
  }
}

/// One group. Sends to everyone in it at once if they are all here; otherwise the user sees who is
/// missing before anything goes out.
class _GroupTile extends ConsumerWidget {
  const _GroupTile({required this.presence});

  final GroupPresence presence;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final present = presence.present;
    final everyone = presence.missing.isEmpty;
    return ListTile(
      leading: const Icon(Icons.group_work_outlined),
      title: Text(presence.group.name, overflow: TextOverflow.ellipsis),
      subtitle: Text(
        everyone
            ? memberNames(ref.watch(trustedProvider), presence.group.members)
            : l10n.groupNearby(present.length, presence.group.members.length),
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
      ),
      trailing: Icon(everyone ? Icons.send_outlined : Icons.checklist),
      enabled: present.isNotEmpty,
      onTap: () => everyone
          ? sendToAll(context, ref, present)
          : ref.read(devicePickProvider.notifier).startWith(presence),
    );
  }
}

/// What to do with the ticked devices. Shown for as long as the user is ticking.
class PickBar extends ConsumerWidget {
  const PickBar({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final pick = ref.watch(devicePickProvider);
    if (pick == null) return const SizedBox.shrink();
    final sendable = ref.watch(sendableProvider);
    final picked = ref.watch(pickedDevicesProvider);
    final missing = [
      for (final m in pick.missing)
        if (!sendable.containsKey(m.fingerprint)) m,
    ];
    final theme = Theme.of(context);
    final l10n = context.l10n;
    return Material(
      color: theme.colorScheme.surfaceContainerHigh,
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(l10n.tickDevices, style: theme.textTheme.bodyMedium),
              if (missing.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text(
                    l10n.notNearby(
                      memberNames(ref.watch(trustedProvider), missing),
                    ),
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.error,
                    ),
                  ),
                ),
              const SizedBox(height: 8),
              OverflowBar(
                alignment: MainAxisAlignment.end,
                overflowAlignment: OverflowBarAlignment.end,
                spacing: 8,
                children: [
                  TextButton(
                    onPressed: ref.read(devicePickProvider.notifier).stop,
                    child: Text(l10n.cancel),
                  ),
                  TextButton(
                    onPressed: picked.length < DeviceGroup.minMembers
                        ? null
                        : () => Navigator.of(context).push(
                            MaterialPageRoute<void>(
                              builder: (_) => GroupEditScreen(
                                chosen: [
                                  for (final d in picked) GroupMember.of(d),
                                ],
                              ),
                            ),
                          ),
                    child: Text(l10n.saveAsGroup),
                  ),
                  FilledButton(
                    onPressed: picked.isEmpty
                        ? null
                        : () => sendToAll(context, ref, picked),
                    child: Text(
                      picked.isEmpty
                          ? l10n.send
                          : l10n.sendToCount(picked.length),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The names of `members`, as the user knows them.
String memberNames(
  Map<String, TrustedDevice> trusted,
  List<GroupMember> members,
) =>
    [for (final m in members) trusted[m.fingerprint]?.displayName ?? m.name]
        .join(', ');
