import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../rust/api/types.dart';
import '../picked_copies.dart';
import 'nearby.dart';
import 'progress.dart';
import 'providers.dart';
import 'ready_files.dart';
import 'trusted.dart';

/// Where an outgoing transfer stands.
enum SendStatus {
  /// In line behind another transfer. Nothing was started yet.
  queued,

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
    this.text,
    bool? isText,
    this.run = 0,
    this.pin,
    this.verified = false,
    this.shareId,
    this.status = SendStatus.queued,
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
  }) : isText = isText ?? text != null,
       meter = meter ?? RateMeter();

  /// Stays the same when the transfer is tried again.
  final int id;

  /// The id the core knows the latest attempt by; 0 before the first one.
  final int run;

  /// Who the files go to.
  final NearbyDevice device;

  /// What the user picked. Empty for text.
  final List<String> paths;

  /// The text to send, instead of files. Forgotten once it was sent or cancelled.
  final String? text;

  /// Whether this sends text.
  final bool isText;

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

  late final int sentBytes = sent.values.fold(0, (a, b) => a + b);

  /// Whether the transfer is waiting to reconnect: it is still running, but nothing moves.
  bool get isReconnecting =>
      status == SendStatus.sending && reconnecting.isNotEmpty;

  double get fraction => totalSize == 0 ? 0 : sentBytes / totalSize;

  bool get isQueued => status == SendStatus.queued;

  /// Whether this is the transfer being worked on. There is at most one.
  bool get isActive => !isQueued && !isOver;

  bool get isOver =>
      status == SendStatus.done ||
      status == SendStatus.cancelled ||
      status == SendStatus.failed;

  /// Whether trying again as it is could help. A PIN has to be entered first, and an outdated
  /// device updated.
  bool get canRetry =>
      status == SendStatus.failed &&
      switch (failure) {
        SendFailure.pinRequired ||
        SendFailure.outdated ||
        SendFailure.textNotSupported ||
        SendFailure.cannotVerify => false,
        _ => true,
      };

  /// The same transfer, back in line with nothing sent yet.
  OutgoingTransfer again({String? pin}) => OutgoingTransfer(
    id: id,
    run: run,
    device: device,
    paths: paths,
    text: text,
    pin: pin ?? this.pin,
    verified: verified,
    shareId: shareId,
  );

  /// The first step of attempt number `run`. The device may have a new address by now; it still
  /// has to prove the same fingerprint, and keeps the name the user picked it by.
  OutgoingTransfer started(int run, {String? ip, int? port}) =>
      OutgoingTransfer(
        id: id,
        run: run,
        device: NearbyDevice(
          fingerprint: device.fingerprint,
          name: device.name,
          kind: device.kind,
          ip: ip ?? device.ip,
          port: port ?? device.port,
        ),
        paths: paths,
        text: text,
        pin: pin,
        verified: verified,
        shareId: shareId,
        // Text is ready as it is.
        status: isText ? SendStatus.connecting : SendStatus.preparing,
      );

  /// The same transfer without the text itself, which nobody needs any more.
  OutgoingTransfer withoutText() => copyWith(forgetText: true);

  OutgoingTransfer copyWith({
    String? pin,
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
    bool forgetText = false,
  }) => OutgoingTransfer(
    id: id,
    run: run,
    device: device,
    paths: paths,
    text: forgetText ? null : text,
    isText: isText,
    pin: pin ?? this.pin,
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

/// The outgoing transfers, in the order they were added, and what runs them.
///
/// One transfer runs at a time. When it ends, however it ends, the next one in line starts, so
/// one failure never holds up the rest. Finished ones stay in the list until they are dismissed.
/// Nothing here is saved: closing Way2Go forgets the queue.
class SendQueueNotifier extends Notifier<List<OutgoingTransfer>> {
  /// The most sent or cancelled transfers kept in the list; older ones drop off.
  static const _maxFinished = 20;

  StreamSubscription<SendUpdate>? _sub;

  /// Collects the updates that come in hundreds, with their run: bytes sent and files confirmed.
  late EventBatcher<(int, SendUpdate)> _batcher;
  int _nextId = 1;
  int _nextRun = 1;

  @override
  List<OutgoingTransfer> build() {
    final batcher = _batcher = EventBatcher(_applyProgress);
    ref
      ..onDispose(() => _sub?.cancel())
      ..onDispose(batcher.dispose);
    return const [];
  }

  /// Puts `paths`, or `text` instead, for `device` in line, and starts at once if nothing else is
  /// running. Returns the transfer's id.
  ///
  /// `verified` says that the user has just checked `device`'s fingerprint some other way, by
  /// scanning its QR code or link. Without that or a trusted entry, nothing about the files is
  /// sent until [confirmCode]: anyone on the network can announce a device.
  int add(
    NearbyDevice device,
    List<String> paths, {
    String? text,
    String? pin,
    bool verified = false,
    int? shareId,
  }) {
    final id = _nextId++;
    _update([
      ...state,
      OutgoingTransfer(
        id: id,
        device: device,
        paths: paths,
        text: text,
        pin: pin,
        verified: verified,
        shareId: shareId,
      ),
    ]);
    return id;
  }

  /// Records that the user compared the codes and they match, which lets the files go out.
  ///
  /// This proved the other device's fingerprint, so transfers already in line for that same
  /// fingerprint need no comparing of their own.
  void confirmCode(int id) {
    final current = _find(id);
    if (current == null || current.status != SendStatus.confirming) return;
    ref.read(backendProvider).confirmSend(current.run);
    final proven = current.peerFingerprint;
    _update([
      for (final t in state)
        if (t.id == id)
          t.copyWith(verified: true, status: SendStatus.waiting)
        else if (t.isQueued && t.device.fingerprint == proven)
          t.copyWith(verified: true)
        else
          t,
    ]);
  }

  /// Puts a failed transfer back in line, for example with a PIN. A code the user has confirmed
  /// counts for this too: it proved the fingerprint that must answer again.
  ///
  /// The PIN is also used for transfers in line for the same device.
  void retry(int id, {String? pin}) {
    final failed = _find(id);
    if (failed == null || failed.status != SendStatus.failed) return;
    _update([
      for (final t in state)
        if (t.id == id)
          t.again(pin: pin)
        else if (pin != null &&
            t.isQueued &&
            t.device.fingerprint == failed.device.fingerprint)
          t.copyWith(pin: pin)
        else
          t,
    ]);
  }

  /// Puts every transfer that may work this time back in line.
  void retryAll() =>
      _update([for (final t in state) t.canRetry ? t.again() : t]);

  /// Stops the transfer, or takes it out of the line if it has not started.
  void cancel(int id) {
    final t = _find(id);
    if (t == null || t.isOver) return;
    if (t.isQueued) {
      _remove((other) => other.id == id);
    } else {
      ref.read(backendProvider).cancelSend(t.run);
    }
  }

  /// Forgets a transfer that is over.
  void dismiss(int id) => _remove((t) => t.id == id && t.isOver);

  /// Forgets every transfer that was sent or cancelled. Failed ones stay, to be tried again.
  void clearFinished() =>
      _remove((t) => t.isOver && t.status != SendStatus.failed);

  OutgoingTransfer? _find(int id) => state.where((t) => t.id == id).firstOrNull;

  void _remove(bool Function(OutgoingTransfer) test) {
    // A transfer that was sent or cancelled gave up its copies already.
    state
        .where((t) => test(t) && (t.isQueued || t.status == SendStatus.failed))
        .forEach(_discardCopies);
    _update([
      for (final t in state)
        if (!test(t)) t,
    ]);
  }

  /// Takes over `next`, starting the first transfer in line if none is running.
  void _update(List<OutgoingTransfer> next) {
    OutgoingTransfer? starting;
    if (!next.any((t) => t.isActive)) {
      final at = next.indexWhere((t) => t.isQueued);
      if (at >= 0) {
        final waiting = next[at];
        final heard = ref
            .read(nearbyProvider)
            .discovered[waiting.device.fingerprint];
        starting = waiting.started(
          _nextRun++,
          ip: heard?.ip,
          port: heard?.port,
        );
        next = [...next]..[at] = starting;
      }
    }
    // One change of state, so that listeners never see a pause between two transfers: Android
    // would not let a service that stopped then start again in the background.
    state = next;
    if (starting != null) _run(starting);
  }

  /// Hands `t` to the core.
  ///
  /// The core is always told which fingerprint must answer, so a different device at the
  /// same address is refused. For a trusted device that is the fingerprint the user verified.
  void _run(OutgoingTransfer t) {
    _sub?.cancel();
    final trusted = ref
        .read(trustedProvider.notifier)
        .lookup(t.device.fingerprint);
    final target = SendTarget(
      ip: t.device.ip,
      port: t.device.port,
      fingerprint: trusted?.fingerprint ?? t.device.fingerprint,
      verified: t.verified || trusted != null,
    );
    void fail(String message) => _onUpdate(
      t.run,
      SendUpdate.failed(reason: SendFailure.other, message: message),
    );
    final backend = ref.read(backendProvider);
    final text = t.text;
    final updates = text == null
        ? backend.send(t.run, target, t.paths, pin: t.pin)
        : backend.sendText(t.run, target, text, pin: t.pin);
    _sub = updates.listen(
      (update) => _onUpdate(t.run, update),
      onError: (Object e) => fail('$e'),
      // The last update ends the transfer; without one, do not hold up the line.
      // The screen says so in the user's language.
      onDone: () => fail(''),
    );
  }

  void _applyProgress(List<(int, SendUpdate)> updates) {
    final current = state.where((t) => t.isActive).firstOrNull;
    if (current == null) return;
    final own = [
      for (final (run, update) in updates)
        if (run == current.run) update,
    ];
    if (own.isEmpty) return;
    final next = _progressed(current, own);
    state = [for (final t in state) t.id == next.id ? next : t];
  }

  void _onUpdate(int run, SendUpdate update) {
    if (update is SendUpdate_Progress || update is SendUpdate_FileSent) {
      _batcher.add((run, update));
      return;
    }
    _batcher.flush();
    final current = state.where((t) => t.run == run && t.isActive).firstOrNull;
    if (current == null) return;
    var next = _applied(current, update);
    // Only a failed transfer can be tried again, so only that one needs its files or text.
    if (next.isOver && next.status != SendStatus.failed) {
      _discardCopies(next);
      next = next.withoutText();
    }
    final list = [for (final t in state) t.id == next.id ? next : t];
    if (next.isOver) {
      final finished = [
        for (final t in list)
          if (t.isOver && t.status != SendStatus.failed) t,
      ];
      if (finished.length > _maxFinished) list.remove(finished.first);
    }
    _update(list);
  }

  OutgoingTransfer _applied(OutgoingTransfer current, SendUpdate update) =>
      switch (update) {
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
        SendUpdate_Reconnecting(:final fileId) => current.copyWith(
          reconnecting: {...current.reconnecting, fileId},
        ),
        // Come in batches, see [_progressed].
        SendUpdate_Progress() || SendUpdate_FileSent() => current,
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

  /// `t` after a batch of bytes sent and files confirmed. Copies each map once for the whole batch.
  static OutgoingTransfer _progressed(
    OutgoingTransfer t,
    List<SendUpdate> updates,
  ) {
    final sent = {...t.sent};
    final confirmed = {...t.confirmed};
    final reconnecting = {...t.reconnecting};
    var moved = false;
    for (final update in updates) {
      switch (update) {
        case SendUpdate_Progress(:final fileId):
          sent[fileId] = update.sent.toInt();
          // Bytes moving again means the file resumed.
          reconnecting.remove(fileId);
          moved = true;
        case SendUpdate_FileSent(:final fileId):
          confirmed.add(fileId);
          reconnecting.remove(fileId);
        default:
      }
    }
    final next = t.copyWith(
      status: moved ? SendStatus.sending : t.status,
      sent: sent,
      confirmed: confirmed,
      reconnecting: reconnecting,
    );
    if (moved) t.meter.record(next.sentBytes);
    return next;
  }

  /// Deletes the temporary copies of a transfer's files, if there are any.
  void _discardCopies(OutgoingTransfer t) {
    ref.read(pickedCopiesProvider)(t.paths);
    final shareId = t.shareId;
    if (shareId != null) {
      ref.read(readyFilesProvider.notifier).discardShare(shareId);
    }
  }
}

final sendQueueProvider =
    NotifierProvider<SendQueueNotifier, List<OutgoingTransfer>>(
      SendQueueNotifier.new,
    );
