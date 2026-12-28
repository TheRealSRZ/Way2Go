/// What notifications say, on Android and Windows alike, and when there is something to say.
///
/// Notifications can be seen by whoever looks at the screen, so they hold no file names, folders,
/// verification codes or text that was sent, nor how long it is. Device names were chosen by other devices, so they go through
/// [noticeName].
library;

import 'package:flutter/foundation.dart';

import 'format.dart';
import 'l10n.dart';
import 'rust/api/types.dart';
import 'state/browser_share.dart';
import 'state/incoming.dart';
import 'state/outgoing.dart';

/// Why there is a notification.
enum NoticeKind {
  /// Another device wants to send something.
  offer,

  /// This user has to compare codes before a transfer in line can start.
  code,

  /// A transfer ended.
  ended,
}

/// A notification that is shown once.
@immutable
class Notice {
  const Notice({required this.kind, required this.title, required this.text});

  final NoticeKind kind;
  final String title;
  final String text;

  @override
  bool operator ==(Object other) =>
      other is Notice &&
      other.kind == kind &&
      other.title == title &&
      other.text == text;

  @override
  int get hashCode => Object.hash(kind, title, text);

  @override
  String toString() => 'Notice(${kind.name}, $title, $text)';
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

/// What the ongoing transfer notification shows.
@immutable
class TransferNotice {
  const TransferNotice({
    required this.title,
    required this.text,
    this.percent,
    String? textBesidePercent,
  }) : textBesidePercent = textBesidePercent ?? text;

  final String title;
  final String text;

  /// [text] for where the percentage has a place of its own, as it has on Windows.
  final String textBesidePercent;

  /// 0 to 100, or null while no files move yet.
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
/// Android service should stop). An offer still waiting for an answer is not active: the service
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
  var receiving = incoming?.running;
  // Accepted text is there at once.
  if (receiving != null && receiving.isText) {
    receiving = receiving.paused?.running;
  }
  final sending = outgoing != null && outgoing.isActive ? outgoing : null;
  final more = waiting == 0 ? '' : ' · ${l10n.moreWaiting(waiting)}';

  if (receiving != null && sending != null && !sending.isText) {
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
    final files = l10n.fileCount(receiving.files.length);
    return TransferNotice(
      title: receiving.waitingForSender
          ? l10n.ongoingWaitingForSender(name)
          : l10n.ongoingReceiving(name),
      text: '$files · $percent%',
      textBesidePercent: files,
      percent: percent,
    );
  }
  if (sending != null) {
    final name = noticeName(l10n, sending.device.name);
    final files = sending.isText
        ? l10n.kindText
        : sending.files.isEmpty
        ? 'Way2Go'
        : l10n.fileCount(sending.files.length);
    switch (sending.status) {
      case SendStatus.sending when sending.isText:
        return TransferNotice(
          title: l10n.ongoingSending(name),
          text: '$files$more',
        );
      case SendStatus.sending:
        final percent = _percent(sending.sentBytes, sending.totalSize);
        return TransferNotice(
          title: sending.isReconnecting
              ? l10n.ongoingReconnecting(name)
              : l10n.ongoingSending(name),
          text: '$files · $percent%$more',
          textBesidePercent: '$files$more',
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

/// [describeTransfers] for everything in the `queue` of outgoing transfers. Several at once share the
/// notification, unless there is a code to compare: that comes first, because the other device waits
/// for only two minutes.
TransferNotice? describeOngoing(
  AppLocalizations l10n,
  IncomingTransfer? incoming,
  List<OutgoingTransfer> queue,
) {
  final active = queue.where((t) => t.isActive).toList();
  final waiting = queue.where((t) => t.isQueued).length;
  final group = runningGroup(queue);
  final confirming = group.confirming;
  final receiving = describeTransfers(l10n, incoming, null);
  if (active.length < 2 || confirming != null || receiving != null) {
    // While something is received too, one transfer stands for them all.
    return describeTransfers(
      l10n,
      incoming,
      confirming ??
          active.where((t) => t.status == SendStatus.sending).firstOrNull ??
          active.firstOrNull,
      waiting: waiting,
    );
  }
  final percent = group.percent;
  final more = waiting == 0 ? null : l10n.moreWaiting(waiting);
  return TransferNotice(
    title: l10n.sendingToDevices(active.length),
    text: percent == null && more == null
        ? 'Way2Go'
        : [if (percent != null) '$percent%', ?more].join(' · '),
    textBesidePercent: more ?? '',
    percent: percent,
  );
}

/// The notification for a page that browsers can download from, or null while there is none. It
/// lasts as long as the page, also while nobody is downloading: the page is only there while
/// Android keeps Way2Go awake.
TransferNotice? describeBrowserShare(
  AppLocalizations l10n,
  BrowserShareState? share,
) {
  if (share == null || !share.isOpen) return null;
  final files = l10n.fileCount(share.files.length);
  final running = share.running;
  final percent = running.isEmpty
      ? null
      : _percent(
          running.fold(0, (sum, d) => sum + d.sent),
          running.fold(0, (sum, d) => sum + d.size),
        );
  return TransferNotice(
    title: l10n.browserShareTitle,
    text: percent == null ? files : '$files · $percent%',
    textBesidePercent: files,
    percent: percent,
  );
}

int _percent(int done, int total) {
  if (total <= 0) return 0;
  return (done * 100 ~/ total).clamp(0, 100);
}

/// Says what a sender waiting for an answer wants, as far as this device knows. `name` is the
/// sender's name as it is to be shown.
String wantsToSend(AppLocalizations l10n, IncomingTransfer t, String name) =>
    t.status == IncomingStatus.verifying
    ? l10n.wantsToSendSomething(name)
    : t.isText
    ? l10n.wantsToSendText(name)
    : l10n.wantsToSendFiles(name);

/// The notification for a sender waiting for an answer, or null.
OfferNotice? describeOffer(AppLocalizations l10n, IncomingTransfer? incoming) {
  if (incoming == null || !incoming.isPrompt) return null;
  return OfferNotice(
    session: incoming.session,
    title: wantsToSend(l10n, incoming, _titleName(l10n, incoming.senderName)),
    text: incoming.status == IncomingStatus.verifying
        ? l10n.noticeOpenToCompare
        : incoming.isText
        ? l10n.noticeOfferText
        : l10n.noticeOffer(
            incoming.files.length,
            formatBytes(l10n, incoming.totalSize),
          ),
  );
}

/// The notification for files that are accepted without asking while Android does not let Way2Go keep
/// itself awake, or null. Opening the app is what lets it.
OfferNotice? describeUnprotected(
  AppLocalizations l10n,
  IncomingTransfer? incoming,
) {
  final t = incoming?.running;
  if (t == null || !t.autoAccepted) return null;
  return OfferNotice(
    session: t.session,
    title: l10n.ongoingReceiving(_titleName(l10n, t.senderName)),
    text: l10n.noticeOpenToKeepReceiving,
  );
}

/// The notification for a send that waits for this user to compare codes, or null.
Notice? describeCode(AppLocalizations l10n, OutgoingTransfer t) {
  if (t.status != SendStatus.confirming) return null;
  return Notice(
    kind: NoticeKind.code,
    title: l10n.compareCodeWith(_titleName(l10n, t.device.name)),
    text: l10n.noticeCodeText,
  );
}

/// The notification for an incoming transfer that ended, or null if there is nothing to tell:
/// it is not over, this user ended it, or it never got past the question whether to accept it
/// (`accepted` is false). Text needs none either: it is on screen as soon as it is accepted.
Notice? describeReceived(
  AppLocalizations l10n,
  IncomingTransfer t, {
  required bool accepted,
}) {
  if (t.isText) return null;
  final name = _titleName(l10n, t.senderName);
  final total = t.files.length;
  final saved = t.saved.length;
  final (String title, String text) message;
  switch (t.status) {
    case IncomingStatus.finished when t.failed.isEmpty:
      final here = t.alreadyHere.length;
      message = here == 0
          ? (l10n.noticeReceived(total), l10n.fromDevice(name))
          : here == total
          ? (l10n.noticeAllAlreadyHere(total), l10n.fromDevice(name))
          : (l10n.noticeReceived(total), l10n.noticeFromSomeHere(name, here));
    case IncomingStatus.finished when saved == 0:
      message = (l10n.noticeNotReceived(name), l10n.noticeSeeWhatWentWrong);
    case IncomingStatus.finished:
      message = (
        l10n.noticeReceivedSome(saved, total),
        l10n.noticeRestMissing(name),
      );
    case IncomingStatus.cancelled when !t.endedHere && accepted:
      message = (
        l10n.noticeStoppedEarly(name),
        l10n.noticeArrived(saved, total),
      );
    case IncomingStatus.cancelled ||
        IncomingStatus.verifying ||
        IncomingStatus.asking ||
        IncomingStatus.receiving:
      return null;
  }
  return Notice(kind: NoticeKind.ended, title: message.$1, text: message.$2);
}

/// The notification for a send that ended, or null if it is not over or this user cancelled it.
Notice? describeSent(AppLocalizations l10n, OutgoingTransfer t) {
  final name = _titleName(l10n, t.device.name);
  final (String title, String text) message;
  switch (t.status) {
    case SendStatus.done when t.isText:
      message = (l10n.textSent, l10n.toDevice(name));
    case SendStatus.done:
      final total = t.files.length;
      final there = t.alreadyThere.length;
      message = there == 0
          ? (l10n.noticeSent(total), l10n.toDevice(name))
          : there == total
          ? (l10n.noticeAllAlreadyThere(total), l10n.toDevice(name))
          : (l10n.noticeSent(total), l10n.noticeToSomeThere(name, there));
    case SendStatus.failed when t.failure == SendFailure.pinRequired:
      message = (l10n.noticeAsksForPin(name), l10n.noticeOpenToEnterPin);
    case SendStatus.failed when t.failure == SendFailure.declined:
      message = (
        t.isText
            ? l10n.noticeTextNotAccepted(name)
            : l10n.noticeNotAccepted(name),
        l10n.noticeOpenToRetry,
      );
    case SendStatus.failed:
      message = (
        t.isText ? l10n.noticeTextNotSent(name) : l10n.noticeNotSent(name),
        l10n.noticeSeeWhatWentWrong,
      );
    default:
      return null;
  }
  return Notice(kind: NoticeKind.ended, title: message.$1, text: message.$2);
}

/// The one notification for transfers that were started together, once all of them ended, or null
/// if this user cancelled them.
Notice? describeSentToAll(AppLocalizations l10n, TransferGroup group) {
  final total = group.sent + group.failed;
  if (total < 2) {
    return group.transfers
        .map((t) => describeSent(l10n, t))
        .nonNulls
        .firstOrNull;
  }
  final first = group.transfers.first;
  return Notice(
    kind: NoticeKind.ended,
    title: group.failed == 0
        ? l10n.noticeSentToDevices(total)
        : l10n.sentToSome(group.sent, total),
    text: group.failed > 0
        ? l10n.noticeSeeWhatWentWrong
        : first.isText
        ? l10n.kindText
        : l10n.fileCount(first.files.length),
  );
}

/// Finds what is new to tell the user each time transfers change, and never tells it twice.
class NoticeFeed {
  /// The offer that was announced last. Offers come one at a time.
  String? _offer;

  /// Incoming sessions the user accepted.
  final Set<String> _accepted = {};

  /// Incoming sessions that ended.
  final Set<String> _received = {};

  /// Attempts to send whose code was announced.
  final Set<int> _codes = {};

  /// Attempts to send that ended.
  final Set<int> _sent = {};

  /// The notices that `incoming` and `queue` call for since the last call, in the language of
  /// `l10n`.
  List<Notice> next(
    AppLocalizations l10n,
    IncomingTransfer? incoming,
    List<OutgoingTransfer> queue,
  ) {
    final notices = <Notice>[];
    final offer = describeOffer(l10n, incoming);
    if (offer != null && offer.session != _offer) {
      _offer = offer.session;
      notices.add(
        Notice(kind: NoticeKind.offer, title: offer.title, text: offer.text),
      );
    }
    for (final t in [incoming?.paused, incoming]) {
      if (t == null || t.isPrompt) continue;
      if (t.status == IncomingStatus.receiving) {
        _accepted.add(t.session);
      } else if (_received.add(t.session)) {
        // Whatever still comes in after this is not news: the user may have cancelled.
        final notice = describeReceived(
          l10n,
          t,
          accepted: t.autoAccepted || _accepted.contains(t.session),
        );
        if (notice != null) notices.add(notice);
      }
    }
    for (final t in queue) {
      final code = describeCode(l10n, t);
      if (code != null && _codes.add(t.run)) notices.add(code);
      if (!t.isOver || t.batch != null && !_asksForPin(t)) continue;
      if (_sent.add(t.run)) {
        final notice = describeSent(l10n, t);
        if (notice != null) notices.add(notice);
      }
    }
    // One for all devices, rather than one for each. Only a PIN cannot wait for the last of them.
    for (final batch in {for (final t in queue) ?t.batch}) {
      final group = TransferGroup.ofBatch(queue, batch);
      if (!group.isOver) continue;
      final news = [
        for (final t in group.transfers)
          if (_sent.add(t.run)) t,
      ];
      if (news.isEmpty) continue;
      final notice = describeSentToAll(l10n, group);
      if (notice != null) notices.add(notice);
    }
    return notices;
  }
}

bool _asksForPin(OutgoingTransfer t) =>
    t.status == SendStatus.failed && t.failure == SendFailure.pinRequired;

/// Invisible and control characters, which could hide or reorder text (for example a
/// right-to-left override in a device name).
final _hidden = RegExp(
  r'[\p{Cc}\p{Cf}\p{Co}\p{Cs}\p{Zl}\p{Zp}]',
  unicode: true,
);
final _spaces = RegExp(r'\s+');

/// A device name, which another device chose, made safe for a notification: no control or
/// invisible formatting characters, no line breaks, at most [max] characters.
String noticeName(AppLocalizations l10n, String name, {int max = 40}) {
  // Line breaks and tabs become spaces first; then anything invisible goes.
  final cleaned = name.replaceAll(_spaces, ' ').replaceAll(_hidden, '').trim();
  if (cleaned.isEmpty) return l10n.unknownDevice;
  final chars = cleaned.runes.toList();
  if (chars.length <= max) return cleaned;
  return '${String.fromCharCodes(chars.take(max - 1)).trimRight()}\u2026';
}

/// A name for a title. Shorter, because Windows cuts titles off after 63 characters.
String _titleName(AppLocalizations l10n, String name) =>
    noticeName(l10n, name, max: 28);
