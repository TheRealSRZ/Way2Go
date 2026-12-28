import 'dart:async';
import 'dart:math';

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
    this.batch,
    this.status = SendStatus.queued,
    this.files = const [],
    this.totalSize = 0,
    this.verificationCode,
    this.peerFingerprint,
    this.sent = const {},
    this.confirmed = const {},
    this.reconnecting = const {},
    this.alreadyThere = const {},
    this.skippedBytes = 0,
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

  /// What this has in common with the same files or text on their way to other devices: transfers
  /// the user started together have the same number. Null for one device alone.
  final int? batch;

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

  /// File ids the receiver had already.
  final Set<String> alreadyThere;

  /// Bytes of [alreadyThere] that did not have to be sent. They count as sent, but not for the
  /// speed.
  final int skippedBytes;

  final SendFailure? failure;
  final String? failureMessage;
  final RateMeter meter;

  late final int sentBytes = sent.values.fold(0, (a, b) => a + b);

  /// Whether the transfer is waiting to reconnect: it is still running, but nothing moves.
  bool get isReconnecting =>
      status == SendStatus.sending && reconnecting.isNotEmpty;

  double get fraction => totalSize == 0 ? 0 : sentBytes / totalSize;

  /// Time left at the current speed.
  Duration? get timeLeft => meter.timeLeft(totalSize - skippedBytes);

  bool get isQueued => status == SendStatus.queued;

  /// Whether this is being worked on. Several can be, each to another device.
  bool get isActive => !isQueued && !isOver;

  bool get isOver =>
      status == SendStatus.done ||
      status == SendStatus.cancelled ||
      status == SendStatus.failed;

  /// Whether its files or text are still to be sent, now or when the user tries again.
  bool get needsFiles => !isOver || status == SendStatus.failed;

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
    batch: batch,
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
        batch: batch,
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
    Set<String>? alreadyThere,
    int? skippedBytes,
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
    batch: batch,
    status: status ?? this.status,
    files: files ?? this.files,
    totalSize: totalSize ?? this.totalSize,
    verificationCode: verificationCode ?? this.verificationCode,
    peerFingerprint: peerFingerprint ?? this.peerFingerprint,
    sent: sent ?? this.sent,
    confirmed: confirmed ?? this.confirmed,
    reconnecting: reconnecting ?? this.reconnecting,
    alreadyThere: alreadyThere ?? this.alreadyThere,
    skippedBytes: skippedBytes ?? this.skippedBytes,
    failure: failure ?? this.failure,
    failureMessage: failureMessage ?? this.failureMessage,
    meter: meter,
  );
}

/// Transfers to several devices, taken together: those of one [OutgoingTransfer.batch], or all that
/// run at the same time.
class TransferGroup {
  TransferGroup(Iterable<OutgoingTransfer> transfers)
    : transfers = List.unmodifiable(transfers);

  /// The transfers of `batch` in `queue`.
  TransferGroup.ofBatch(Iterable<OutgoingTransfer> queue, int batch)
    : this(queue.where((t) => t.batch == batch));

  final List<OutgoingTransfer> transfers;

  int _count(bool Function(OutgoingTransfer) test) =>
      transfers.where(test).length;

  late final int sent = _count((t) => t.status == SendStatus.done);
  late final int failed = _count((t) => t.status == SendStatus.failed);

  /// How many [SendQueueNotifier.retryBatch] would try again.
  late final int retriable = _count((t) => t.canRetry);

  bool get isOver => transfers.every((t) => t.isOver);

  /// The one whose code the user has to compare now. There is at most one.
  OutgoingTransfer? get confirming =>
      transfers.where((t) => t.status == SendStatus.confirming).firstOrNull;

  /// Everyone in a batch gets the same, so one that waits is as large as one that is known.
  late final Map<int?, int> _sizes = {
    for (final t in transfers)
      if (t.batch != null && t.totalSize > 0) t.batch: t.totalSize,
  };

  /// Those with something to add up. What failed or was cancelled does not count, nor does text.
  late final List<OutgoingTransfer> _counted = [
    for (final t in transfers)
      if (!t.isText &&
          t.status != SendStatus.failed &&
          t.status != SendStatus.cancelled)
        t,
  ];

  /// Bytes sent to all devices together.
  late final int sentBytes = _counted.fold(0, (sum, t) => sum + t.sentBytes);

  /// Bytes to send to all devices together.
  late final int totalBytes = _counted.fold(
    0,
    (sum, t) => sum + (t.totalSize > 0 ? t.totalSize : _sizes[t.batch] ?? 0),
  );

  /// How much has been sent of all there is to send, 0 to 100, or null while nothing moves yet.
  late final int? percent =
      totalBytes > 0 &&
          _counted.any(
            (t) =>
                t.status == SendStatus.sending || t.status == SendStatus.done,
          )
      ? (sentBytes * 100 ~/ totalBytes).clamp(0, 100)
      : null;

  /// Bytes per second to all devices together, or null until there is something to go by.
  double? get steadySpeed {
    final speeds = [
      for (final t in transfers)
        if (t.status == SendStatus.sending && !t.isReconnecting)
          ?t.meter.steadySpeed,
    ];
    return speeds.isEmpty ? null : speeds.reduce((a, b) => a + b);
  }
}

/// What to say about everything being sent right now: the transfers that run, and those that went
/// out together with one of them.
TransferGroup runningGroup(List<OutgoingTransfer> queue) {
  final batches = {
    for (final t in queue)
      if (t.isActive && t.batch != null) t.batch,
  };
  return TransferGroup(
    queue.where((t) => t.isActive || batches.contains(t.batch)),
  );
}

/// The outgoing transfers, in the order they were added, and what runs them.
///
/// Transfers to different devices run side by side, up to [maxActive]. Those to the same device go
/// one after another, because a receiver takes one at a time. When one ends, however it ends, the
/// next one that can start does, so one failure never holds up the rest. Finished ones stay in the
/// list until they are dismissed. Nothing here is saved: closing Way2Go forgets the queue.
///
/// Codes are compared for one device at a time. The user can only look at one other screen at a
/// time, a receiver waits for only two minutes, and two codes next to each other would invite
/// confirming the wrong one.
class SendQueueNotifier extends Notifier<List<OutgoingTransfer>> {
  /// The most sent or cancelled transfers kept in the list; older ones drop off.
  static const _maxFinished = 20;

  /// The most transfers that run at once. They share one network, so more would only make each of
  /// them slower.
  static const maxActive = 4;

  /// Who is listened to, by run.
  final Map<int, StreamSubscription<SendUpdate>> _subs = {};

  /// Collects the updates that come in hundreds, with their run: bytes sent and files confirmed.
  late EventBatcher<(int, SendUpdate)> _batcher;
  int _nextId = 1;
  int _nextRun = 1;
  int _nextBatch = 1;

  @override
  List<OutgoingTransfer> build() {
    final batcher = _batcher = EventBatcher(_applyProgress);
    ref
      ..onDispose(() {
        for (final sub in _subs.values) {
          sub.cancel();
        }
        _subs.clear();
      })
      ..onDispose(batcher.dispose);
    return const [];
  }

  /// Puts `paths`, or `text` instead, for `device` in line, and starts at once if it can. Returns
  /// the transfer's id.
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

  /// Puts the same `paths` or `text` in line for each of `devices`. Each is a transfer of its own:
  /// with its own code, answer and PIN, and one that fails does not touch the others. Returns the
  /// number they share, see [OutgoingTransfer.batch].
  int addAll(
    Iterable<NearbyDevice> devices,
    List<String> paths, {
    String? text,
    int? shareId,
  }) {
    final batch = _nextBatch++;
    final seen = <String>{};
    _update([
      ...state,
      for (final device in devices)
        if (seen.add(device.fingerprint))
          OutgoingTransfer(
            id: _nextId++,
            device: device,
            paths: paths,
            text: text,
            shareId: shareId,
            batch: batch,
          ),
    ]);
    return batch;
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

  /// Like [retryAll], for the transfers that were started together as `batch`.
  void retryBatch(int batch) => _update([
    for (final t in state) t.batch == batch && t.canRetry ? t.again() : t,
  ]);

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

  /// Stops what is left of `batch`, and takes what has not started out of the line.
  void cancelBatch(int batch) {
    _remove((t) => t.batch == batch && t.isQueued);
    for (final t in state) {
      if (t.batch == batch && t.isActive) {
        ref.read(backendProvider).cancelSend(t.run);
      }
    }
  }

  /// Forgets the transfers of `batch` that are over.
  void dismissBatch(int batch) => _remove((t) => t.batch == batch && t.isOver);

  /// Forgets a transfer that is over.
  void dismiss(int id) => _remove((t) => t.id == id && t.isOver);

  /// Forgets every transfer that was sent or cancelled. Failed ones stay, to be tried again.
  void clearFinished() =>
      _remove((t) => t.isOver && t.status != SendStatus.failed);

  OutgoingTransfer? _find(int id) => state.where((t) => t.id == id).firstOrNull;

  void _remove(bool Function(OutgoingTransfer) test) {
    final rest = [
      for (final t in state)
        if (!test(t)) t,
    ];
    // A transfer that was sent or cancelled gave up its copies already.
    for (final t in state) {
      if (test(t) && t.needsFiles) _discardCopies(t, rest);
    }
    _update(rest);
  }

  /// Takes over `next`, starting whatever can start.
  void _update(List<OutgoingTransfer> next) {
    final starting = <OutgoingTransfer>[];
    // Devices that something runs to, or that something further ahead waits for.
    final taken = {
      for (final t in next)
        if (t.isActive) t.device.fingerprint,
    };
    var active = taken.length;
    var comparing = next.any((t) => t.isActive && _mayAskForCode(t));
    for (var i = 0; i < next.length && active < maxActive; i++) {
      final waiting = next[i];
      if (!waiting.isQueued || !taken.add(waiting.device.fingerprint)) continue;
      final asks = _mayAskForCode(waiting);
      if (asks && comparing) continue;
      final heard = ref
          .read(nearbyProvider)
          .discovered[waiting.device.fingerprint];
      final started = waiting.started(
        _nextRun++,
        ip: heard?.ip,
        port: heard?.port,
      );
      if (starting.isEmpty) next = [...next];
      next[i] = started;
      starting.add(started);
      active++;
      comparing = comparing || asks;
    }
    // One change of state, so that listeners never see a pause between two transfers: Android
    // would not let a service that stopped then start again in the background.
    state = next;
    starting.forEach(_run);
  }

  /// Whether the user has a code to compare for `t`, now or once it is connected.
  bool _mayAskForCode(OutgoingTransfer t) => switch (t.status) {
    SendStatus.confirming => true,
    SendStatus.queued || SendStatus.preparing || SendStatus.connecting =>
      !t.verified &&
          ref.read(trustedProvider.notifier).lookup(t.device.fingerprint) ==
              null,
    _ => false,
  };

  /// Hands `t` to the core.
  ///
  /// The core is always told which fingerprint must answer, so a different device at the
  /// same address is refused. For a trusted device that is the fingerprint the user verified.
  void _run(OutgoingTransfer t) {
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
    _subs[t.run] = updates.listen(
      (update) => _onUpdate(t.run, update),
      onError: (Object e) => fail('$e'),
      // The last update ends the transfer; without one, do not hold up the line.
      // The screen says so in the user's language.
      onDone: () => fail(''),
    );
  }

  void _applyProgress(List<(int, SendUpdate)> updates) {
    final byRun = <int, List<SendUpdate>>{};
    for (final (run, update) in updates) {
      (byRun[run] ??= []).add(update);
    }
    if (!state.any((t) => t.isActive && byRun.containsKey(t.run))) return;
    state = [
      for (final t in state)
        if (t.isActive && byRun.containsKey(t.run))
          _progressed(t, byRun[t.run]!)
        else
          t,
    ];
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
    if (next.isOver) {
      // Nothing that still comes in counts.
      _subs.remove(run)?.cancel();
      if (!next.needsFiles) next = next.withoutText();
    }
    final list = [for (final t in state) t.id == next.id ? next : t];
    if (next.isOver) {
      if (!next.needsFiles) _discardCopies(next, list);
      // The page of a batch that still runs shows all of its devices.
      final running = {
        for (final t in list)
          if (!t.isOver && t.batch != null) t.batch,
      };
      final finished = [
        for (final t in list)
          if (!t.needsFiles && !running.contains(t.batch)) t,
      ];
      finished
          .take(max(0, finished.length - _maxFinished))
          .forEach(list.remove);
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
    final alreadyThere = {...t.alreadyThere};
    var skipped = t.skippedBytes;
    final sizes = updates.any((u) => u is SendUpdate_FileSent && u.alreadyThere)
        ? {for (final f in t.files) f.id: f.size.toInt()}
        : const <String, int>{};
    var moved = false;
    for (final update in updates) {
      switch (update) {
        case SendUpdate_Progress(:final fileId):
          sent[fileId] = update.sent.toInt();
          // Bytes moving again means the file resumed.
          reconnecting.remove(fileId);
          moved = true;
        case SendUpdate_FileSent(:final fileId, alreadyThere: final there):
          confirmed.add(fileId);
          if (there && alreadyThere.add(fileId)) {
            final went = sent[fileId] ?? 0;
            final size = sizes[fileId] ?? went;
            skipped += size - went;
            sent[fileId] = size;
          }
          reconnecting.remove(fileId);
        default:
      }
    }
    final next = t.copyWith(
      status: moved ? SendStatus.sending : t.status,
      sent: sent,
      confirmed: confirmed,
      reconnecting: reconnecting,
      alreadyThere: alreadyThere,
      skippedBytes: skipped,
    );
    if (moved) t.meter.record(next.sentBytes - skipped);
    return next;
  }

  /// Deletes the temporary copies of the files of `t`, if there are any, except for those that one
  /// of `others` still has to send.
  void _discardCopies(OutgoingTransfer t, List<OutgoingTransfer> others) {
    final needing = others.where((o) => o.id != t.id && o.needsFiles).toList();
    final needed = {for (final o in needing) ...o.paths};
    final paths = [
      for (final path in t.paths)
        if (!needed.contains(path)) path,
    ];
    if (paths.isNotEmpty) ref.read(pickedCopiesProvider)(paths);
    final shareId = t.shareId;
    if (shareId != null && !needing.any((o) => o.shareId == shareId)) {
      ref.read(readyFilesProvider.notifier).discardShare(shareId);
    }
  }
}

final sendQueueProvider =
    NotifierProvider<SendQueueNotifier, List<OutgoingTransfer>>(
      SendQueueNotifier.new,
    );
