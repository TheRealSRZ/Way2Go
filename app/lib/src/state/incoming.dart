import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../file_risk.dart';
import '../rust/api/types.dart';
import 'progress.dart';
import 'received_texts.dart';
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
    this.textChars,
    this.enoughSpace = true,
    this.ampleSpace = false,
    this.status = IncomingStatus.asking,
    this.received = const {},
    this.saved = const {},
    this.failed = const {},
    this.interrupted = const {},
    this.alreadyHere = const {},
    this.skippedBytes = 0,
    this.autoAccepted = false,
    this.cancelledByPeer = false,
    this.endedHere = false,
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

  /// How many characters the text has, if text is on offer instead of files. The text itself goes
  /// to [receivedTextsProvider] once it is accepted.
  final int? textChars;

  bool get isText => textChars != null;

  /// Whether the files fit. If not, the offer can only be declined.
  final bool enoughSpace;

  /// Whether plenty of room is left after the files. If not, only the user may accept.
  final bool ampleSpace;

  final IncomingStatus status;

  /// Bytes received per file id.
  final Map<String, int> received;

  /// Saved path per file id.
  final Map<String, String> saved;

  /// Error per file id.
  final Map<String, String> failed;

  /// File ids whose connection dropped; their data is kept while the sender reconnects.
  final Set<String> interrupted;

  /// File ids this device had already, so that no second copy was saved.
  final Set<String> alreadyHere;

  /// Bytes of [alreadyHere] that did not have to be sent. They count as received, but not for the
  /// speed.
  final int skippedBytes;

  /// Whether it was accepted without asking, as the user chose for its sender.
  final bool autoAccepted;

  /// For [IncomingStatus.cancelled]: whether the sender cancelled.
  final bool cancelledByPeer;

  /// Whether it is this user who ends it: they cancelled or declined it, or another transfer was
  /// accepted in its place.
  final bool endedHere;

  /// The earlier transfer that was waiting for its sender to reconnect when this one arrived.
  /// Accepting this one ends it.
  final IncomingTransfer? paused;

  /// Speed of the transfer.
  final RateMeter meter;

  /// Whether this user has yet to answer.
  bool get isPrompt =>
      status == IncomingStatus.verifying || status == IncomingStatus.asking;

  /// Whether this came to an end, however it did.
  bool get isOver =>
      status == IncomingStatus.finished || status == IncomingStatus.cancelled;

  /// Whether this came to an end without the user having been asked or told on screen: it was
  /// accepted automatically, and they did not end it.
  bool get isNews =>
      autoAccepted &&
      (status == IncomingStatus.finished ||
          status == IncomingStatus.cancelled && !endedHere);

  /// The accepted transfer that is still under way: this one, the [paused] one, or none.
  IncomingTransfer? get running =>
      status == IncomingStatus.receiving ? this : paused?.running;

  /// Whether the transfer is waiting for the sender to reconnect. It is still running.
  bool get waitingForSender =>
      status == IncomingStatus.receiving && interrupted.isNotEmpty;

  /// Bytes received across all files.
  late final int receivedBytes = received.values.fold(0, (a, b) => a + b);

  /// 0 to 1.
  double get fraction => totalSize == 0 ? 1 : receivedBytes / totalSize;

  /// Time left at the current speed.
  Duration? get timeLeft => meter.timeLeft(totalSize - skippedBytes);

  IncomingTransfer copyWith({
    IncomingStatus? status,
    Map<String, int>? received,
    Map<String, String>? saved,
    Map<String, String>? failed,
    Set<String>? interrupted,
    Set<String>? alreadyHere,
    int? skippedBytes,
    bool? autoAccepted,
    bool? cancelledByPeer,
    bool? endedHere,
    IncomingTransfer? paused,
  }) => IncomingTransfer(
    session: session,
    senderName: senderName,
    senderKind: senderKind,
    fingerprint: fingerprint,
    verificationCode: verificationCode,
    files: files,
    totalSize: totalSize,
    textChars: textChars,
    enoughSpace: enoughSpace,
    ampleSpace: ampleSpace,
    status: status ?? this.status,
    received: received ?? this.received,
    saved: saved ?? this.saved,
    failed: failed ?? this.failed,
    interrupted: interrupted ?? this.interrupted,
    alreadyHere: alreadyHere ?? this.alreadyHere,
    skippedBytes: skippedBytes ?? this.skippedBytes,
    autoAccepted: autoAccepted ?? this.autoAccepted,
    cancelledByPeer: cancelledByPeer ?? this.cancelledByPeer,
    endedHere: endedHere ?? this.endedHere,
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
    final batcher = _batcher = EventBatcher(_applyProgress);
    ref
      ..onDispose(sub.cancel)
      ..onDispose(batcher.dispose);
    return null;
  }

  /// Collects the events that come in hundreds: bytes that moved, and files that arrived.
  late EventBatcher<NodeEvent> _batcher;

  void _applyProgress(List<NodeEvent> events) {
    final current = state;
    if (current == null) return;
    List<NodeEvent> of(String session) => [
      for (final e in events)
        if (_sessionOf(e) == session) e,
    ];
    var next = current;
    final own = of(current.session);
    if (own.isNotEmpty) next = _progressed(next, own);
    final paused = current.paused;
    if (paused != null) {
      final others = of(paused.session);
      if (others.isNotEmpty) {
        next = next.copyWith(paused: _progressed(paused, others));
      }
    }
    if (!identical(next, current)) state = next;
  }

  void _onEvent(NodeEvent event) {
    if (event is NodeEvent_IncomingProgress ||
        event is NodeEvent_FileReceived) {
      _batcher.add(event);
      return;
    }
    _batcher.flush();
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
        final offer = IncomingTransfer(
          session: event.session,
          senderName: event.senderName,
          senderKind: event.senderKind,
          fingerprint: event.fingerprint,
          verificationCode: event.verificationCode,
          files: riskyFirst(event.files),
          totalSize: event.totalSize.toInt(),
          textChars: event.textChars,
          enoughSpace: event.enoughSpace,
          ampleSpace: event.ampleSpace,
          paused: _running,
        );
        state = _mayAutoAccept(offer) ? _autoAccept(offer) : offer;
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
        if (event is NodeEvent_IncomingText) {
          for (final t in [current, ?paused]) {
            if (t.session == session) _keepText(t, event.text);
          }
        }
    }
  }

  /// Whether to accept `offer` without asking. Everything has to be right for that; if anything is
  /// not, or is not known, the user decides as usual.
  bool _mayAutoAccept(IncomingTransfer offer) {
    if (!ref.read(trustedProvider.notifier).mayAutoAccept(offer.fingerprint)) {
      return false;
    }
    // The settings are not the user's own until they had a look at them.
    if (ref.read(startupNoticeProvider)?.settingsUnread ?? false) {
      return false;
    }
    // Text opens by itself once it is accepted, and a file that can run code is for the user to
    // judge.
    if (offer.isText ||
        offer.files.isEmpty ||
        offer.files.any((f) => f.risk != null) ||
        !offer.enoughSpace ||
        !offer.ampleSpace) {
      return false;
    }
    // Never ends what another device was sending, nor takes the place of another question.
    final current = state;
    final running = _running;
    return (running == null || running.fingerprint == offer.fingerprint) &&
        (current == null ||
            !current.isPrompt ||
            current.session == offer.session);
  }

  /// Accepts `offer` as the user chose for its sender, or leaves it for the user to answer if the
  /// core cannot.
  IncomingTransfer _autoAccept(IncomingTransfer offer) {
    final bool accepted;
    try {
      accepted = ref
          .read(backendProvider)
          .respondToOffer(offer.session, accept: true, trusted: true);
    } on Object {
      return offer;
    }
    return accepted
        ? offer.copyWith(
            status: IncomingStatus.receiving,
            autoAccepted: true,
            paused: offer.paused?.copyWith(endedHere: true),
          )
        // The sender gave up already.
        : offer.copyWith(
            status: IncomingStatus.cancelled,
            autoAccepted: true,
            cancelledByPeer: true,
          );
  }

  /// Hands over the text of `t`, which this user has accepted. It is not kept here, where the next
  /// offer takes the place of this one.
  void _keepText(IncomingTransfer t, ReceivedText text) => ref
      .read(receivedTextsProvider.notifier)
      .add(
        session: t.session,
        fingerprint: t.fingerprint,
        senderName: t.senderName,
        senderKind: t.senderKind,
        text: text,
      );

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
    NodeEvent_IncomingText(:final session) => session,
    NodeEvent_FileReceived(:final session) => session,
    NodeEvent_IncomingInterrupted(:final session) => session,
    NodeEvent_IncomingResumed(:final session) => session,
    NodeEvent_FileFailed(:final session) => session,
    NodeEvent_IncomingFinished(:final session) => session,
    NodeEvent_IncomingCancelled(:final session) => session,
    _ => null,
  };

  /// `t` after a batch of progress and arrived files. Copies each map once for the whole batch:
  /// doing that for every event would take ever longer the more files there are.
  static IncomingTransfer _progressed(
    IncomingTransfer t,
    List<NodeEvent> events,
  ) {
    final received = {...t.received};
    final saved = {...t.saved};
    final interrupted = {...t.interrupted};
    final alreadyHere = {...t.alreadyHere};
    var skipped = t.skippedBytes;
    final sizes = events.any((e) => e is NodeEvent_FileReceived)
        ? {for (final f in t.files) f.id: f.size.toInt()}
        : const <String, int>{};
    var moved = false;
    for (final event in events) {
      switch (event) {
        case NodeEvent_IncomingProgress(:final fileId):
          received[fileId] = event.received.toInt();
          interrupted.remove(fileId);
          moved = true;
        case NodeEvent_FileReceived(
          :final fileId,
          :final path,
          alreadyThere: final here,
        ):
          final arrived = received[fileId] ?? 0;
          final size = sizes[fileId] ?? arrived;
          if (here && alreadyHere.add(fileId)) skipped += size - arrived;
          received[fileId] = size;
          saved[fileId] = path;
          interrupted.remove(fileId);
        default:
      }
    }
    final next = t.copyWith(
      // Bytes that were still on their way do not bring back a transfer that is over.
      status: moved && t.isPrompt ? IncomingStatus.receiving : t.status,
      received: received,
      saved: saved,
      interrupted: interrupted,
      alreadyHere: alreadyHere,
      skippedBytes: skipped,
    );
    if (moved) t.meter.record(next.receivedBytes - skipped);
    return next;
  }

  /// `t` after one of its other events.
  static IncomingTransfer _advance(IncomingTransfer t, NodeEvent event) {
    switch (event) {
      case NodeEvent_IncomingInterrupted(:final fileId):
        return t.copyWith(interrupted: {...t.interrupted, fileId});
      case NodeEvent_IncomingResumed(:final fileId):
        return t.copyWith(interrupted: t.interrupted.difference({fileId}));
      case NodeEvent_FileFailed(:final fileId, :final error):
        return t.copyWith(
          failed: {...t.failed, fileId: error},
          interrupted: t.interrupted.difference({fileId}),
        );
      case NodeEvent_IncomingFinished() || NodeEvent_IncomingText():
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
    final accepted = ref
        .read(backendProvider)
        .respondToOffer(
          session,
          accept: true,
          // As it is now, not as it was when the offer came.
          trusted: ref
              .read(trustedProvider.notifier)
              .isTrusted(current.fingerprint),
        );
    if (accepted) {
      state = current.copyWith(
        status: IncomingStatus.receiving,
        paused: current.paused?.copyWith(endedHere: true),
      );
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
    state = current.copyWith(status: IncomingStatus.cancelled, endedHere: true);
  }

  /// Stops a transfer in progress and deletes its partial files.
  void cancel() {
    _batcher.flush();
    final current = state;
    if (current == null) return;
    ref.read(backendProvider).cancelIncoming(current.session);
    state = current.copyWith(status: IncomingStatus.cancelled, endedHere: true);
  }

  /// Declines or cancels everything, for when receiving is turned off.
  void stopAll() {
    _batcher.flush();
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
        paused: paused.copyWith(
          status: IncomingStatus.cancelled,
          endedHere: true,
        ),
      );
    }
  }

  /// Clears a finished or cancelled transfer. One that was paused for it takes its place.
  void dismiss() {
    final current = state;
    if (current != null && current.isOver) {
      state = current.running;
    }
  }
}

final incomingProvider = NotifierProvider<IncomingNotifier, IncomingTransfer?>(
  IncomingNotifier.new,
);
