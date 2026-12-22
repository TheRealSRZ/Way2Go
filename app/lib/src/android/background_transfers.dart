import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../l10n.dart';
import '../notices.dart';
import '../platform.dart';
import '../state/incoming.dart';
import '../state/language.dart';
import '../state/outgoing.dart';

/// The Android side of background transfers, or null where there is none (desktop, tests).
/// Tests override it with a fake.
final backgroundHostProvider = Provider<AndroidPlatform?>(
  (ref) => Platform.isAndroid ? const AndroidPlatform() : null,
);

/// Keeps Android transfers running in the background.
///
/// Watches the current send and receive and, on Android:
/// - runs the foreground service (with its progress notification) only while a transfer is
///   active, and stops it as soon as none is;
/// - shows a notification for an incoming offer while the app is not on screen, which only
///   opens the app: accepting needs the verification code, which only the app shows;
/// - shows a notification when a transfer ends while the app is not on screen;
/// - asks Android to index each received file, so galleries and file managers list it.
///
/// Does nothing where [backgroundHostProvider] is null.
class BackgroundTransfers extends ConsumerStatefulWidget {
  const BackgroundTransfers({required this.child, super.key});

  final Widget child;

  @override
  ConsumerState<BackgroundTransfers> createState() =>
      _BackgroundTransfersState();
}

class _BackgroundTransfersState extends ConsumerState<BackgroundTransfers> {
  BackgroundTransferController? _controller;

  @override
  void initState() {
    super.initState();
    final host = ref.read(backgroundHostProvider);
    if (host == null) return;
    final controller = BackgroundTransferController(host);
    _controller = controller;
    final feed = NoticeFeed();
    void update() {
      final l10n = stringsNow(ref.read);
      final incoming = ref.read(incomingProvider);
      final queue = ref.read(sendQueueProvider);
      final outgoing = queue.where((t) => t.isActive).firstOrNull;
      final waiting = queue.where((t) => t.isQueued).length;
      // Before the service stops, which is what lets Android put the app to sleep.
      for (final notice in feed.next(l10n, incoming, queue)) {
        // The offer and the running transfer have notifications of their own.
        if (notice.kind == NoticeKind.ended) controller.onEnded(notice);
      }
      controller
        ..onOffer(describeOffer(l10n, incoming))
        ..onTransfers(
          describeTransfers(l10n, incoming, outgoing, waiting: waiting),
        );
      final receiving = incoming?.running ?? incoming;
      if (receiving != null) {
        controller.onSaved(receiving.session, receiving.saved.values);
      }
    }

    ref
      ..listenManual(incomingProvider, (_, _) => update())
      ..listenManual(sendQueueProvider, (_, _) => update());
    // Puts the notification of a running transfer in the new language.
    listenToLanguage(ref, update);
    update();
  }

  @override
  void dispose() {
    _controller?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

/// What the ongoing transfer notification shows.
@immutable
class TransferNotice {
  const TransferNotice({required this.title, required this.text, this.percent});

  final String title;
  final String text;

  /// 0 to 100, or null for a moving bar.
  final int? percent;

  @override
  bool operator ==(Object other) =>
      other is TransferNotice &&
      other.title == title &&
      other.text == text &&
      other.percent == percent;

  @override
  int get hashCode => Object.hash(title, text, percent);

  @override
  String toString() => 'TransferNotice($title, $text, $percent)';
}

/// The notification for whatever is running, or null when no transfer is active (so the
/// service should stop). An offer still waiting for an answer is not active: the service
/// starts once the user accepts it, with the app on screen. A transfer waiting for a dropped
/// connection to come back is active, also while another offer is on screen: it keeps its
/// status (receiving or sending), so the service keeps running and the transfer can resume
/// while the app is in the background.
TransferNotice? describeTransfers(
  AppLocalizations l10n,
  IncomingTransfer? incoming,
  OutgoingTransfer? outgoing, {
  int waiting = 0,
}) {
  final receiving = incoming?.running;
  final sending = outgoing != null && outgoing.isActive ? outgoing : null;
  final more = waiting == 0 ? '' : ' · ${l10n.moreWaiting(waiting)}';

  if (receiving != null && sending != null) {
    final total = receiving.totalSize + sending.totalSize;
    final done = receiving.receivedBytes + sending.sentBytes;
    return TransferNotice(
      title: l10n.ongoingBoth,
      text: l10n.ongoingBothCounts(
        receiving.files.length,
        sending.files.length,
      ),
      percent: _percent(done, total),
    );
  }
  if (receiving != null) {
    final percent = _percent(receiving.receivedBytes, receiving.totalSize);
    final name = noticeName(l10n, receiving.senderName);
    return TransferNotice(
      title: receiving.waitingForSender
          ? l10n.ongoingWaitingForSender(name)
          : l10n.ongoingReceiving(name),
      text: '${l10n.fileCount(receiving.files.length)} · $percent%',
      percent: percent,
    );
  }
  if (sending != null) {
    final name = noticeName(l10n, sending.device.name);
    final files = sending.files.isEmpty
        ? 'Way2Go'
        : l10n.fileCount(sending.files.length);
    switch (sending.status) {
      case SendStatus.sending:
        final percent = _percent(sending.sentBytes, sending.totalSize);
        return TransferNotice(
          title: sending.isReconnecting
              ? l10n.ongoingReconnecting(name)
              : l10n.ongoingSending(name),
          text: '$files · $percent%$more',
          percent: percent,
        );
      case SendStatus.confirming:
        return TransferNotice(
          title: l10n.compareCodeWith(name),
          text: l10n.ongoingCodeText,
        );
      case SendStatus.waiting:
        return TransferNotice(
          title: l10n.ongoingWaiting(name),
          text: '$files$more',
        );
      case SendStatus.queued:
      case SendStatus.preparing:
      case SendStatus.connecting:
      case SendStatus.done:
      case SendStatus.cancelled:
      case SendStatus.failed:
        return TransferNotice(title: l10n.ongoingConnecting(name), text: files);
    }
  }
  return null;
}

int _percent(int done, int total) {
  if (total <= 0) return 0;
  return (done * 100 ~/ total).clamp(0, 100);
}

/// Turns transfer state into calls to the Android side, without flooding it: notification
/// updates at most once per [minInterval] (Android drops updates that come faster anyway),
/// except that a change of title goes out at once.
class BackgroundTransferController {
  BackgroundTransferController(
    this._host, {
    this.minInterval = const Duration(seconds: 1),
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now;

  final AndroidPlatform _host;
  final DateTime Function() _clock;

  /// Shortest time between two notification updates.
  final Duration minInterval;

  /// Whether a transfer is active, so the service should be running.
  bool _active = false;

  /// Whether Android confirmed that the service started.
  bool _serviceUp = false;

  /// Counts service runs, so a late answer to an old start is ignored.
  int _run = 0;

  TransferNotice? _shown;
  DateTime? _shownAt;
  TransferNotice? _latest;
  Timer? _pending;
  bool _askedForPermission = false;

  String? _offerSession;

  String? _scanSession;
  final Set<String> _scanned = {};

  /// Called with the current notice whenever transfers change; null once none is active.
  void onTransfers(TransferNotice? notice) {
    _latest = notice;
    if (notice == null) {
      _stop();
      return;
    }
    if (!_active) {
      _active = true;
      _run++;
      if (!_askedForPermission) {
        _askedForPermission = true;
        unawaited(_host.requestNotificationPermission());
      }
      _show(notice);
      return;
    }
    if (notice == _shown) return;
    final shownAt = _shownAt;
    final wait = shownAt == null
        ? Duration.zero
        : minInterval - _clock().difference(shownAt);
    if (notice.title != _shown?.title || wait <= Duration.zero) {
      _pending?.cancel();
      _pending = null;
      _show(notice);
    } else {
      _pending ??= Timer(wait, _showLatest);
    }
  }

  /// Called with the offer waiting for an answer, or null.
  void onOffer(OfferNotice? offer) {
    if (offer?.session == _offerSession) return;
    if (_offerSession != null) unawaited(_host.cancelIncomingOffer());
    _offerSession = offer?.session;
    if (offer != null) {
      unawaited(_host.showIncomingOffer(title: offer.title, text: offer.text));
    }
  }

  /// Called once for each transfer that ended with something to tell.
  void onEnded(Notice notice) => unawaited(
    _host.showFinishedTransfer(title: notice.title, text: notice.text),
  );

  /// Called with the saved paths of the current incoming transfer; each new one is indexed.
  void onSaved(String session, Iterable<String> paths) {
    if (session != _scanSession) {
      _scanSession = session;
      _scanned.clear();
    }
    for (final path in paths) {
      if (_scanned.add(path)) unawaited(_host.scanMediaFile(path));
    }
  }

  /// Stops everything, for example when the app's UI goes away.
  void dispose() {
    _stop();
    if (_offerSession != null) {
      _offerSession = null;
      unawaited(_host.cancelIncomingOffer());
    }
  }

  void _showLatest() {
    _pending = null;
    final latest = _latest;
    if (_active && latest != null && latest != _shown) _show(latest);
  }

  /// Starts the service if it is not confirmed running (retrying, throttled, if Android
  /// refused, for example while the app was in the background), else updates it.
  void _show(TransferNotice notice) {
    _shown = notice;
    _shownAt = _clock();
    if (_serviceUp) {
      unawaited(
        _host.updateTransferService(
          title: notice.title,
          text: notice.text,
          percent: notice.percent,
        ),
      );
      return;
    }
    final run = _run;
    unawaited(
      _host
          .startTransferService(
            title: notice.title,
            text: notice.text,
            percent: notice.percent,
          )
          .then((started) {
            if (started && _active && run == _run) _serviceUp = true;
          }),
    );
  }

  void _stop() {
    _pending?.cancel();
    _pending = null;
    if (!_active) return;
    _active = false;
    _serviceUp = false;
    _shown = null;
    _shownAt = null;
    unawaited(_host.stopTransferService());
  }
}
