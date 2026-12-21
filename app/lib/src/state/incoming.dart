import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../rust/api/types.dart';
import 'progress.dart';
import 'providers.dart';
import 'settings.dart';
import 'trusted.dart';

/// Where an incoming transfer stands.
enum IncomingStatus {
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
    this.status = IncomingStatus.asking,
    this.received = const {},
    this.saved = const {},
    this.failed = const {},
    this.interrupted = const {},
    this.cancelledByPeer = false,
    RateMeter? meter,
  }) : meter = meter ?? RateMeter();

  final String session;
  final String senderName;
  final DeviceKind senderKind;
  final String fingerprint;
  final String verificationCode;
  final List<TransferFile> files;
  final int totalSize;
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

  /// Speed of the transfer.
  final RateMeter meter;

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
  }) => IncomingTransfer(
    session: session,
    senderName: senderName,
    senderKind: senderKind,
    fingerprint: fingerprint,
    verificationCode: verificationCode,
    files: files,
    totalSize: totalSize,
    status: status ?? this.status,
    received: received ?? this.received,
    saved: saved ?? this.saved,
    failed: failed ?? this.failed,
    interrupted: interrupted ?? this.interrupted,
    cancelledByPeer: cancelledByPeer ?? this.cancelledByPeer,
    meter: meter,
  );
}

/// Tracks the current incoming transfer. Way2Go receives one transfer at a time.
class IncomingNotifier extends Notifier<IncomingTransfer?> {
  @override
  IncomingTransfer? build() {
    final sub = ref.watch(backendProvider).events.listen(_onEvent);
    ref.onDispose(sub.cancel);
    return null;
  }

  void _onEvent(NodeEvent event) {
    final current = state;
    switch (event) {
      case NodeEvent_IncomingOffer():
        final trusted = ref.read(trustedProvider.notifier);
        if (trusted.lookup(event.fingerprint) != null) {
          // The fingerprint is proven by now, so the name it gives is worth keeping.
          trusted.sawName(event.fingerprint, event.senderName);
        } else if (ref.read(settingsProvider).onlyTrusted) {
          // Declined without asking, as the user chose.
          ref
              .read(backendProvider)
              .respondToOffer(event.session, accept: false);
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
        );
      case NodeEvent_IncomingProgress(:final session, :final fileId):
        if (current?.session != session) return;
        final received = {...current!.received, fileId: event.received.toInt()};
        current.meter.record(received.values.fold(0, (a, b) => a + b));
        state = current.copyWith(
          status: IncomingStatus.receiving,
          received: received,
          interrupted: current.interrupted.difference({fileId}),
        );
      case NodeEvent_FileReceived(:final session, :final fileId, :final path):
        if (current?.session != session) return;
        final size = current!.files
            .firstWhere(
              (f) => f.id == fileId,
              orElse: () => current.files.first,
            )
            .size
            .toInt();
        state = current.copyWith(
          received: {...current.received, fileId: size},
          saved: {...current.saved, fileId: path},
          interrupted: current.interrupted.difference({fileId}),
        );
      case NodeEvent_IncomingInterrupted(:final session, :final fileId):
        if (current?.session != session) return;
        state = current!.copyWith(
          interrupted: {...current.interrupted, fileId},
        );
      case NodeEvent_IncomingResumed(:final session, :final fileId):
        if (current?.session != session) return;
        state = current!.copyWith(
          interrupted: current.interrupted.difference({fileId}),
        );
      case NodeEvent_FileFailed(:final session, :final fileId, :final error):
        if (current?.session != session) return;
        state = current!.copyWith(
          failed: {...current.failed, fileId: error},
          interrupted: current.interrupted.difference({fileId}),
        );
      case NodeEvent_IncomingFinished(:final session):
        if (current?.session != session) return;
        state = current!.copyWith(
          status: IncomingStatus.finished,
          interrupted: const {},
        );
      case NodeEvent_IncomingCancelled(:final session, :final byPeer):
        if (current?.session != session) return;
        state = current!.copyWith(
          status: IncomingStatus.cancelled,
          cancelledByPeer: byPeer,
          interrupted: const {},
        );
      default:
        break;
    }
  }

  /// Accepts the waiting offer.
  void accept() {
    final current = state;
    if (current == null || current.status != IncomingStatus.asking) return;
    if (ref
        .read(backendProvider)
        .respondToOffer(current.session, accept: true)) {
      state = current.copyWith(status: IncomingStatus.receiving);
    } else {
      // The sender gave up or the offer timed out.
      state = current.copyWith(
        status: IncomingStatus.cancelled,
        cancelledByPeer: true,
      );
    }
  }

  /// Declines the waiting offer.
  void decline() {
    final current = state;
    if (current == null || current.status != IncomingStatus.asking) return;
    ref.read(backendProvider).respondToOffer(current.session, accept: false);
    state = current.copyWith(status: IncomingStatus.cancelled);
  }

  /// Stops a transfer in progress and deletes its partial files.
  void cancel() {
    final current = state;
    if (current == null) return;
    ref.read(backendProvider).cancelIncoming(current.session);
    state = current.copyWith(status: IncomingStatus.cancelled);
  }

  /// Clears a finished or cancelled transfer.
  void dismiss() {
    final current = state;
    if (current != null &&
        (current.status == IncomingStatus.finished ||
            current.status == IncomingStatus.cancelled)) {
      state = null;
    }
  }
}

final incomingProvider = NotifierProvider<IncomingNotifier, IncomingTransfer?>(
  IncomingNotifier.new,
);
