import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../rust/api/types.dart';
import 'history.dart' show clockProvider;

/// Text from another device that this user accepted.
class IncomingMessage {
  const IncomingMessage({
    required this.session,
    required this.fingerprint,
    required this.senderName,
    required this.senderKind,
    required this.text,
    required this.time,
  });

  /// The transfer it came with.
  final String session;

  /// The sender's proven fingerprint.
  final String fingerprint;
  final String senderName;
  final DeviceKind senderKind;
  final ReceivedText text;

  /// When it was accepted.
  final DateTime time;
}

/// Received texts, newest first, until the user is done with them.
///
/// Only in memory: they are never saved, and closing Way2Go forgets them. Kept apart from the
/// transfer they came with, so that the next offer, which anyone on the network can make, cannot
/// take a text away before it was read.
class ReceivedTextsNotifier extends Notifier<List<IncomingMessage>> {
  /// The most texts kept; older ones drop off.
  static const _max = 20;

  @override
  List<IncomingMessage> build() => const [];

  void add({
    required String session,
    required String fingerprint,
    required String senderName,
    required DeviceKind senderKind,
    required ReceivedText text,
  }) => state = [
    IncomingMessage(
      session: session,
      fingerprint: fingerprint,
      senderName: senderName,
      senderKind: senderKind,
      text: text,
      time: ref.read(clockProvider)(),
    ),
    ...state.take(_max - 1),
  ];

  /// Forgets one text.
  void remove(String session) => state = [
    for (final t in state)
      if (t.session != session) t,
  ];
}

final receivedTextsProvider =
    NotifierProvider<ReceivedTextsNotifier, List<IncomingMessage>>(
      ReceivedTextsNotifier.new,
    );
