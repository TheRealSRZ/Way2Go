import 'package:flutter/foundation.dart' show setEquals;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'incoming.dart';
import 'providers.dart';
import 'settings.dart';
import 'trusted.dart';

/// How hiding this device goes.
enum HidingStatus {
  /// Others see this device.
  off,

  /// Only those it lets in get an answer.
  hidden,

  /// The core did not take the last change of who that is. It may still let in someone it should
  /// not, or turn away a trusted device.
  unsure,
}

/// Keeps the core informed about who gets an answer while this device is hidden
/// ([AppSettings.hidden]):
/// - the devices the user trusts;
/// - whoever is sending something right now, trusted or not: they know this device already, and
///   each file may need a new connection;
/// - everyone, while this device's QR code is on screen, unless only trusted devices may send
///   ([AppSettings.onlyTrusted]).
///
/// The core hides this device from its very first moment, with the trusted devices as they are at
/// the start, so nothing here has to be saved: if Way2Go ends while the QR code is on screen, the
/// next start lets in the trusted devices only.
///
/// Listens to the notifiers themselves, not to providers made from them: those wait for the next
/// frame, and there is none while the window or the app is not on screen.
class HidingNotifier extends Notifier<HidingStatus> {
  /// How many pages with the QR code are on screen.
  int _codes = 0;

  /// What the core was last told: who gets an answer, or null for everyone.
  Set<String>? _told;

  @override
  HidingStatus build() {
    ref
      ..listen(trustedProvider, (_, _) => _update())
      ..listen(incomingProvider, (_, _) => _update());
    _told = _visibleTo();
    // This is how `main` started the core.
    return ref.read(settingsProvider).hidden
        ? HidingStatus.hidden
        : HidingStatus.off;
  }

  Set<String>? _visibleTo() {
    if (_codes > 0 && !ref.read(settingsProvider).onlyTrusted) return null;
    final incoming = ref.read(incomingProvider);
    return {
      ...ref.read(trustedProvider).keys,
      if (incoming != null && incoming.isPrompt) incoming.fingerprint,
      ?incoming?.running?.fingerprint,
    };
  }

  /// Hides this device. For [SettingsNotifier.setHidden], which also saves it.
  ///
  /// If the core cannot, it may still have hidden this device, but from everyone. Then this shows
  /// the device again and throws. If that does not work either, this device counts as hidden, and
  /// the status is [HidingStatus.unsure].
  void hide() {
    final wanted = _visibleTo();
    try {
      ref
          .read(backendProvider)
          .setHidden(on: true, visibleTo: wanted?.toList());
    } on Object {
      try {
        ref.read(backendProvider).setHidden(on: false);
      } on Object {
        state = HidingStatus.unsure;
        return;
      }
      rethrow;
    }
    _told = wanted;
    state = HidingStatus.hidden;
  }

  /// Shows this device to everyone again. Throws if the core cannot, and then hides it as before.
  void show() {
    try {
      ref.read(backendProvider).setHidden(on: false);
    } on Object {
      state = HidingStatus.hidden;
      _update(again: true);
      rethrow;
    }
    state = HidingStatus.off;
  }

  /// Notes that this device's QR code is on screen. Whoever scans it may connect until
  /// [codeGone], unless only trusted devices may send.
  void codeShown() {
    _codes++;
    _update();
  }

  void codeGone() {
    _codes--;
    _update();
  }

  /// Notes that [AppSettings.onlyTrusted] changed. Told by [SettingsNotifier], which this cannot
  /// listen to because that one uses this.
  void onlyTrustedChanged() => _update();

  /// Tells the core again after it did not take a change.
  void retry() => _update(again: true);

  void _update({bool again = false}) {
    // The page with the code can outlive all this when the app closes.
    if (!ref.mounted || state == HidingStatus.off) return;
    final wanted = _visibleTo();
    if (!again && state == HidingStatus.hidden && setEquals(wanted, _told)) {
      return;
    }
    final backend = ref.read(backendProvider);
    try {
      backend.setHidden(on: true, visibleTo: wanted?.toList());
      _told = wanted;
      state = HidingStatus.hidden;
    } on Object {
      state = HidingStatus.unsure;
      // Better nobody than someone who is no longer trusted.
      try {
        backend.setHidden(on: true, visibleTo: const []);
      } on Object {
        // The app says that this may not have worked.
      }
    }
  }
}

final hidingProvider = NotifierProvider<HidingNotifier, HidingStatus>(
  HidingNotifier.new,
);
