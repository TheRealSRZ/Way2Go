/// What notifications say, on Android and Windows alike, and when there is something to say.
///
/// Notifications can be seen by whoever looks at the screen, so they hold no file names, folders
/// or verification codes. Device names were chosen by other devices, so they go through
/// [noticeName].
library;

import 'package:flutter/foundation.dart';

import 'format.dart';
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
OfferNotice? describeOffer(IncomingTransfer? incoming) {
  if (incoming == null || !incoming.isPrompt) return null;
  return OfferNotice(
    session: incoming.session,
    title: '${_titleName(incoming.senderName)} wants to send you files',
    text: incoming.status == IncomingStatus.verifying
        ? 'Open Way2Go to compare the code.'
        : '${fileCount(incoming.files.length)}, '
              '${formatBytes(incoming.totalSize)}. '
              'Open Way2Go to check the code and accept.',
  );
}

/// The notification for a send that waits for this user to compare codes, or null.
Notice? describeCode(OutgoingTransfer t) {
  if (t.status != SendStatus.confirming) return null;
  return Notice(
    kind: NoticeKind.code,
    title: 'Compare the code with ${_titleName(t.device.name)}',
    text: 'Nothing is sent until you confirm it in Way2Go.',
  );
}

/// The notification for an incoming transfer that ended, or null if there is nothing to tell:
/// it is not over, this user ended it, or it never got past the question whether to accept it
/// (`accepted` is false).
Notice? describeReceived(IncomingTransfer t, {required bool accepted}) {
  final name = _titleName(t.senderName);
  final total = fileCount(t.files.length);
  final saved = t.saved.length;
  final (String title, String text) message;
  switch (t.status) {
    case IncomingStatus.finished when t.failed.isEmpty:
      message = ('Received $total', 'From $name');
    case IncomingStatus.finished when saved == 0:
      message = (
        'The files from $name did not arrive',
        'Open Way2Go to see what went wrong.',
      );
    case IncomingStatus.finished:
      message = (
        'Received $saved of $total',
        'The rest from $name did not arrive. Open Way2Go to see why.',
      );
    case IncomingStatus.cancelled when t.cancelledByPeer && accepted:
      message = (
        'The transfer from $name stopped early',
        '$saved of $total arrived.',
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
Notice? describeSent(OutgoingTransfer t) {
  final name = _titleName(t.device.name);
  final (String title, String text) message;
  switch (t.status) {
    case SendStatus.done:
      message = ('Sent ${fileCount(t.files.length)}', 'To $name');
    case SendStatus.failed when t.failure == SendFailure.pinRequired:
      message = ('$name asks for a PIN', 'Open Way2Go to enter it.');
    case SendStatus.failed when t.failure == SendFailure.declined:
      message = ('$name did not accept the files', 'Open Way2Go to try again.');
    case SendStatus.failed:
      message = (
        'The files were not sent to $name',
        'Open Way2Go to see what went wrong.',
      );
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

  /// The notices that `incoming` and `queue` call for since the last call.
  List<Notice> next(IncomingTransfer? incoming, List<OutgoingTransfer> queue) {
    final notices = <Notice>[];
    final offer = describeOffer(incoming);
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
          t,
          accepted: _accepted.contains(t.session),
        );
        if (notice != null) notices.add(notice);
      }
    }
    for (final t in queue) {
      final code = describeCode(t);
      if (code != null && _codes.add(t.run)) notices.add(code);
      if (t.isOver && _sent.add(t.run)) {
        final notice = describeSent(t);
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
String noticeName(String name, {int max = 40}) {
  // Line breaks and tabs become spaces first; then anything invisible goes.
  final cleaned = name.replaceAll(_spaces, ' ').replaceAll(_hidden, '').trim();
  if (cleaned.isEmpty) return 'A nearby device';
  final chars = cleaned.runes.toList();
  if (chars.length <= max) return cleaned;
  return '${String.fromCharCodes(chars.take(max - 1)).trimRight()}\u2026';
}

/// A name for a title. Shorter, because Windows cuts titles off after 63 characters.
String _titleName(String name) => noticeName(name, max: 28);
