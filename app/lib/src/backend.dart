import 'rust/api/node.dart' as rust;
import 'rust/api/types.dart';

/// Everything the screens need from the Rust core.
///
/// The app uses [RustBackend]; widget tests use a fake, so they run without the native library.
abstract interface class Way2GoBackend {
  /// This device's fingerprint as hex.
  String get fingerprint;

  /// The port this device receives on, over TCP.
  int get port;

  /// Nearby-device and incoming-transfer events. A broadcast stream.
  Stream<NodeEvent> get events;

  /// Devices discovery lists right now.
  List<NearbyDevice> nearby();

  /// Announces this device now.
  void refresh();

  /// One `way2go://` link per local network, for the QR code.
  List<PairingLink> pairingLinks();

  /// Probes the local /24 networks, for networks that drop multicast.
  Future<List<NearbyDevice>> scan();

  /// Looks up a device by a typed address or a pasted link.
  Future<NearbyDevice> lookup(String address);

  /// Accepts or declines an incoming offer, or declines a sender still comparing codes.
  bool respondToOffer(String session, {required bool accept});

  /// Cancels an incoming transfer.
  bool cancelIncoming(String session);

  /// Sends files or folders; the stream ends with done, cancelled or failed.
  Stream<SendUpdate> send(
    int id,
    SendTarget target,
    List<String> paths, {
    String? pin,
  });

  /// Sends text or a link; otherwise like [send].
  Stream<SendUpdate> sendText(
    int id,
    SendTarget target,
    String text, {
    String? pin,
  });

  /// Records that the user compared the codes of a send and they match.
  bool confirmSend(int id);

  /// Cancels a running send.
  bool cancelSend(int id);

  /// Reads a `way2go://` link. Throws if it is not one.
  SendTarget parsePairingLink(String link);

  /// Whether this device is receiving: accepting connections and announcing itself.
  bool get receiving;

  /// Turns receiving on or off. Off stops accepting connections and announcing this device;
  /// finding other devices and sending keep working.
  Future<void> setReceiving({required bool on});

  /// Limits who may ask to send files to these fingerprints; null for everyone.
  void setAllowedSenders(List<String>? fingerprints);

  /// Applies the settings screen: this device's name, where received files go, and the
  /// PIN senders must know (empty for none). Throws if the folder cannot be used.
  Future<void> updateSettings({
    required String deviceName,
    required String saveDir,
    required String pin,
  });
}

/// [Way2GoBackend] backed by the Rust core.
class RustBackend implements Way2GoBackend {
  RustBackend(this._node) : events = _node.events().asBroadcastStream();

  final rust.Way2GoNode _node;

  @override
  final Stream<NodeEvent> events;

  @override
  String get fingerprint => _node.fingerprint;

  @override
  int get port => _node.port;

  @override
  List<NearbyDevice> nearby() => _node.nearby();

  @override
  void refresh() => _node.refresh();

  @override
  List<PairingLink> pairingLinks() => _node.pairingLinks();

  @override
  Future<List<NearbyDevice>> scan() => _node.scan();

  @override
  Future<NearbyDevice> lookup(String address) => _node.lookup(address: address);

  @override
  bool respondToOffer(String session, {required bool accept}) =>
      _node.respondToOffer(session: session, accept: accept);

  @override
  bool cancelIncoming(String session) => _node.cancelIncoming(session: session);

  @override
  Stream<SendUpdate> send(
    int id,
    SendTarget target,
    List<String> paths, {
    String? pin,
  }) => _node.send(id: id, target: target, paths: paths, pin: pin);

  @override
  Stream<SendUpdate> sendText(
    int id,
    SendTarget target,
    String text, {
    String? pin,
  }) => _node.sendText(id: id, target: target, text: text, pin: pin);

  @override
  bool confirmSend(int id) => _node.confirmSend(id: id);

  @override
  bool cancelSend(int id) => _node.cancelSend(id: id);

  @override
  SendTarget parsePairingLink(String link) => rust.parsePairingLink(link: link);

  @override
  bool get receiving => _node.receiving;

  @override
  Future<void> setReceiving({required bool on}) =>
      _node.setReceiving(enabled: on);

  @override
  void setAllowedSenders(List<String>? fingerprints) =>
      _node.setAllowedSenders(fingerprints: fingerprints);

  @override
  Future<void> updateSettings({
    required String deviceName,
    required String saveDir,
    required String pin,
  }) => _node.updateSettings(
    deviceName: deviceName,
    saveDir: saveDir,
    pin: pin.isEmpty ? null : pin,
  );
}
