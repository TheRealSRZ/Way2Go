import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../json_store.dart';
import '../rust/api/types.dart';
import 'name_key.dart';
import 'nearby.dart';
import 'trusted.dart';

/// One device of a [DeviceGroup].
///
/// Being in a group says nothing about trust: it only spares the user ticking the same devices again.
/// Sending to one that is not trusted still asks to compare codes.
@immutable
class GroupMember {
  const GroupMember({
    required this.fingerprint,
    required this.name,
    required this.kind,
  });

  GroupMember.of(NearbyDevice device)
    : this(
        fingerprint: device.fingerprint,
        name: _clip(device.name, TrustedDevice.maxNameLength),
        kind: device.kind,
      );

  GroupMember.ofTrusted(TrustedDevice device)
    : this(
        fingerprint: device.fingerprint,
        name: device.displayName,
        kind: device.kind,
      );

  /// Full 64-character lowercase hex fingerprint.
  final String fingerprint;

  /// The name it had when it was put in the group, for when it is not nearby.
  final String name;

  final DeviceKind kind;

  Map<String, Object?> toJson() => {
    'fp': fingerprint,
    'name': name,
    'kind': kind.name,
  };

  /// Reads one saved member; null if it is damaged.
  static GroupMember? fromJson(Object? json) {
    if (json is! Map) return null;
    final fingerprint = json['fp'];
    final name = json['name'];
    if (fingerprint is! String ||
        !TrustedDevice.isFingerprint(fingerprint) ||
        name is! String) {
      return null;
    }
    return GroupMember(
      fingerprint: fingerprint,
      name: _clip(name, TrustedDevice.maxNameLength),
      kind: DeviceKind.values.firstWhere(
        (k) => k.name == json['kind'],
        orElse: () => DeviceKind.desktop,
      ),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is GroupMember &&
      other.fingerprint == fingerprint &&
      other.name == name &&
      other.kind == kind;

  @override
  int get hashCode => Object.hash(fingerprint, name, kind);
}

/// Devices the user often sends to together, under a name.
@immutable
class DeviceGroup {
  const DeviceGroup({
    required this.id,
    required this.name,
    required this.members,
  });

  /// Stays the same when the group is renamed. Only means something on this device.
  final int id;

  final String name;
  final List<GroupMember> members;

  /// Longest name, in characters.
  static const maxNameLength = 40;

  /// The most devices in one group.
  static const maxMembers = 50;

  /// Fewer would not be a group.
  static const minMembers = 2;

  Map<String, Object?> toJson() => {
    'id': id,
    'name': name,
    'members': [for (final m in members) m.toJson()],
  };

  /// Reads one saved group without its damaged members; null if there is nothing left to use.
  static DeviceGroup? fromJson(Object? json) {
    if (json is! Map) return null;
    final id = json['id'];
    final name = json['name'];
    final list = json['members'];
    if (id is! int || name is! String || list is! List) return null;
    final trimmed = name.trim();
    final seen = <String>{};
    final members = [
      for (final item in list.take(maxMembers))
        if (GroupMember.fromJson(item) case final member?
            when seen.add(member.fingerprint))
          member,
    ];
    if (trimmed.isEmpty || members.isEmpty) return null;
    return DeviceGroup(
      id: id,
      name: _clip(trimmed, maxNameLength),
      members: members,
    );
  }
}

/// At most `max` characters, never half of one that takes two code units.
String _clip(String text, int max) =>
    text.length <= max ? text : String.fromCharCodes(text.runes.take(max));

/// Thrown when the user tries to save more than [DeviceGroupsNotifier.limit] groups.
class GroupListFull implements Exception {
  const GroupListFull();
}

/// Where groups are saved. Overridden in `main` and in tests.
final groupStoreProvider = Provider<JsonStore>((ref) => MemoryJsonStore());

/// The groups the app started with. Overridden in `main` and in tests.
final initialGroupsProvider = Provider<List<DeviceGroup>>((ref) => const []);

/// Reads the saved groups, skipping damaged ones and anything past the limit.
Future<List<DeviceGroup>> loadGroups(JsonStore store) async {
  final json = await store.read();
  final list = json is Map ? json['groups'] : null;
  if (list is! List) return const [];
  final seen = <int>{};
  return [
    for (final item in list.take(DeviceGroupsNotifier.limit))
      if (DeviceGroup.fromJson(item) case final group? when seen.add(group.id))
        group,
  ];
}

/// The user's groups, sorted by name.
class DeviceGroupsNotifier extends Notifier<List<DeviceGroup>> {
  /// The most groups kept, so that the home screen and the file stay small.
  static const limit = 20;

  @override
  List<DeviceGroup> build() => _sorted(ref.watch(initialGroupsProvider));

  /// Whether another group than `id` already has this name.
  bool isTaken(String name, {int? id}) =>
      state.any((g) => g.id != id && nameKey(g.name) == nameKey(name));

  /// Saves a new group, or a change to the one with this `id`.
  Future<void> put({
    required String name,
    required List<GroupMember> members,
    int? id,
  }) async {
    final others = [
      for (final g in state)
        if (g.id != id) g,
    ];
    if (others.length >= limit) throw const GroupListFull();
    await _save([
      ...others,
      DeviceGroup(
        id: id ?? state.fold(0, (max, g) => g.id > max ? g.id : max) + 1,
        name: _clip(name.trim(), DeviceGroup.maxNameLength),
        members: members.take(DeviceGroup.maxMembers).toList(),
      ),
    ]);
  }

  /// Forgets a group. Its devices stay as they are.
  Future<void> remove(int id) => _save([
    for (final g in state)
      if (g.id != id) g,
  ]);

  /// Saves `next`, then shows it. If saving fails nothing changes and the error is thrown.
  Future<void> _save(List<DeviceGroup> next) async {
    final sorted = _sorted(next);
    await ref.read(groupStoreProvider).write({
      'v': 1,
      'groups': [for (final g in sorted) g.toJson()],
    });
    state = sorted;
  }

  static List<DeviceGroup> _sorted(List<DeviceGroup> groups) =>
      [...groups]
        ..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
}

final deviceGroupsProvider =
    NotifierProvider<DeviceGroupsNotifier, List<DeviceGroup>>(
      DeviceGroupsNotifier.new,
    );

/// Who of a group can be sent to right now.
class GroupPresence {
  GroupPresence(this.group, {required this.present, required this.missing});

  /// `sendable` are the devices nearby that the user may send to, by fingerprint.
  factory GroupPresence.of(
    DeviceGroup group,
    Map<String, NearbyDevice> sendable,
  ) => GroupPresence(
    group,
    present: [for (final m in group.members) ?sendable[m.fingerprint]],
    missing: [
      for (final m in group.members)
        if (!sendable.containsKey(m.fingerprint)) m,
    ],
  );

  final DeviceGroup group;
  final List<NearbyDevice> present;
  final List<GroupMember> missing;
}

/// The devices nearby that several can be chosen from, by fingerprint: all but those that use the
/// name of a trusted device with another identity.
final sendableProvider = Provider<Map<String, NearbyDevice>>((ref) {
  final devices = ref.watch(nearbyProvider.select((s) => s.devices));
  ref.watch(trustedProvider);
  final trusted = ref.read(trustedProvider.notifier);
  return {
    for (final d in devices)
      if (trusted.impersonated(d.fingerprint, d.name) == null) d.fingerprint: d,
  };
});

/// What the user has ticked so far.
@immutable
class DevicePick {
  const DevicePick({this.chosen = const {}, this.missing = const []});

  /// Fingerprints.
  final Set<String> chosen;

  /// Devices of the group this started from that were not nearby then.
  final List<GroupMember> missing;
}

/// Ticking several devices on the home screen; null while the user is not doing that.
class DevicePickNotifier extends Notifier<DevicePick?> {
  @override
  DevicePick? build() => null;

  void start() => state = const DevicePick();

  /// Starts with everyone of a group who is nearby.
  void startWith(GroupPresence presence) => state = DevicePick(
    chosen: {for (final d in presence.present) d.fingerprint},
    missing: presence.missing,
  );

  void toggle(String fingerprint) {
    final pick = state;
    if (pick == null) return;
    final chosen = {...pick.chosen};
    if (!chosen.remove(fingerprint)) chosen.add(fingerprint);
    state = DevicePick(chosen: chosen, missing: pick.missing);
  }

  void stop() => state = null;
}

final devicePickProvider = NotifierProvider<DevicePickNotifier, DevicePick?>(
  DevicePickNotifier.new,
);

/// The ticked devices that can be sent to right now. One that went away is not among them.
final pickedDevicesProvider = Provider<List<NearbyDevice>>((ref) {
  final chosen = ref.watch(devicePickProvider)?.chosen ?? const {};
  return [
    for (final d in ref.watch(sendableProvider).values)
      if (chosen.contains(d.fingerprint)) d,
  ];
});
