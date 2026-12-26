import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../l10n.dart';

/// Whether Android lets Way2Go talk to other devices on the Wi-Fi or hotspot.
///
/// From Android 17 on that takes the user's permission. Without it nothing works: Android drops
/// what Way2Go sends to other devices and what they send to it, without telling either side.
enum LocalNetworkAccess {
  /// Not checked yet. Treated as allowed, so that nothing flashes up at the start.
  unknown,

  /// Before Android 17, and on Windows: there is no such permission.
  notNeeded,
  granted,

  /// Missing, and Android will show its question.
  missing,

  /// Missing, and Android no longer asks: only its settings help.
  refused;

  /// Whether Android keeps Way2Go off the network right now.
  bool get isBlocked => this == missing || this == refused;
}

/// What came of Android's question.
enum LocalNetworkAnswer {
  granted,

  /// Not allowed, but Way2Go may ask again.
  denied,

  /// Not allowed, and Android will not ask again.
  refused,

  /// Android did not show its question, because the user turned it down for good before.
  notAsked,
}

/// Calls into `LocalNetworkAccess.kt`. Tests replace it with a fake.
class LocalNetworkHost {
  const LocalNetworkHost();

  static const _channel = MethodChannel('fyi.way2go.app/local_network');

  Future<LocalNetworkAccess> check() async => switch (await _call('state')) {
    'granted' => LocalNetworkAccess.granted,
    'missing' => LocalNetworkAccess.missing,
    _ => LocalNetworkAccess.notNeeded,
  };

  /// Shows Android's question and waits for the answer.
  Future<LocalNetworkAnswer> request() async =>
      switch (await _call('request')) {
        'granted' => LocalNetworkAnswer.granted,
        'refused' => LocalNetworkAnswer.refused,
        'notAsked' => LocalNetworkAnswer.notAsked,
        _ => LocalNetworkAnswer.denied,
      };

  /// Opens Android's page about Way2Go, which has its permissions.
  Future<void> openSettings() => _call('openSettings');

  Future<Object?> _call(String method) async {
    try {
      return await _channel.invokeMethod<Object>(method);
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    }
  }
}

/// The Android side, or null where there is no such permission (Windows, tests).
final localNetworkHostProvider = Provider<LocalNetworkHost?>(
  (ref) => Platform.isAndroid ? const LocalNetworkHost() : null,
);

/// Keeps track of the permission: checked at the start and whenever Way2Go comes back to the
/// front, for example from the settings.
class LocalNetworkNotifier extends Notifier<LocalNetworkAccess> {
  Future<bool>? _asking;

  @override
  LocalNetworkAccess build() {
    if (ref.watch(localNetworkHostProvider) == null) {
      return LocalNetworkAccess.notNeeded;
    }
    final lifecycle = AppLifecycleListener(onResume: _check);
    ref.onDispose(lifecycle.dispose);
    // Not before `build` has returned: there is no state to change until then.
    scheduleMicrotask(_check);
    return LocalNetworkAccess.unknown;
  }

  Future<void> _check() async {
    if (!ref.mounted) return;
    final now = await ref.read(localNetworkHostProvider)?.check();
    if (!ref.mounted || now == null) return;
    // The check cannot tell whether Android would still ask; an earlier answer can.
    if (now == LocalNetworkAccess.missing &&
        state == LocalNetworkAccess.refused) {
      return;
    }
    state = now;
  }

  /// Shows Android's question if the permission is missing and Android still asks. Returns whether
  /// Way2Go may use the network now.
  ///
  /// Call it when the user can tell why: they have just read the guide, or asked for something
  /// that needs the network.
  Future<bool> ask() => _asking ??= _ask(orSettings: false).whenComplete(() {
    _asking = null;
  });

  /// What the button on the home screen does: ask, or open Android's settings where only they
  /// help.
  Future<void> allow() async {
    if (_asking != null) return;
    await (_asking = _ask(orSettings: true).whenComplete(() {
      _asking = null;
    }));
  }

  Future<bool> _ask({required bool orSettings}) async {
    final host = ref.read(localNetworkHostProvider);
    if (host == null) return true;
    // Asked before the first check is in, or after a change in the settings.
    await _check();
    if (!state.isBlocked) return true;
    if (state == LocalNetworkAccess.refused) {
      if (orSettings) await host.openSettings();
      return false;
    }
    final answer = await host.request();
    if (!ref.mounted) return false;
    state = switch (answer) {
      LocalNetworkAnswer.granted => LocalNetworkAccess.granted,
      LocalNetworkAnswer.denied => LocalNetworkAccess.missing,
      LocalNetworkAnswer.refused ||
      LocalNetworkAnswer.notAsked => LocalNetworkAccess.refused,
    };
    // Someone who has just said no is not sent to the settings on top of it.
    if (orSettings && answer == LocalNetworkAnswer.notAsked) {
      await host.openSettings();
    }
    return answer == LocalNetworkAnswer.granted;
  }
}

final localNetworkProvider =
    NotifierProvider<LocalNetworkNotifier, LocalNetworkAccess>(
      LocalNetworkNotifier.new,
    );

/// Thrown instead of waiting for an answer that cannot come while Android blocks the network.
class LocalNetworkBlocked implements Exception {
  const LocalNetworkBlocked();

  @override
  String toString() => 'Android blocks the local network for Way2Go';
}

/// Says that Way2Go cannot reach anyone without the permission, with a button that helps. It stays
/// until that is solved, because until then the app is of no use.
class LocalNetworkCard extends ConsumerWidget {
  const LocalNetworkCard({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final access = ref.watch(localNetworkProvider);
    if (!access.isBlocked) return const SizedBox.shrink();
    final theme = Theme.of(context);
    final l10n = context.l10n;
    final refused = access == LocalNetworkAccess.refused;
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Card.outlined(
        key: const Key('local-network-blocked'),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(Icons.wifi_lock, color: theme.colorScheme.primary),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      l10n.localNetworkBlocked,
                      style: theme.textTheme.titleSmall,
                    ),
                    const SizedBox(height: 4),
                    Text(
                      refused
                          ? l10n.localNetworkSettingsHelp
                          : l10n.localNetworkAskHelp,
                      style: theme.textTheme.bodyMedium,
                    ),
                    const SizedBox(height: 12),
                    FilledButton.tonal(
                      onPressed: ref.read(localNetworkProvider.notifier).allow,
                      child: Text(
                        refused ? l10n.openSettings : l10n.allowLocalNetwork,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
