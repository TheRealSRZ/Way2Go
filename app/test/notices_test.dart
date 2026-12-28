import 'package:flutter_test/flutter_test.dart';
import 'package:way2go/src/notices.dart';
import 'package:way2go/src/rust/api/types.dart';
import 'package:way2go/src/state/incoming.dart';
import 'package:way2go/src/state/outgoing.dart';

import 'helpers.dart';

IncomingTransfer incoming(
  IncomingStatus status, {
  String session = 's1',
  String sender = 'Pixel',
  Map<String, String> saved = const {},
  Map<String, String> failed = const {},
  bool byPeer = false,
  bool here = false,
  IncomingTransfer? paused,
}) => IncomingTransfer(
  session: session,
  senderName: sender,
  senderKind: DeviceKind.phone,
  fingerprint: phoneFingerprint,
  verificationCode: 'QWER5678TYUI',
  files: [for (final id in '123'.split('')) file(id, 'secret$id.jpg', 1000)],
  totalSize: 3000,
  status: status,
  saved: saved,
  failed: failed,
  cancelledByPeer: byPeer,
  endedHere: here,
  paused: paused,
);

OutgoingTransfer outgoing(SendStatus status, {int run = 1, SendFailure? why}) =>
    OutgoingTransfer(
      id: 1,
      run: run,
      device: phone(),
      paths: const ['/tmp/secret.jpg'],
      files: [file('1', 'secret.jpg', 4000)],
      status: status,
      failure: why,
    );

(String, String)? received(IncomingTransfer t, {bool accepted = true}) =>
    switch (describeReceived(en, t, accepted: accepted)) {
      null => null,
      final n => (n.title, n.text),
    };

(String, String)? sent(OutgoingTransfer t) => switch (describeSent(en, t)) {
  null => null,
  final n => (n.title, n.text),
};

void main() {
  test('says how a received transfer ended', () {
    const path = r'C:\Downloads\secret.jpg';
    expect(
      received(
        incoming(
          IncomingStatus.finished,
          saved: {'1': path, '2': path, '3': path},
        ),
      ),
      ('Received 3 files', 'From Pixel'),
    );
    expect(
      received(
        incoming(
          IncomingStatus.finished,
          saved: {'1': path, '2': path},
          failed: {'3': 'x'},
        ),
      ),
      (
        'Received 2 of 3 files',
        'The rest from Pixel did not arrive. Open Way2Go to see why.',
      ),
    );
    expect(
      received(
        incoming(
          IncomingStatus.finished,
          failed: {'1': 'x', '2': 'x', '3': 'x'},
        ),
      )!.$1,
      'The files from Pixel did not arrive',
    );
    expect(
      received(
        incoming(IncomingStatus.cancelled, saved: {'1': path}, byPeer: true),
      ),
      ('The transfer from Pixel stopped early', '1 of 3 files arrived.'),
    );
  });

  test(
    'says nothing about what the user ended, or an offer that went away',
    () {
      expect(received(incoming(IncomingStatus.receiving)), isNull);
      expect(received(incoming(IncomingStatus.cancelled, here: true)), isNull);
      expect(
        received(
          incoming(IncomingStatus.cancelled, byPeer: true),
          accepted: false,
        ),
        isNull,
      );
      expect(sent(outgoing(SendStatus.cancelled)), isNull);
      expect(sent(outgoing(SendStatus.sending)), isNull);
    },
  );

  test('says how a send ended', () {
    expect(sent(outgoing(SendStatus.done)), ('Sent 1 file', 'To Pixel'));
    expect(
      sent(outgoing(SendStatus.failed, why: SendFailure.pinRequired))!.$1,
      'Pixel asks for a PIN',
    );
    expect(
      sent(outgoing(SendStatus.failed, why: SendFailure.declined))!.$1,
      'Pixel did not accept the files',
    );
    expect(
      sent(outgoing(SendStatus.failed, why: SendFailure.unreachable))!.$1,
      'The files were not sent to Pixel',
    );
  });

  test('fits what Windows shows, with a cleaned name', () {
    final long = '\u202E${'W' * 200}';
    final notices = [
      describeReceived(
        en,
        incoming(IncomingStatus.finished, sender: long, failed: {'1': 'x'}),
        accepted: true,
      )!,
      describeReceived(
        en,
        incoming(IncomingStatus.cancelled, sender: long, byPeer: true),
        accepted: true,
      )!,
    ];
    final offer = describeOffer(
      en,
      incoming(IncomingStatus.asking, sender: long),
    )!;
    for (final (title, text) in [
      for (final n in notices) (n.title, n.text),
      (offer.title, offer.text),
    ]) {
      expect(title.length, lessThan(64));
      expect(text.length, lessThan(256));
      expect(title, isNot(contains('\u202E')));
      expect(title, isNot(contains('secret')));
      expect(text, isNot(contains('secret')));
    }
  });

  group('NoticeFeed', () {
    List<NoticeKind> kinds(
      NoticeFeed feed,
      IncomingTransfer? incoming, [
      List<OutgoingTransfer> queue = const [],
    ]) => [for (final n in feed.next(en, incoming, queue)) n.kind];

    test('announces an offer and its end once', () {
      final feed = NoticeFeed();
      expect(kinds(feed, incoming(IncomingStatus.verifying)), [
        NoticeKind.offer,
      ]);
      expect(kinds(feed, incoming(IncomingStatus.asking)), isEmpty);
      expect(kinds(feed, incoming(IncomingStatus.receiving)), isEmpty);
      final done = incoming(IncomingStatus.finished, saved: {'1': 'a'});
      expect(kinds(feed, done), [NoticeKind.ended]);
      expect(kinds(feed, done), isEmpty);
      expect(kinds(feed, null), isEmpty);
    });

    test('stays quiet once the user cancelled, whatever still arrives', () {
      final feed = NoticeFeed();
      kinds(feed, incoming(IncomingStatus.receiving));
      expect(
        kinds(feed, incoming(IncomingStatus.cancelled, here: true)),
        isEmpty,
      );
      expect(
        kinds(feed, incoming(IncomingStatus.cancelled, byPeer: true)),
        isEmpty,
      );
      expect(kinds(feed, incoming(IncomingStatus.finished)), isEmpty);
    });

    test('announces a transfer that Way2Go itself had to end', () {
      final feed = NoticeFeed();
      kinds(feed, incoming(IncomingStatus.receiving));
      expect(kinds(feed, incoming(IncomingStatus.cancelled)), [
        NoticeKind.ended,
      ]);
      // Also if nothing was seen of it before.
      final automatic = incoming(
        IncomingStatus.cancelled,
        session: 's2',
      ).copyWith(autoAccepted: true);
      expect(kinds(feed, automatic), [NoticeKind.ended]);
    });

    test('announces a transfer that ended behind another offer', () {
      final feed = NoticeFeed();
      kinds(feed, incoming(IncomingStatus.receiving));
      final behind = incoming(IncomingStatus.receiving);
      expect(
        kinds(
          feed,
          incoming(IncomingStatus.asking, session: 's2', paused: behind),
        ),
        [NoticeKind.offer],
      );
      expect(
        kinds(
          feed,
          incoming(
            IncomingStatus.asking,
            session: 's2',
            paused: incoming(IncomingStatus.cancelled, byPeer: true),
          ),
        ),
        [NoticeKind.ended],
      );
    });

    test('announces the code and the end of each attempt to send', () {
      final feed = NoticeFeed();
      expect(kinds(feed, null, [outgoing(SendStatus.confirming)]), [
        NoticeKind.code,
      ]);
      expect(kinds(feed, null, [outgoing(SendStatus.confirming)]), isEmpty);
      expect(kinds(feed, null, [outgoing(SendStatus.failed)]), [
        NoticeKind.ended,
      ]);
      expect(kinds(feed, null, [outgoing(SendStatus.failed)]), isEmpty);
      expect(kinds(feed, null, [outgoing(SendStatus.done, run: 2)]), [
        NoticeKind.ended,
      ]);
    });
  });
}
