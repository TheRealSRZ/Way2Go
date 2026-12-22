import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../format.dart';
import '../platform.dart';
import '../state/incoming.dart';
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
    void update() {
      final incoming = ref.read(incomingProvider);
      final queue = ref.read(sendQueueProvider);
      final outgoing = queue.where((t) => t.isActive).firstOrNull;
      final waiting = queue.where((t) => t.isQueued).length;
      controller
        ..onOffer(describeOffer(incoming))
        ..onTransfers(describeTransfers(incoming, outgoing, waiting: waiting));
      final receiving = incoming?.running ?? incoming;
      if (receiving != null) {
        controller.onSaved(receiving.session, receiving.saved.values);
      }
    }

    ref
      ..listenManual(incomingProvider, (_, _) => update())
      ..listenManual(sendQueueProvider, (_, _) => update());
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

/// What the incoming-offer notification shows.
@immutable
class OfferNotice {
  const OfferNotice({
    required this.session,
    required this.title,
    required this.text,
  });

  /// Which offer it is about, so each offer is announced once.
  final String session;
  final String title;
  final String text;
}

/// The notification for whatever is running, or null when no transfer is active (so the
/// service should stop). An offer still waiting for an answer is not active: the service
/// starts once the user accepts it, with the app on screen. A transfer waiting for a dropped
/// connection to come back is active, also while another offer is on screen: it keeps its
/// status (receiving or sending), so the service keeps running and the transfer can resume
/// while the app is in the background.
TransferNotice? describeTransfers(
  IncomingTransfer? incoming,
  OutgoingTransfer? outgoing, {
  int waiting = 0,
}) {
  final receiving = incoming?.running;
  final sending = outgoing != null && outgoing.isActive ? outgoing : null;
  final more = waiting == 0 ? '' : ' · $waiting more waiting';

  if (receiving != null && sending != null) {
    final total = receiving.totalSize + sending.totalSize;
    final done = receiving.receivedBytes + sending.sentBytes;
    return TransferNotice(
      title: 'Sending and receiving files',
      text:
          '${fileCount(receiving.files.length)} in, '
          '${fileCount(sending.files.length)} out',
      percent: _percent(done, total),
    );
  }
  if (receiving != null) {
    final percent = _percent(receiving.receivedBytes, receiving.totalSize);
    final name = noticeName(receiving.senderName);
    return TransferNotice(
      title: receiving.waitingForSender
          ? 'Waiting for $name to reconnect'
          : 'Receiving from $name',
      text: '${fileCount(receiving.files.length)} · $percent%',
      percent: percent,
    );
  }
  if (sending != null) {
    final name = noticeName(sending.device.name);
    final files = sending.files.isEmpty
        ? 'Way2Go'
        : fileCount(sending.files.length);
    switch (sending.status) {
      case SendStatus.sending:
        final percent = _percent(sending.sentBytes, sending.totalSize);
        return TransferNotice(
          title: sending.isReconnecting
              ? 'Reconnecting to $name'
              : 'Sending to $name',
          text: '$files · $percent%$more',
          percent: percent,
        );
      case SendStatus.confirming:
        return TransferNotice(
          title: 'Compare the code with $name',
          text: 'Nothing is sent until you confirm it',
        );
      case SendStatus.waiting:
        return TransferNotice(
          title: 'Waiting for $name to accept',
          text: '$files$more',
        );
      case SendStatus.queued:
      case SendStatus.preparing:
      case SendStatus.connecting:
      case SendStatus.done:
      case SendStatus.cancelled:
      case SendStatus.failed:
        return TransferNotice(title: 'Connecting to $name', text: files);
    }
  }
  return null;
}

/// The notification for a sender waiting for an answer, or null.
OfferNotice? describeOffer(IncomingTransfer? incoming) {
  if (incoming == null || !incoming.isPrompt) return null;
  return OfferNotice(
    session: incoming.session,
    title: '${noticeName(incoming.senderName)} wants to send you files',
    text: incoming.status == IncomingStatus.verifying
        ? 'Open Way2Go to compare the code.'
        : '${fileCount(incoming.files.length)}, '
              '${formatBytes(incoming.totalSize)}. '
              'Open Way2Go to check the code and accept.',
  );
}

int _percent(int done, int total) {
  if (total <= 0) return 0;
  return (done * 100 ~/ total).clamp(0, 100);
}

/// Invisible and control characters, which could hide or reorder text (for example a
/// right-to-left override in a device name).
final _hidden = RegExp(
  r'[\p{Cc}\p{Cf}\p{Co}\p{Cs}\p{Zl}\p{Zp}]',
  unicode: true,
);
final _spaces = RegExp(r'\s+');

/// A device name, which another device chose, made safe for a notification: no control or
/// invisible formatting characters, no line breaks, at most [max] characters.
String noticeName(String name, {int max = 40}) {
  // Line breaks and tabs become spaces first; then anything invisible goes.
  final cleaned = name.replaceAll(_spaces, ' ').replaceAll(_hidden, '').trim();
  if (cleaned.isEmpty) return 'A nearby device';
  final chars = cleaned.runes.toList();
  if (chars.length <= max) return cleaned;
  return '${String.fromCharCodes(chars.take(max - 1)).trimRight()}\u2026';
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
