import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:way2go/main.dart';
import 'package:way2go/src/handoff.dart';
import 'package:way2go/src/identity_store.dart';
import 'package:way2go/src/l10n.dart';
import 'package:way2go/src/network_help.dart';
import 'package:way2go/src/rust/api/network.dart' show WindowsFirewall;
import 'package:way2go/src/rust/api/types.dart';
import 'package:way2go/src/screens/groups_screen.dart';
import 'package:way2go/src/screens/guide_pages.dart';
import 'package:way2go/src/screens/guide_screen.dart';
import 'package:way2go/src/screens/history_screen.dart';
import 'package:way2go/src/screens/home_screen.dart';
import 'package:way2go/src/screens/identity_problem_screen.dart';
import 'package:way2go/src/screens/pairing_screen.dart';
import 'package:way2go/src/screens/receive_screen.dart';
import 'package:way2go/src/screens/received_text_screen.dart';
import 'package:way2go/src/screens/send_group_screen.dart';
import 'package:way2go/src/screens/send_screen.dart';
import 'package:way2go/src/screens/settings_screen.dart';
import 'package:way2go/src/screens/transfers_screen.dart';
import 'package:way2go/src/screens/trusted_devices_screen.dart';
import 'package:way2go/src/screens/write_text_screen.dart';
import 'package:way2go/src/send_flow.dart';
import 'package:way2go/src/state/device_groups.dart';
import 'package:way2go/src/state/hiding.dart';
import 'package:way2go/src/state/history.dart';
import 'package:way2go/src/state/incoming.dart';
import 'package:way2go/src/state/outgoing.dart';
import 'package:way2go/src/state/received_texts.dart';
import 'package:way2go/src/state/settings.dart';
import 'package:way2go/src/state/trusted.dart';
import 'package:way2go/src/text_tools.dart';

import 'desktop_test.dart' show FakeShell;
import 'fake_backend.dart';
import 'handoff_test.dart' show FakeHandoff;
import 'helpers.dart';
import 'qr_scanner_test.dart' show FakeCamera;
import 'updates_test.dart' show FakeWorld;

/// Long, as device names often are.
const _name = 'Telefon Siti Nurhaliza';

/// The language the scenes are in.
AppLanguage _language = AppLanguage.malay;

AppLocalizations get l10n => lookupAppLocalizations(Locale(_language.code));

AppSettings get _settings => testSettings.copyWith(language: _language);

final _device = NearbyDevice(
  fingerprint: phoneFingerprint,
  name: _name,
  kind: DeviceKind.phone,
  ip: '192.168.100.130',
  port: 52020,
);

final _trusted = TrustedDevice(
  fingerprint: phoneFingerprint,
  name: 'Pixel 9 Pro',
  nickname: _name,
  kind: DeviceKind.phone,
  verifiedAt: DateTime(2026, 9, 30, 22, 45),
);

final _automatic = _trusted.copyWith(autoAccept: true);

final _files = [
  file('1', 'IMG_20261222_181500.jpg', 5 << 20, folder: 'Percutian/'),
  file('2', 'laporan.pdf', 900 << 10),
  file('3', 'video.mp4', 700 << 20),
];
final _total = BigInt.from((5 << 20) + (900 << 10) + (700 << 20));

/// Two of its three devices are nearby after [_others].
final _group = DeviceGroup(
  id: 1,
  name: 'Keluarga di Kuala Terengganu',
  members: [
    GroupMember(
      fingerprint: phoneFingerprint,
      name: _name,
      kind: DeviceKind.phone,
    ),
    for (final c in ['b', 'c'])
      GroupMember(
        fingerprint: c * 64,
        name: '$_name $c',
        kind: DeviceKind.phone,
      ),
  ],
);

List<NodeEvent> _others() => [
  NodeEvent.deviceFound(device: _device),
  NodeEvent.deviceFound(
    device: NearbyDevice(
      fingerprint: 'b' * 64,
      name: '$_name b',
      kind: DeviceKind.phone,
      ip: '192.168.100.131',
      port: 52020,
    ),
  ),
];

class _World {
  _World(this.tester, this.backend, this.handoff, this.shell);

  final WidgetTester tester;
  final FakeBackend backend;
  final FakeHandoff handoff;
  final FakeShell shell;

  BuildContext get context =>
      tester.element(find.byType(HomeScreen, skipOffstage: false));
  ProviderContainer get container => ProviderScope.containerOf(context);

  Future<void> show(Widget screen) async {
    Navigator.of(context)
        .push(MaterialPageRoute<void>(builder: (_) => screen))
        .ignore();
    await settle(tester);
  }

  Future<void> tap(String text) async {
    await tester.ensureVisible(find.text(text).last);
    await tester.pump();
    await tester.tap(find.text(text).last);
    await settle(tester);
  }

  /// Puts a transfer in line, and tells the first one what happens to it.
  Future<int> send(List<SendUpdate> updates) async {
    final id = container.read(sendQueueProvider.notifier).add(_device, const [
      '/x/Percutian',
      '/x/laporan.pdf',
    ]);
    await settle(tester);
    for (final update in updates) {
      backend.update(backend.sendCalls.last.id, update);
      await tester.pump();
    }
    await settle(tester);
    return id;
  }

  /// Four devices: one done, one failed, one that asks for a PIN, one whose code is to be compared.
  Future<int> sendToSeveral() async {
    final batch = container
        .read(sendQueueProvider.notifier)
        .addAll(
          [
            for (final c in ['1', '2', '3', '4'])
              NearbyDevice(
                fingerprint: c * 64,
                name: '$_name $c',
                kind: DeviceKind.phone,
                ip: '192.168.100.14$c',
                port: 52020,
              ),
          ],
          const ['/x/Percutian', '/x/laporan.pdf'],
        );
    await settle(tester);
    for (final end in [
      const SendUpdate.done(),
      const SendUpdate.failed(reason: SendFailure.declined, message: ''),
      const SendUpdate.failed(reason: SendFailure.pinRequired, message: ''),
      null,
    ]) {
      final run = backend.sendCalls.last.id;
      backend
        ..update(run, _prepared)
        ..update(run, _confirm);
      if (end != null) backend.update(run, end);
      await settle(tester);
    }
    return batch;
  }

  Future<void> offer({bool enoughSpace = true, int? textChars}) async {
    backend.emit(
      NodeEvent.incomingOffer(
        session: 's1',
        fingerprint: phoneFingerprint,
        senderName: _name,
        senderKind: DeviceKind.phone,
        verificationCode: 'QWER5678TYUI',
        files: textChars == null ? _files : const [],
        totalSize: textChars == null ? _total : BigInt.zero,
        enoughSpace: enoughSpace,
        ampleSpace: true,
        textChars: textChars,
      ),
    );
    await settle(tester);
  }
}

extension on _World {
  /// Ends what [_World.offer] started: one file is new, the others were here.
  Future<void> finishReceiving() async {
    for (final f in _files) {
      backend.emit(
        NodeEvent.fileReceived(
          session: 's1',
          fileId: f.id,
          path: '/x/${f.name}',
          alreadyThere: f != _files.first,
        ),
      );
    }
    backend.emit(const NodeEvent.incomingFinished(session: 's1'));
    await settle(tester);
  }
}

final _prepared = SendUpdate.prepared(files: _files, totalSize: _total);
final _confirm = SendUpdate.confirmCode(
  fingerprint: phoneFingerprint,
  verificationCode: 'QWER5678TYUI',
);
final _connected = SendUpdate.connected(
  fingerprint: phoneFingerprint,
  verificationCode: 'QWER5678TYUI',
);

Future<_World> _open(
  WidgetTester tester, {
  AppSettings? settings,
  List<TrustedDevice> trusted = const [],
  List<DeviceGroup> groups = const [],
  List<HistoryEntry> history = const [],
  StartupNotice? notice,
  bool desktop = true,
  bool canScan = false,
  List<Override> overrides = const [],
}) async {
  final handoff = FakeHandoff();
  final shell = FakeShell();
  final backend = await pumpApp(
    tester,
    settings: settings ?? _settings,
    trusted: trusted,
    groups: groups,
    history: history,
    notice: notice,
    handoff: handoff,
    shell: desktop ? shell : null,
    canScan: canScan,
    overrides: [
      guideOnAndroidProvider.overrideWithValue(!desktop),
      ...overrides,
    ],
  );
  await settle(tester);
  return _World(tester, backend, handoff, shell);
}

Override _firewall(WindowsFirewall state) =>
    networkStatusReaderProvider.overrideWithValue(
      () async => NetworkStatus(interfaces: [wifi], windowsFirewall: state),
    );

HistoryEntry _entry(TransferOutcome outcome, {bool sent = true}) =>
    HistoryEntry(
      time: DateTime(2025, 12, 3, 18, 40),
      direction: sent ? TransferDirection.sent : TransferDirection.received,
      peerName: _name,
      peerKind: DeviceKind.phone,
      label: 'Percutian Pulau Pinang',
      more: 3,
      fileCount: 120,
      totalBytes: 734003200,
      alreadyThere: outcome == TransferOutcome.completed
          ? (sent ? 120 : 45)
          : 0,
      outcome: outcome,
    );

/// Every screen, dialog and card, by a name for error messages.
Map<String, Future<void> Function(WidgetTester)> scenes() => {
  'home, nothing found': (t) => _open(
    t,
    settings: _settings.copyWith(receiving: false),
    notice: StartupNotice.pinLost,
  ),
  'home, devices and banners': (t) async {
    final w = await _open(
      t,
      trusted: [_trusted],
      settings: _settings.copyWith(checkUpdates: true),
      overrides: FakeWorld().overrides(),
    );
    w.backend
      ..emit(NodeEvent.deviceFound(device: _device))
      ..emit(
        NodeEvent.deviceFound(
          device: NearbyDevice(
            fingerprint: 'bb' * 32,
            name: _name,
            kind: DeviceKind.phone,
            ip: '192.168.100.131',
            port: 52020,
          ),
        ),
      )
      ..emit(
        const NodeEvent.deviceIncompatible(
          ip: '192.168.1.9',
          name: _name,
          version: 9,
        ),
      );
    await w.send([_prepared, _connected, const SendUpdate.accepted()]);
    await w.send([]);
    w.handoff.emit(
      const HandoffReady(
        paths: ['/x/Percutian', '/x/laporan akhir tahun.pdf', '/x/c', '/x/d'],
        skipped: 2,
      ),
    );
    await settle(t);
  },
  'home, hidden, settings not read': (t) => _open(
    t,
    settings: _settings.copyWith(hidden: true),
    notice: StartupNotice.settingsLost,
  ),
  'home, hidden, settings and PIN not read': (t) => _open(
    t,
    settings: _settings.copyWith(hidden: true, receiving: false),
    notice: StartupNotice.settingsAndPinLost,
  ),
  'home, hiding unsure': (t) async {
    final w = await _open(t, settings: _settings.copyWith(hidden: true));
    w.backend.hiddenError = (_, _) => Exception('x');
    w.container.read(hidingProvider.notifier).retry();
    await settle(t);
  },
  'home, scan while hidden': (t) async {
    final w = await _open(t, settings: _settings.copyWith(hidden: true));
    await t.tap(switch (find.byTooltip(l10n.scanNetwork)) {
      final button when button.evaluate().isNotEmpty => button,
      _ => find.text(l10n.scanNetwork),
    });
    expect(w.backend.scans, 0);
    await settle(t);
  },
  for (final ended in [false, true])
    'home, accepted automatically, ${ended ? 'ended' : 'running'}': (t) async {
      final w = await _open(
        t,
        trusted: [_automatic],
        settings: _settings.copyWith(keepHistory: false, hidden: true),
      );
      await w.offer();
      if (ended) await w.finishReceiving();
    },
  'receive, already here': (t) async {
    final w = await _open(t, trusted: [_automatic]);
    await w.offer();
    await w.finishReceiving();
    w.container.read(receiveRouteProvider).show(Navigator.of(w.context));
    await settle(t);
  },
  'send, already there': (t) async {
    final w = await _open(t);
    final id = await w.send([
      _prepared,
      _connected,
      const SendUpdate.accepted(),
      for (final f in _files)
        SendUpdate.fileSent(fileId: f.id, alreadyThere: true),
      const SendUpdate.done(),
    ]);
    await w.show(SendScreen(id: id));
  },
  'trusted devices, accept automatically': (t) async {
    final w = await _open(
      t,
      trusted: [
        _automatic,
        TrustedDevice(
          fingerprint: 'b' * 64,
          name: _name,
          kind: DeviceKind.phone,
          verifiedAt: DateTime(2026, 9, 30, 22, 45),
        ),
      ],
    );
    await w.show(const TrustedDevicesScreen());
    await t.ensureVisible(find.byKey(Key('auto-accept-${'b' * 64}')));
    await t.pump();
    await t.tap(find.byKey(Key('auto-accept-${'b' * 64}')));
    await settle(t);
  },
  'settings, hidden': (t) async {
    final w = await _open(
      t,
      settings: _settings.copyWith(hidden: true, pin: '1234'),
    );
    await w.show(const SettingsScreen());
  },
  for (final unsure in [false, true])
    'pairing, hidden${unsure ? ', unsure' : ''}': (t) async {
      final w = await _open(t, settings: _settings.copyWith(hidden: true));
      w.backend
        ..links = const [
          PairingLink(
            interfaceName: 'Ethernet',
            ip: '192.168.100.120',
            link: 'way2go://192.168.100.120:52020/$myFingerprint',
          ),
        ]
        ..hiddenError = (_, _) => unsure ? Exception('x') : null;
      await w.show(const PairingScreen());
    },
  for (final page in [const PairingScreen(), const SettingsScreen()])
    '${page.runtimeType}, hidden, only trusted': (t) async {
      final w = await _open(
        t,
        settings: _settings.copyWith(hidden: true, onlyTrusted: true),
      );
      w.backend.links = const [
        PairingLink(
          interfaceName: 'Ethernet',
          ip: '192.168.100.120',
          link: 'way2go://192.168.100.120:52020/$myFingerprint',
        ),
      ];
      await w.show(page);
    },
  for (final problem in HandoffProblem.values)
    'home, share failed: ${problem.name}': (t) async {
      final w = await _open(t);
      w.handoff.emit(HandoffFailed(problem));
      await settle(t);
    },
  for (final state in [
    WindowsFirewall.publicNetwork,
    WindowsFirewall.blocksOnPublic,
    WindowsFirewall.blocksEverything,
  ])
    'home, firewall: ${state.name}': (t) =>
        _open(t, overrides: [_firewall(state)]),
  'home, network blocks devices': (t) async {
    final w = await _open(t);
    await w.send([
      const SendUpdate.failed(reason: SendFailure.unreachable, message: 'x'),
    ]);
  },
  'home, files over the window': (t) async {
    final w = await _open(t);
    w.handoff.emit(const HandoffDragging(over: true));
    await settle(t);
  },
  'enter address': (t) async {
    final w = await _open(t);
    await w.tap(l10n.enterIpAddress);
    await t.enterText(find.byType(TextField), '192.168.100.200');
    await w.tap(l10n.connect);
  },
  'settings on Windows': (t) async {
    final w = await _open(
      t,
      settings: _settings.copyWith(pin: '1234'),
      history: [_entry(TransferOutcome.completed)],
    );
    await w.show(const SettingsScreen());
  },
  'settings on Android, receiving off': (t) async {
    final w = await _open(
      t,
      desktop: false,
      settings: _settings.copyWith(receiving: false),
    );
    await w.show(const SettingsScreen());
  },
  for (final (name, row) in [
    ('language', l10n.language),
    ('device name', l10n.deviceName),
    ('PIN', l10n.askForPin),
    ('clear history', l10n.clearHistory),
  ])
    'settings, $name': (t) async {
      final w = await _open(t, history: [_entry(TransferOutcome.completed)]);
      await w.show(const SettingsScreen());
      await t.scrollUntilVisible(
        find.text(row),
        200,
        scrollable: find.byType(Scrollable).last,
      );
      await w.tap(row);
      if (name == 'PIN') await w.tap(l10n.savePin);
    },
  'pairing, my code': (t) async {
    final w = await _open(t);
    w.backend.links = [
      for (final ip in ['192.168.100.120', '10.0.0.2'])
        PairingLink(
          interfaceName: 'Ethernet',
          ip: ip,
          link: 'way2go://$ip:52020/$myFingerprint',
        ),
    ];
    await w.show(const PairingScreen());
  },
  'pairing, no network': (t) async {
    final w = await _open(t);
    await w.show(const PairingScreen());
  },
  'pairing, receiving off': (t) async {
    final w = await _open(t, settings: _settings.copyWith(receiving: false));
    await w.show(const PairingScreen());
  },
  'pairing, wrong link': (t) async {
    final w = await _open(t);
    await w.show(const PairingScreen());
    await w.tap(l10n.scanACode);
    await t.enterText(find.byType(TextField), 'x');
    await w.tap(l10n.connect);
  },
  for (final problem in ['denied', 'blocked', 'missing', 'unavailable'])
    'pairing, camera $problem': (t) async {
      final camera = FakeCamera(t.binding.defaultBinaryMessenger);
      final w = await _open(t, canScan: true);
      await w.show(const PairingScreen());
      await w.tap(l10n.scanACode);
      await camera.send(t, 'state', problem);
    },
  'send, compare codes': (t) async {
    final w = await _open(t);
    final id = await w.send([_prepared, _confirm]);
    await w.show(SendScreen(id: id));
  },
  'send, waiting': (t) async {
    final w = await _open(t);
    final id = await w.send([_prepared, _connected]);
    await w.show(SendScreen(id: id));
  },
  'send, trusted': (t) async {
    final w = await _open(t, trusted: [_trusted]);
    final id = await w.send([
      _prepared,
      _connected,
      const SendUpdate.accepted(),
      SendUpdate.progress(
        fileId: '1',
        sent: BigInt.from(1 << 20),
        size: BigInt.from(5 << 20),
      ),
    ]);
    await w.show(SendScreen(id: id));
    await w.tap(l10n.showCode);
  },
  'send, done': (t) async {
    final w = await _open(t);
    final id = await w.send([_prepared, _connected, const SendUpdate.done()]);
    await w.show(SendScreen(id: id));
  },
  for (final reason in SendFailure.values)
    'send, failed: ${reason.name}': (t) async {
      final w = await _open(t, trusted: [_trusted]);
      final id = await w.send([
        _prepared,
        SendUpdate.failed(reason: reason, message: ''),
      ]);
      await w.show(SendScreen(id: id));
      if (reason == SendFailure.pinRequired) await w.tap(l10n.enterPin);
    },
  'send, the queue': (t) async {
    final w = await _open(t);
    await w.send([
      _prepared,
      const SendUpdate.failed(reason: SendFailure.declined, message: ''),
    ]);
    await w.send([
      _prepared,
      const SendUpdate.failed(reason: SendFailure.unreachable, message: ''),
    ]);
    await w.send([
      const SendUpdate.failed(reason: SendFailure.pinRequired, message: ''),
    ]);
    await w.send([_prepared, _connected, const SendUpdate.done()]);
    await w.send([_prepared, _confirm]);
    await w.send([]);
    await w.show(const TransfersScreen());
  },
  'home, ticking devices': (t) async {
    final w = await _open(t, trusted: [_trusted], groups: [_group]);
    _others().forEach(w.backend.emit);
    await settle(t);
    final container = w.container;
    final presence = GroupPresence.of(_group, container.read(sendableProvider));
    container.read(devicePickProvider.notifier).startWith(presence);
    await settle(t);
  },
  'home, groups': (t) async {
    final w = await _open(t, trusted: [_trusted], groups: [_group]);
    _others().forEach(w.backend.emit);
    await settle(t);
  },
  'groups': (t) async {
    final w = await _open(t, trusted: [_trusted], groups: [_group]);
    await w.show(const GroupsScreen());
  },
  'groups, none': (t) async {
    final w = await _open(t);
    await w.show(const GroupsScreen());
  },
  'groups, mistakes in a new one': (t) async {
    final w = await _open(t, trusted: [_trusted]);
    await w.show(const GroupEditScreen());
    await w.tap(l10n.saveGroup);
  },
  'groups, delete one': (t) async {
    final w = await _open(t, trusted: [_trusted], groups: [_group]);
    await w.show(GroupEditScreen(group: _group));
    await w.tap(l10n.deleteGroup);
  },
  for (final list in [false, true])
    'send to several, ${list ? 'the queue' : 'their page'}': (t) async {
      final w = await _open(t);
      final batch = await w.sendToSeveral();
      await w.show(
        list ? const TransfersScreen() : SendGroupScreen(batch: batch),
      );
    },
  'send, empty queue': (t) async {
    final w = await _open(t);
    await w.show(const TransfersScreen());
  },
  'receive, compare codes': (t) async {
    final w = await _open(t);
    w.backend.emit(
      NodeEvent.incomingVerifying(
        session: 's1',
        fingerprint: phoneFingerprint,
        senderName: _name,
        senderKind: DeviceKind.phone,
        verificationCode: 'QWER5678TYUI',
      ),
    );
    await settle(t);
  },
  'receive, asking': (t) async {
    final w = await _open(t);
    await w.offer();
  },
  'receive, impostor and no space': (t) async {
    final w = await _open(
      t,
      trusted: [
        TrustedDevice(
          fingerprint: 'bb' * 32,
          name: _name,
          kind: DeviceKind.phone,
          verifiedAt: DateTime(2026),
        ),
      ],
    );
    await w.offer(enoughSpace: false);
  },
  'receive, some failed': (t) async {
    final w = await _open(t);
    await w.offer();
    w.container.read(incomingProvider.notifier).accept('s1');
    w.backend
      ..emit(
        const NodeEvent.fileReceived(
          session: 's1',
          fileId: '1',
          path: '/x',
          alreadyThere: false,
        ),
      )
      ..emit(
        const NodeEvent.fileFailed(
          session: 's1',
          fileId: '2',
          error: 'file was corrupted in transit',
        ),
      );
    await settle(t);
    w.backend.emit(const NodeEvent.incomingFinished(session: 's1'));
    await settle(t);
  },
  'receive, cancelled': (t) async {
    final w = await _open(t);
    await w.offer();
    w.backend.emit(
      const NodeEvent.incomingCancelled(session: 's1', byPeer: true),
    );
    await settle(t);
  },
  'write text, too long': (t) async {
    final w = await _open(t);
    await w.show(const WriteTextScreen(deviceName: _name));
    await t.enterText(find.byType(TextField), 'x' * (maxTextBytes + 1));
    await settle(t);
  },
  'what to send, on Windows': (t) async {
    final w = await _open(t);
    chooseKind(w.context).ignore();
    await settle(t);
  },
  'home, text waits and arrived': (t) async {
    final w = await _open(t);
    w.handoff.emit(HandoffReady(text: 'Jumpa di sana pukul 8. ' * 20));
    w.container
        .read(receivedTextsProvider.notifier)
        .add(
          session: 's1',
          fingerprint: phoneFingerprint,
          senderName: _name,
          senderKind: DeviceKind.phone,
          text: const ReceivedText(text: 'x', hidden: 0),
        );
    await settle(t);
  },
  'text, asking': (t) async {
    final w = await _open(t);
    await w.offer(textChars: 65536);
  },
  'text, received with a link': (t) async {
    final w = await _open(t);
    final host = '${'very-long-name.' * 8}example:8080';
    await w.show(
      ReceivedTextScreen(
        message: IncomingMessage(
          session: 's1',
          fingerprint: phoneFingerprint,
          senderName: _name,
          senderKind: DeviceKind.phone,
          text: ReceivedText(
            text: 'https://$host/',
            hidden: 12,
            link: TextLink(address: 'https://$host/', host: host),
          ),
          time: DateTime(2026, 9, 30),
        ),
      ),
    );
    await w.tap(l10n.openLink);
  },
  'text, not supported': (t) async {
    final w = await _open(t);
    final id = await w.send([
      const SendUpdate.failed(
        reason: SendFailure.textNotSupported,
        message: 'x',
      ),
    ]);
    await w.show(SendScreen(id: id));
  },
  'history': (t) async {
    final w = await _open(
      t,
      history: [
        for (final outcome in TransferOutcome.values) ...[
          _entry(outcome),
          _entry(outcome, sent: false),
        ],
      ],
    );
    await w.show(const HistoryScreen());
  },
  'history, empty': (t) async {
    final w = await _open(t);
    await w.show(const HistoryScreen());
  },
  'history, off': (t) async {
    final w = await _open(t, settings: _settings.copyWith(keepHistory: false));
    await w.show(const HistoryScreen());
  },
  'trusted devices, none': (t) async {
    final w = await _open(t);
    await w.show(const TrustedDevicesScreen());
  },
  for (final action in ['', l10n.rename, l10n.repair, l10n.removeDevice(_name)])
    'trusted devices $action': (t) async {
      final w = await _open(t, trusted: [_trusted]);
      await w.show(const TrustedDevicesScreen());
      if (action.isEmpty) return;
      await t.tap(find.byTooltip(l10n.optionsFor(_name)));
      await settle(t);
      await w.tap(action);
    },
  'identity changed': (t) async {
    final w = await _open(t, trusted: [_trusted]);
    w.backend.emit(
      NodeEvent.deviceFound(
        device: NearbyDevice(
          fingerprint: 'bb' * 32,
          name: _name,
          kind: DeviceKind.phone,
          ip: '192.168.100.131',
          port: 52020,
        ),
      ),
    );
    await settle(t);
    await w.tap(_name);
  },
  for (final desktop in [true, false])
    for (final page in GuidePage.values)
      'guide on ${desktop ? 'Windows' : 'Android'}, ${page.name}': (t) async {
        final w = await _open(t, desktop: desktop);
        await w.show(const GuideScreen(firstRun: true));
        for (var i = 0; i < page.index; i++) {
          await t.tap(find.byKey(const Key('guide-next')));
          await settle(t);
        }
      },
  'guide, firewall blocks': (t) async {
    final w = await _open(
      t,
      overrides: [_firewall(WindowsFirewall.blocksOnPrivate)],
    );
    await w.show(const GuideScreen(firstRun: false));
    for (var i = 0; i < GuidePage.permissions.index; i++) {
      await t.tap(find.byKey(const Key('guide-next')));
      await settle(t);
    }
  },
  'keep running': (t) async {
    final w = await _open(t);
    w.shell.close();
    await settle(t);
  },
  'quit while sending': (t) async {
    final w = await _open(t);
    await w.send([_prepared]);
    w.shell.pickQuit();
    await settle(t);
  },
  for (final problem in IdentityProblem.values)
    'identity problem: ${problem.name}': (t) async {
      await t.pumpWidget(
        IdentityProblemApp(
          language: _language,
          problem: problem,
          onRetry: () async {},
          onReset: () async {},
        ),
      );
      await settle(t);
      if (problem != IdentityProblem.missing) return;
      await t.ensureVisible(find.text(l10n.resetIdentity));
      await t.tap(find.text(l10n.resetIdentity));
      await settle(t);
    },
  'startup error': (t) async {
    await t.pumpWidget(
      StartupErrorApp(language: _language, error: 'address in use'),
    );
    await settle(t);
  },
};

/// Real letters: the font of the test framework draws every one as a wide square.
Future<void> loadRealFonts() async {
  final fonts = Directory(
    '${Platform.environment['FLUTTER_ROOT']}/bin/cache/artifacts/material_fonts',
  );
  Future<void> load(String family, List<String> files) async {
    final loader = FontLoader(family);
    for (final f in files) {
      final file = File('${fonts.path}/$f');
      if (!file.existsSync()) continue;
      loader.addFont(
        Future.value(ByteData.sublistView(file.readAsBytesSync())),
      );
    }
    await loader.load();
  }

  final text = ['Roboto-Regular.ttf', 'Roboto-Medium.ttf', 'Roboto-Bold.ttf'];
  await load('Roboto', text);
  await load('Segoe UI', text);
  await load('MaterialIcons', ['MaterialIcons-Regular.otf']);
}

/// Scrolls everything on screen to its end, so that all of it is laid out.
Future<void> scrollThrough(WidgetTester tester) async {
  for (final scrollable
      in tester.stateList<ScrollableState>(find.byType(Scrollable)).toList()) {
    if (scrollable.position.axis != Axis.vertical) continue;
    while (scrollable.mounted &&
        scrollable.position.pixels < scrollable.position.maxScrollExtent) {
      scrollable.position.jumpTo(
        (scrollable.position.pixels + 400).clamp(
          0,
          scrollable.position.maxScrollExtent,
        ),
      );
      await tester.pump();
    }
  }
}

void screen(WidgetTester tester, Size size, double textScale) {
  tester.view
    ..physicalSize = size
    ..devicePixelRatio = 1;
  tester.platformDispatcher.textScaleFactorTestValue = textScale;
  addTearDown(tester.view.reset);
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
}

void main() {
  setUpAll(loadRealFonts);

  // English is short enough to fit wherever these do.
  for (final language in [AppLanguage.malay, AppLanguage.chinese]) {
    _language = language;
    final all = scenes();

    void fits(String name, Size size, double scale) =>
        testWidgets(name, (tester) async {
          _language = language;
          screen(tester, size, scale);
          await all[name]!(tester);
          await scrollThrough(tester);
        });

    for (final (size, scale) in const [
      (Size(360, 780), 1.0),
      (Size(360, 780), 1.3),
      (Size(1280, 720), 1.3),
      // Two and three columns on Windows; short, small and large windows.
      (Size(900, 420), 1.0),
      (Size(1264, 681), 1.0),
      (Size(1920, 1000), 1.0),
    ]) {
      group(
        '${language.name} fits ${size.width.round()}x${size.height.round()} '
        'with text at $scale',
        () {
          for (final name in all.keys) {
            fits(name, size, scale);
          }
        },
      );
    }

    group('${language.name} fits a small phone with the largest text', () {
      for (final name in ['home, nothing found', 'home, devices and banners']) {
        fits(name, const Size(360, 780), 2);
      }
    });
  }

  testWidgets('choices go below each other rather than break a word', (
    tester,
  ) async {
    Future<Axis> direction(Size size) async {
      _language = AppLanguage.malay;
      screen(tester, size, 1.3);
      await pumpApp(
        tester,
        settings: testSettings.copyWith(language: AppLanguage.malay),
      );
      await settle(tester);
      await tester.tap(find.byTooltip(l10n.settings));
      await settle(tester);
      final choices = find.byType(SegmentedButton<HistoryRetention>);
      await tester.scrollUntilVisible(
        choices,
        200,
        scrollable: find.byType(Scrollable).first,
      );
      final direction = tester
          .widget<SegmentedButton<HistoryRetention>>(choices)
          .direction;
      await tester.pumpWidget(const SizedBox());
      return direction;
    }

    expect(await direction(const Size(360, 780)), Axis.vertical);
    expect(await direction(const Size(1280, 720)), Axis.horizontal);
  });
}
