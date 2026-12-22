import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../rust/api/types.dart';
import 'progress.dart';
import 'providers.dart';
import 'ready_files.dart';
import 'trusted.dart';

/// Where an outgoing transfer stands.
enum SendStatus {
  /// Reading the file list.
  preparing,

  /// Opening the secure channel.
  connecting,

  /// Waiting for this user to compare the codes on both screens. The receiver knows nothing
  /// about the files yet.
  confirming,

  /// Waiting for the receiver to accept.
  waiting,

  /// Uploading.
  sending,

  /// Every file arrived intact.
  done,

  /// Cancelled on this device.
  cancelled,

  /// Something went wrong; see [OutgoingTransfer.failure].
  failed,
}

/// One outgoing transfer.
class OutgoingTransfer {
  OutgoingTransfer({
    required this.id,
    required this.device,
    required this.paths,
    this.pin,
    this.verified = false,
    this.shareId,
    this.status = SendStatus.preparing,
    this.files = const [],
    this.totalSize = 0,
    this.verificationCode,
    this.peerFingerprint,
    this.sent = const {},
    this.confirmed = const {},
    this.reconnecting = const {},
    this.failure,
    this.failureMessage,
    RateMeter? meter,
  }) : meter = meter ?? RateMeter();

  final int id;

  /// Who the files go to.
  final NearbyDevice device;

  /// What the user picked.
  final List<String> paths;

  /// The receiver's PIN, if one was asked for.
  final String? pin;

  /// Whether the user has checked that [device]'s fingerprint is the right one: they scanned
  /// its QR code or link for this transfer, or confirmed the code. Trusted devices need neither.
  final bool verified;

  /// The Android share [paths] are temporary copies of, deleted once they are not needed.
  final int? shareId;

  final SendStatus status;
  final List<TransferFile> files;
  final int totalSize;

  /// The code both screens show once connected. Belongs to this connection only.
  final String? verificationCode;

  /// The receiver's fingerprint, proven over the connection the code belongs to.
  final String? peerFingerprint;

  /// Bytes sent per file id.
  final Map<String, int> sent;

  /// File ids the receiver confirmed.
  final Set<String> confirmed;

  /// File ids whose connection dropped and that are reconnecting to resume.
  final Set<String> reconnecting;

  final SendFailure? failure;
  final String? failureMessage;
  final RateMeter meter;

  int get sentBytes => sent.values.fold(0, (a, b) => a + b);

  /// Whether the transfer is waiting to reconnect: it is still running, but nothing moves.
  bool get isReconnecting =>
      status == SendStatus.sending && reconnecting.isNotEmpty;

  double get fraction => totalSize == 0 ? 0 : sentBytes / totalSize;

  bool get isOver =>
      status == SendStatus.done ||
      status == SendStatus.cancelled ||
      status == SendStatus.failed;

  OutgoingTransfer copyWith({
    bool? verified,
    SendStatus? status,
    List<TransferFile>? files,
    int? totalSize,
    String? verificationCode,
    String? peerFingerprint,
    Map<String, int>? sent,
    Set<String>? confirmed,
    Set<String>? reconnecting,
    SendFailure? failure,
    String? failureMessage,
  }) => OutgoingTransfer(
    id: id,
    device: device,
    paths: paths,
    pin: pin,
    verified: verified ?? this.verified,
    shareId: shareId,
    status: status ?? this.status,
    files: files ?? this.files,
    totalSize: totalSize ?? this.totalSize,
    verificationCode: verificationCode ?? this.verificationCode,
    peerFingerprint: peerFingerprint ?? this.peerFingerprint,
    sent: sent ?? this.sent,
    confirmed: confirmed ?? this.confirmed,
    reconnecting: reconnecting ?? this.reconnecting,
    failure: failure ?? this.failure,
    failureMessage: failureMessage ?? this.failureMessage,
    meter: meter,
  );
}

/// Runs the current outgoing transfer.
class OutgoingNotifier extends Notifier<OutgoingTransfer?> {
  StreamSubscription<SendUpdate>? _sub;
  int _nextId = 1;

  @override
  OutgoingTransfer? build() {
    ref.onDispose(() => _sub?.cancel());
    return null;
  }

  /// Sends `paths` to `device`, replacing any finished transfer.
  ///
  /// The core is always told which fingerprint must answer, so a different device at the
  /// same address is refused. For a trusted device that is the fingerprint the user verified.
  ///
  /// `verified` says that the user has just checked `device`'s fingerprint some other way, by
  /// scanning its QR code or link. Without that or a trusted entry, nothing about the files is
  /// sent until [confirmCode]: anyone on the network can announce a device.
  void start(
    NearbyDevice device,
    List<String> paths, {
    String? pin,
    bool verified = false,
    int? shareId,
  }) {
    final current = state;
    if (current != null && !current.isOver) {
      ref.read(backendProvider).cancelSend(current.id);
    }
    _sub?.cancel();
    // A retry goes on with the same copies.
    if (current != null && current.shareId != shareId) _discardShare(current);
    final id = _nextId++;
    state = OutgoingTransfer(
      id: id,
      device: device,
      paths: paths,
      pin: pin,
      verified: verified,
      shareId: shareId,
    );
    final trusted = ref
        .read(trustedProvider.notifier)
        .lookup(device.fingerprint);
    final target = SendTarget(
      ip: device.ip,
      port: device.port,
      fingerprint: trusted?.fingerprint ?? device.fingerprint,
      verified: verified || trusted != null,
    );
    _sub = ref
        .read(backendProvider)
        .send(id, target, paths, pin: pin)
        .listen(
          (update) => _onUpdate(id, update),
          onError: (Object e) => _onUpdate(
            id,
            SendUpdate.failed(reason: SendFailure.other, message: '$e'),
          ),
        );
  }

  /// Records that the user compared the codes and they match, which lets the files go out.
  void confirmCode() {
    final current = state;
    if (current == null || current.status != SendStatus.confirming) return;
    ref.read(backendProvider).confirmSend(current.id);
    state = current.copyWith(verified: true, status: SendStatus.waiting);
  }

  /// Sends the same files again, for example with a PIN. A code the user has confirmed counts
  /// for this too: it proved the fingerprint that must answer again.
  void retry({String? pin}) {
    final current = state;
    if (current == null) return;
    start(
      current.device,
      current.paths,
      pin: pin ?? current.pin,
      verified: current.verified,
      shareId: current.shareId,
    );
  }

  void _discardShare(OutgoingTransfer t) {
    final shareId = t.shareId;
    if (shareId != null) {
      ref.read(readyFilesProvider.notifier).discardShare(shareId);
    }
  }

  void _onUpdate(int id, SendUpdate update) {
    final current = state;
    if (current == null || current.id != id) return;
    state = switch (update) {
      SendUpdate_Prepared(:final files, :final totalSize) => current.copyWith(
        status: SendStatus.connecting,
        files: files,
        totalSize: totalSize.toInt(),
      ),
      SendUpdate_ConfirmCode(:final fingerprint, :final verificationCode) =>
        current.copyWith(
          status: SendStatus.confirming,
          verificationCode: verificationCode,
          peerFingerprint: fingerprint,
        ),
      SendUpdate_Connected(:final fingerprint, :final verificationCode) =>
        current.copyWith(
          status: SendStatus.waiting,
          verificationCode: verificationCode,
          peerFingerprint: fingerprint,
        ),
      SendUpdate_Accepted() => current.copyWith(status: SendStatus.sending),
      SendUpdate_Progress(:final fileId, :final sent) => _progress(
        current,
        fileId,
        sent.toInt(),
      ),
      SendUpdate_Reconnecting(:final fileId) => current.copyWith(
        reconnecting: {...current.reconnecting, fileId},
      ),
      SendUpdate_FileSent(:final fileId) => current.copyWith(
        confirmed: {...current.confirmed, fileId},
        reconnecting: current.reconnecting.difference({fileId}),
      ),
      SendUpdate_Done() => current.copyWith(
        status: SendStatus.done,
        sent: {for (final f in current.files) f.id: f.size.toInt()},
        reconnecting: const {},
      ),
      SendUpdate_Cancelled() => current.copyWith(
        status: SendStatus.cancelled,
        reconnecting: const {},
      ),
      SendUpdate_Failed(:final reason, :final message) => current.copyWith(
        status: SendStatus.failed,
        failure: reason,
        failureMessage: message,
        reconnecting: const {},
      ),
    };
    // Only a failed transfer can be tried again.
    if (state?.status == SendStatus.done ||
        state?.status == SendStatus.cancelled) {
      _discardShare(current);
    }
  }

  OutgoingTransfer _progress(OutgoingTransfer t, String fileId, int bytes) {
    final sent = {...t.sent, fileId: bytes};
    t.meter.record(sent.values.fold(0, (a, b) => a + b));
    return t.copyWith(
      status: SendStatus.sending,
      sent: sent,
      // Bytes moving again means the file resumed.
      reconnecting: t.reconnecting.difference({fileId}),
    );
  }

  /// Cancels the running transfer.
  void cancel() {
    final current = state;
    if (current == null || current.isOver) return;
    ref.read(backendProvider).cancelSend(current.id);
  }

  /// Forgets a finished transfer.
  void dismiss() {
    final current = state;
    if (current != null && current.isOver) {
      _sub?.cancel();
      if (current.status == SendStatus.failed) _discardShare(current);
      state = null;
    }
  }
}

final outgoingProvider = NotifierProvider<OutgoingNotifier, OutgoingTransfer?>(
  OutgoingNotifier.new,
);
