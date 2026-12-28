import 'dart:async';

import 'package:way2go/src/backend.dart';
import 'package:way2go/src/rust/api/types.dart';

/// A [Way2GoBackend] the tests drive by hand.
class FakeBackend implements Way2GoBackend {
  FakeBackend({String? fingerprint}) : fingerprint = fingerprint ?? 'ff' * 32;

  final _events = StreamController<NodeEvent>.broadcast();
  final sends = <int, StreamController<SendUpdate>>{};
  final sendCalls =
      <({int id, SendTarget target, List<String> paths, String? pin})>[];
  final textCalls = <({int id, SendTarget target, String text, String? pin})>[];
  final responses = <(String, bool)>[];

  /// The sessions that were answered with `trusted`.
  final trustedResponses = <String>[];
  Object? respondError;

  /// Every call of [setHidden], in order.
  final hiddenCalls = <({bool on, List<String>? visibleTo})>[];

  /// Whom this device answers now: everyone if null, as the real core has it.
  List<String>? answers;

  /// What [setHidden] throws, for each call that must fail. As the real core does, it hides from
  /// everyone all the same if it was to hide.
  Object? Function(bool on, List<String>? visibleTo)? hiddenError;
  final cancelledSends = <int>[];
  final confirmedSends = <int>[];
  final allowedSenders = <List<String>?>[];
  final cancelledIncoming = <String>[];
  List<NearbyDevice> scanResult = [];
  int scans = 0;
  int refreshes = 0;
  Map<String, NearbyDevice> lookups = {};
  List<PairingLink> links = [];
  bool offerStillWaiting = true;
  final settingsCalls = <({String deviceName, String saveDir, String pin})>[];
  final receivingCalls = <bool>[];
  Object? receivingError;
  @override
  bool receiving = true;
  Object? settingsError;

  @override
  final String fingerprint;

  @override
  int port = 52020;

  @override
  Stream<NodeEvent> get events => _events.stream;

  void emit(NodeEvent event) => _events.add(event);

  void update(int id, SendUpdate update) => sends[id]!.add(update);

  @override
  List<NearbyDevice> nearby() => const [];

  @override
  void refresh() => refreshes++;

  @override
  List<PairingLink> pairingLinks() => links;

  @override
  Future<List<NearbyDevice>> scan() async {
    scans++;
    return scanResult;
  }

  @override
  Future<NearbyDevice> lookup(String address) async {
    final found = lookups[address];
    if (found == null) throw Exception('no device at $address');
    return found;
  }

  @override
  bool respondToOffer(
    String session, {
    required bool accept,
    bool trusted = false,
  }) {
    if (respondError != null) throw respondError!;
    responses.add((session, accept));
    if (trusted) trustedResponses.add(session);
    return offerStillWaiting;
  }

  @override
  bool cancelIncoming(String session) {
    cancelledIncoming.add(session);
    return true;
  }

  @override
  Stream<SendUpdate> send(
    int id,
    SendTarget target,
    List<String> paths, {
    String? pin,
  }) {
    sendCalls.add((id: id, target: target, paths: paths, pin: pin));
    final controller = StreamController<SendUpdate>();
    sends[id] = controller;
    return controller.stream;
  }

  @override
  Stream<SendUpdate> sendText(
    int id,
    SendTarget target,
    String text, {
    String? pin,
  }) {
    textCalls.add((id: id, target: target, text: text, pin: pin));
    final controller = StreamController<SendUpdate>();
    sends[id] = controller;
    return controller.stream;
  }

  @override
  bool confirmSend(int id) {
    confirmedSends.add(id);
    return true;
  }

  @override
  void setHidden({required bool on, List<String>? visibleTo}) {
    final error = hiddenError?.call(on, visibleTo);
    if (error != null) {
      if (on) answers = const [];
      throw error;
    }
    answers = on ? visibleTo : null;
    hiddenCalls.add((on: on, visibleTo: visibleTo));
  }

  @override
  void setAllowedSenders(List<String>? fingerprints) =>
      allowedSenders.add(fingerprints);

  @override
  bool cancelSend(int id) {
    cancelledSends.add(id);
    sends[id]?.add(const SendUpdate.cancelled());
    return true;
  }

  @override
  SendTarget parsePairingLink(String link) {
    final match = RegExp(r'^way2go://([\d.]+):(\d+)/([0-9a-f]{64})$')
        .firstMatch(link);
    if (match == null) throw Exception('not a link');
    return SendTarget(
      ip: match[1]!,
      port: int.parse(match[2]!),
      fingerprint: match[3],
      verified: true,
    );
  }

  @override
  Future<void> setReceiving({required bool on}) async {
    if (receivingError != null) throw receivingError!;
    receivingCalls.add(on);
    receiving = on;
  }

  @override
  Future<void> updateSettings({
    required String deviceName,
    required String saveDir,
    required String pin,
  }) async {
    if (settingsError != null) throw settingsError!;
    settingsCalls.add((deviceName: deviceName, saveDir: saveDir, pin: pin));
  }
}
