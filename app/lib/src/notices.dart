/// What notifications say, on Android and Windows alike, and when there is something to say.
///
/// Notifications can be seen by whoever looks at the screen, so they hold no file names, folders
/// or verification codes. Device names were chosen by other devices, so they go through
/// [noticeName].
library;

import 'package:flutter/foundation.dart';

import 'format.dart';
import 'l10n.dart';
import 'rust/api/types.dart';
import 'state/incoming.dart';
import 'state/outgoing.dart';

/// Why there is a notification.
enum NoticeKind {
  /// Another device wants to send files.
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

/// The notification for a sender waiting for an answer, or null.
OfferNotice? describeOffer(AppLocalizations l10n, IncomingTransfer? incoming) {
  if (incoming == null || !incoming.isPrompt) return null;
  return OfferNotice(
    session: incoming.session,
    title: l10n.wantsToSendFiles(_titleName(l10n, incoming.senderName)),
    text: incoming.status == IncomingStatus.verifying
        ? l10n.noticeOpenToCompare
        : l10n.noticeOffer(
            incoming.files.length,
            formatBytes(l10n, incoming.totalSize),
          ),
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
/// (`accepted` is false).
Notice? describeReceived(
  AppLocalizations l10n,
  IncomingTransfer t, {
  required bool accepted,
}) {
  final name = _titleName(l10n, t.senderName);
  final total = t.files.length;
  final saved = t.saved.length;
  final (String title, String text) message;
  switch (t.status) {
    case IncomingStatus.finished when t.failed.isEmpty:
      message = (l10n.noticeReceived(total), l10n.fromDevice(name));
    case IncomingStatus.finished when saved == 0:
      message = (l10n.noticeNotReceived(name), l10n.noticeSeeWhatWentWrong);
    case IncomingStatus.finished:
      message = (
        l10n.noticeReceivedSome(saved, total),
        l10n.noticeRestMissing(name),
      );
    case IncomingStatus.cancelled when t.cancelledByPeer && accepted:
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
    case SendStatus.done:
      message = (l10n.noticeSent(t.files.length), l10n.toDevice(name));
    case SendStatus.failed when t.failure == SendFailure.pinRequired:
      message = (l10n.noticeAsksForPin(name), l10n.noticeOpenToEnterPin);
    case SendStatus.failed when t.failure == SendFailure.declined:
      message = (l10n.noticeNotAccepted(name), l10n.noticeOpenToRetry);
    case SendStatus.failed:
      message = (l10n.noticeNotSent(name), l10n.noticeSeeWhatWentWrong);
    default:
      return null;
  }
  return Notice(kind: NoticeKind.ended, title: message.$1, text: message.$2);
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
          accepted: _accepted.contains(t.session),
        );
        if (notice != null) notices.add(notice);
      }
    }
    for (final t in queue) {
      final code = describeCode(l10n, t);
      if (code != null && _codes.add(t.run)) notices.add(code);
      if (t.isOver && _sent.add(t.run)) {
        final notice = describeSent(l10n, t);
        if (notice != null) notices.add(notice);
      }
    }
    return notices;
  }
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
