import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../rust/api/types.dart';
import 'progress.dart';
import 'providers.dart';
import 'settings.dart';
import 'trusted.dart';

/// Where an incoming transfer stands.
enum IncomingStatus {
  /// The sender's user is comparing codes. What they want to send is not known yet.
  verifying,

  /// Waiting for this user to accept or decline.
  asking,

  /// Accepted; files are arriving.
  receiving,

  /// Every file arrived or failed.
  finished,

  /// Declined here, or cancelled by either side.
  cancelled,
}

/// One incoming transfer, from offer to finish.
class IncomingTransfer {
  IncomingTransfer({
    required this.session,
    required this.senderName,
    required this.senderKind,
    required this.fingerprint,
    required this.verificationCode,
    required this.files,
    required this.totalSize,
    this.enoughSpace = true,
    this.status = IncomingStatus.asking,
    this.received = const {},
    this.saved = const {},
    this.failed = const {},
    this.interrupted = const {},
    this.cancelledByPeer = false,
    this.paused,
    RateMeter? meter,
  }) : meter = meter ?? RateMeter();

  final String session;
  final String senderName;
  final DeviceKind senderKind;
  final String fingerprint;
  final String verificationCode;
  final List<TransferFile> files;
  final int totalSize;

  /// Whether the files fit. If not, the offer can only be declined.
  final bool enoughSpace;

  final IncomingStatus status;

  /// Bytes received per file id.
  final Map<String, int> received;

  /// Saved path per file id.
  final Map<String, String> saved;

  /// Error per file id.
  final Map<String, String> failed;

  /// File ids whose connection dropped; their data is kept while the sender reconnects.
  final Set<String> interrupted;

  /// For [IncomingStatus.cancelled]: whether the sender cancelled.
  final bool cancelledByPeer;

  /// The earlier transfer that was waiting for its sender to reconnect when this one arrived.
  /// Accepting this one ends it.
  final IncomingTransfer? paused;

  /// Speed of the transfer.
  final RateMeter meter;

  /// Whether this user has yet to answer.
  bool get isPrompt =>
      status == IncomingStatus.verifying || status == IncomingStatus.asking;

  /// The accepted transfer that is still under way: this one, the [paused] one, or none.
  IncomingTransfer? get running =>
      status == IncomingStatus.receiving ? this : paused?.running;

  /// Whether the transfer is waiting for the sender to reconnect. It is still running.
  bool get waitingForSender =>
      status == IncomingStatus.receiving && interrupted.isNotEmpty;

  /// Bytes received across all files.
  int get receivedBytes => received.values.fold(0, (a, b) => a + b);

  /// 0 to 1.
  double get fraction => totalSize == 0 ? 1 : receivedBytes / totalSize;

  IncomingTransfer copyWith({
    IncomingStatus? status,
    Map<String, int>? received,
    Map<String, String>? saved,
    Map<String, String>? failed,
    Set<String>? interrupted,
    bool? cancelledByPeer,
    IncomingTransfer? paused,
  }) => IncomingTransfer(
    session: session,
    senderName: senderName,
    senderKind: senderKind,
    fingerprint: fingerprint,
    verificationCode: verificationCode,
    files: files,
    totalSize: totalSize,
    enoughSpace: enoughSpace,
    status: status ?? this.status,
    received: received ?? this.received,
    saved: saved ?? this.saved,
    failed: failed ?? this.failed,
    interrupted: interrupted ?? this.interrupted,
    cancelledByPeer: cancelledByPeer ?? this.cancelledByPeer,
    paused: paused ?? this.paused,
    meter: meter,
  );
}

/// The fingerprints that may ask to send files, or null for everyone. `IncomingWatcher` passes
/// it to the core, which turns other senders away before they learn anything about this device.
final allowedSendersProvider = Provider<List<String>?>(
  (ref) => ref.watch(settingsProvider.select((s) => s.onlyTrusted))
      ? ref.watch(trustedProvider).keys.toList()
      : null,
);

/// Tracks the current incoming transfer. Way2Go receives one transfer at a time.
///
/// A sender may still ask while a transfer waits for its own sender to reconnect. The waiting
/// one is then kept as [IncomingTransfer.paused], and comes back if the new one does not go
/// ahead.
class IncomingNotifier extends Notifier<IncomingTransfer?> {
  @override
  IncomingTransfer? build() {
    final sub = ref.watch(backendProvider).events.listen(_onEvent);
    ref.onDispose(sub.cancel);
    return null;
  }

  void _onEvent(NodeEvent event) {
    switch (event) {
      case NodeEvent_IncomingVerifying():
        if (!_mayAsk(event.session, event.fingerprint, event.senderName)) {
          return;
        }
        state = IncomingTransfer(
          session: event.session,
          senderName: event.senderName,
          senderKind: event.senderKind,
          fingerprint: event.fingerprint,
          verificationCode: event.verificationCode,
          files: const [],
          totalSize: 0,
          status: IncomingStatus.verifying,
          paused: _running,
        );
      case NodeEvent_IncomingOffer():
        if (!_mayAsk(event.session, event.fingerprint, event.senderName)) {
          return;
        }
        state = IncomingTransfer(
          session: event.session,
          senderName: event.senderName,
          senderKind: event.senderKind,
          fingerprint: event.fingerprint,
          verificationCode: event.verificationCode,
          files: event.files,
          totalSize: event.totalSize.toInt(),
          enoughSpace: event.enoughSpace,
          paused: _running,
        );
      default:
        final current = state;
        final paused = current?.paused;
        final session = _sessionOf(event);
        if (current == null || session == null) return;
        if (session == current.session) {
          state = _advance(current, event);
        } else if (paused != null && session == paused.session) {
          state = current.copyWith(paused: _advance(paused, event));
        }
    }
  }

  /// Whether a sender may ask at all. The core has turned away devices that are not on the
  /// list already; this covers a change of the setting in the meantime.
  bool _mayAsk(String session, String fingerprint, String name) {
    final trusted = ref.read(trustedProvider.notifier);
    if (trusted.lookup(fingerprint) != null) {
      // The fingerprint is proven by now, so the name it gives is worth keeping.
      trusted.sawName(fingerprint, name);
      return true;
    }
    if (!ref.read(settingsProvider).onlyTrusted) return true;
    ref.read(backendProvider).respondToOffer(session, accept: false);
    return false;
  }

  /// The accepted transfer that is still under way, if any.
  IncomingTransfer? get _running => state?.running;

  static String? _sessionOf(NodeEvent event) => switch (event) {
    NodeEvent_IncomingProgress(:final session) => session,
    NodeEvent_FileReceived(:final session) => session,
    NodeEvent_IncomingInterrupted(:final session) => session,
    NodeEvent_IncomingResumed(:final session) => session,
    NodeEvent_FileFailed(:final session) => session,
    NodeEvent_IncomingFinished(:final session) => session,
    NodeEvent_IncomingCancelled(:final session) => session,
    _ => null,
  };

  /// `t` after one of its events.
  static IncomingTransfer _advance(IncomingTransfer t, NodeEvent event) {
    switch (event) {
      case NodeEvent_IncomingProgress(:final fileId):
        final received = {...t.received, fileId: event.received.toInt()};
        t.meter.record(received.values.fold(0, (a, b) => a + b));
        return t.copyWith(
          status: IncomingStatus.receiving,
          received: received,
          interrupted: t.interrupted.difference({fileId}),
        );
      case NodeEvent_FileReceived(:final fileId, :final path):
        final size = t.files
            .firstWhere((f) => f.id == fileId, orElse: () => t.files.first)
            .size
            .toInt();
        return t.copyWith(
          received: {...t.received, fileId: size},
          saved: {...t.saved, fileId: path},
          interrupted: t.interrupted.difference({fileId}),
        );
      case NodeEvent_IncomingInterrupted(:final fileId):
        return t.copyWith(interrupted: {...t.interrupted, fileId});
      case NodeEvent_IncomingResumed(:final fileId):
        return t.copyWith(interrupted: t.interrupted.difference({fileId}));
      case NodeEvent_FileFailed(:final fileId, :final error):
        return t.copyWith(
          failed: {...t.failed, fileId: error},
          interrupted: t.interrupted.difference({fileId}),
        );
      case NodeEvent_IncomingFinished():
        return t.copyWith(
          status: IncomingStatus.finished,
          interrupted: const {},
        );
      case NodeEvent_IncomingCancelled(:final byPeer):
        return t.copyWith(
          status: IncomingStatus.cancelled,
          cancelledByPeer: byPeer,
          interrupted: const {},
        );
      default:
        return t;
    }
  }

  /// Accepts the offer `session`: the one the user was looking at. Does nothing if another one
  /// has taken its place since.
  void accept(String session) {
    final current = state;
    if (current == null ||
        current.session != session ||
        current.status != IncomingStatus.asking ||
        !current.enoughSpace) {
      return;
    }
    if (ref.read(backendProvider).respondToOffer(session, accept: true)) {
      state = current.copyWith(status: IncomingStatus.receiving);
    } else {
      // The sender gave up or the offer timed out.
      state = current.copyWith(
        status: IncomingStatus.cancelled,
        cancelledByPeer: true,
      );
    }
  }

  /// Declines `session`, whether its offer has arrived or its sender still compares codes.
  void decline(String session) {
    final current = state;
    if (current == null || current.session != session || !current.isPrompt) {
      return;
    }
    ref.read(backendProvider).respondToOffer(session, accept: false);
    state = current.copyWith(status: IncomingStatus.cancelled);
  }

  /// Stops a transfer in progress and deletes its partial files.
  void cancel() {
    final current = state;
    if (current == null) return;
    ref.read(backendProvider).cancelIncoming(current.session);
    state = current.copyWith(status: IncomingStatus.cancelled);
  }

  /// Declines or cancels everything, for when receiving is turned off.
  void stopAll() {
    final current = state;
    if (current == null) return;
    final paused = current.paused;
    if (current.isPrompt) {
      decline(current.session);
    } else if (current.status == IncomingStatus.receiving) {
      cancel();
    }
    if (paused != null && paused.status == IncomingStatus.receiving) {
      ref.read(backendProvider).cancelIncoming(paused.session);
      state = state?.copyWith(
        paused: paused.copyWith(status: IncomingStatus.cancelled),
      );
    }
  }

  /// Clears a finished or cancelled transfer. One that was paused for it takes its place.
  void dismiss() {
    final current = state;
    if (current != null &&
        (current.status == IncomingStatus.finished ||
            current.status == IncomingStatus.cancelled)) {
      state = current.running;
    }
  }
}

final incomingProvider = NotifierProvider<IncomingNotifier, IncomingTransfer?>(
  IncomingNotifier.new,
);
