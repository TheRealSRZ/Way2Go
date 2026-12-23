import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// What to do with the window when the user closes it.
enum CloseAnswer {
  /// Hide it and keep running in the notification area.
  hide,

  /// End Way2Go.
  quit,

  /// Leave it open, for example because Way2Go is asking the user first.
  stay,
}

/// The texts of the icon in the notification area and its menu.
class TrayLabels {
  const TrayLabels({
    required this.tooltip,
    required this.open,
    required this.quit,
  });

  final String tooltip;
  final String open;
  final String quit;
}

/// The window and the notification area of a desktop system.
abstract interface class DesktopShell {
  /// Shows the icon in the notification area and starts asking `onClose` before the window
  /// closes, and `onQuit` when the user picks Quit from the icon's menu. Until this is called,
  /// closing the window ends the app.
  ///
  /// `onClose` must answer at once: closing again while there is no answer ends the app, so that
  /// one that stopped working can still be closed.
  Future<void> start({
    required TrayLabels labels,
    required CloseAnswer Function() onClose,
    required void Function() onQuit,
  });

  /// Changes the texts of the icon and its menu, for example for another language. Only after
  /// [start].
  Future<void> setLabels(TrayLabels labels);

  /// Removes the icon and stops asking.
  Future<void> stop();

  /// Shows the window, restores it if it is minimised, and brings it to the front.
  Future<void> show();

  /// Hides the window. Way2Go keeps running.
  Future<void> hide();

  /// Ends the app.
  Future<void> quit();

  /// Shows a notification, but while the window is in front only if [evenInFront]. Clicking it
  /// opens the window. Returns whether it was shown.
  Future<bool> notify({
    required String title,
    required String text,
    bool evenInFront = false,
  });

  /// Shows a notification with a progress bar at [percent] (0 to 100). It pops up the first time;
  /// after that, calls only change what it says, until [endProgress].
  Future<void> showProgress({
    required String title,
    required String text,
    required int percent,
  });

  /// Removes the notification of [showProgress].
  Future<void> endProgress();
}

/// The desktop of this platform, or null where there is none. Tests override it.
final desktopShellProvider = Provider<DesktopShell?>(
  (ref) => Platform.isWindows ? WindowsShell() : null,
);

/// The Windows side (see `flutter_window.cpp` and `tray_icon.cpp`).
class WindowsShell implements DesktopShell {
  static const _channel = MethodChannel('fyi.way2go.app/desktop');

  @override
  Future<void> start({
    required TrayLabels labels,
    required CloseAnswer Function() onClose,
    required void Function() onQuit,
  }) async {
    _channel.setMethodCallHandler((call) async {
      switch (call.method) {
        case 'closing':
          return onClose().name;
        case 'quitting':
          onQuit();
          return CloseAnswer.stay.name;
      }
      throw MissingPluginException();
    });
    await setLabels(labels);
  }

  /// The native side takes "start" any number of times, and shows the texts of the last one.
  @override
  Future<void> setLabels(TrayLabels labels) => _call('start', {
    'tooltip': labels.tooltip,
    'open': labels.open,
    'quit': labels.quit,
  });

  @override
  Future<void> stop() async {
    _channel.setMethodCallHandler(null);
    await _call<void>('stop');
  }

  @override
  Future<void> show() => _call('show');

  @override
  Future<void> hide() => _call('hide');

  @override
  Future<void> quit() => _call('quit');

  @override
  Future<bool> notify({
    required String title,
    required String text,
    bool evenInFront = false,
  }) async =>
      await _call<bool>('notify', {
        'title': title,
        'text': text,
        'evenInFront': evenInFront,
      }) ??
      false;

  @override
  Future<void> showProgress({
    required String title,
    required String text,
    required int percent,
  }) =>
      _call('showProgress', {'title': title, 'text': text, 'percent': percent});

  @override
  Future<void> endProgress() => _call('endProgress');

  Future<T?> _call<T>(String method, [Map<String, Object>? arguments]) async {
    try {
      return await _channel.invokeMethod<T>(method, arguments);
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    }
  }
}
