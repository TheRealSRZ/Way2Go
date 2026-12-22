import 'package:flutter/rendering.dart' show PlatformViewHitTestBehavior;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

/// Longest text accepted from a QR code. Way2Go's own links are far shorter.
const maxScannedLength = 512;

/// The camera, looking for Way2Go pairing codes (Android only, see `QrScanner.kt`).
///
/// Asks for the camera permission when it first appears. When there is nothing to see, it says
/// why and offers the next step. The camera closes when this leaves the screen or the app does.
class QrScanner extends StatefulWidget {
  const QrScanner({required this.onCode, super.key});

  /// Called with each `way2go://` link in view, many times a second for the same code.
  ///
  /// Anyone can print a QR code: the text is untrusted.
  final ValueChanged<String> onCode;

  @override
  State<QrScanner> createState() => _QrScannerState();
}

/// Why the camera is not showing, what to tell the user, and the button that helps.
enum _Problem {
  denied(
    'Way2Go needs the camera to scan a code. You can also paste the link below.',
    'Allow camera',
  ),
  blocked(
    'Way2Go may not use the camera. Allow it under Permissions in the phone\'s '
        'settings, or paste the link below.',
    'Open settings',
  ),
  missing('This device has no camera. Paste the link below instead.', null),
  unavailable(
    'The camera did not start. Another app may be using it. Close that app and '
        'try again, or paste the link below.',
    'Try again',
  );

  const _Problem(this.message, this.action);

  final String message;
  final String? action;
}

class _QrScannerState extends State<QrScanner> {
  static const _viewType = 'fyi.way2go.app/qr_scanner';

  MethodChannel? _channel;
  _Problem? _problem;

  @override
  void dispose() {
    _channel?.setMethodCallHandler(null);
    super.dispose();
  }

  void _onViewCreated(int id) {
    _channel?.setMethodCallHandler(null);
    if (!mounted) return;
    _channel = MethodChannel('$_viewType/$id')..setMethodCallHandler(_onCall);
    _invoke('start');
  }

  Future<void> _onCall(MethodCall call) async {
    if (!mounted) return;
    final value = call.arguments;
    if (call.method == 'state') {
      // Anything that is not a problem means the camera is running.
      final problem = _Problem.values.asNameMap()[value];
      if (problem != _problem) setState(() => _problem = problem);
    } else if (call.method == 'code' &&
        value is String &&
        value.length <= maxScannedLength &&
        value.startsWith('way2go://')) {
      widget.onCode(value);
    }
  }

  Future<void> _invoke(String method) async {
    try {
      await _channel?.invokeMethod<void>(method);
    } on Exception {
      if (mounted) setState(() => _problem = _Problem.unavailable);
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final problem = _problem;
    return ColoredBox(
      color: colors.surfaceContainerHighest,
      child: Stack(
        fit: StackFit.expand,
        children: [
          // Tickers stop while another screen covers this one. Close the camera then too.
          if (TickerMode.valuesOf(context).enabled)
            Semantics(
              label: 'Camera view for scanning a QR code',
              child: AndroidView(
                viewType: _viewType,
                hitTestBehavior: PlatformViewHitTestBehavior.transparent,
                onPlatformViewCreated: _onViewCreated,
              ),
            ),
          if (problem != null)
            ColoredBox(
              color: colors.surfaceContainerHighest,
              child: Center(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.all(24),
                  child: Column(
                    children: [
                      Semantics(
                        liveRegion: true,
                        child: Text(
                          problem.message,
                          textAlign: TextAlign.center,
                        ),
                      ),
                      if (problem.action case final action?) ...[
                        const SizedBox(height: 16),
                        FilledButton.tonal(
                          onPressed: () => _invoke(
                            problem == _Problem.blocked
                                ? 'openSettings'
                                : 'start',
                          ),
                          child: Text(action),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
