import 'dart:async';
import 'dart:math';

import 'package:material_ui/material_ui.dart';

import '../brand.dart';
import '../file_risk.dart';
import '../format.dart';
import '../l10n.dart';
import '../rust/api/types.dart';

/// Icon for a kind of device.
IconData deviceIcon(DeviceKind kind) => switch (kind) {
  DeviceKind.desktop => Icons.computer,
  DeviceKind.phone => Icons.smartphone,
  DeviceKind.tablet => Icons.tablet_android,
};

/// Keeps content at a readable width on wide Windows windows.
class Readable extends StatelessWidget {
  const Readable({required this.child, this.maxWidth = 640, super.key});

  final Widget child;
  final double maxWidth;

  @override
  Widget build(BuildContext context) => Align(
    alignment: Alignment.topCenter,
    child: ConstrainedBox(
      constraints: BoxConstraints(maxWidth: maxWidth),
      child: child,
    ),
  );
}

/// A few choices of which one is picked: side by side, or below each other when the words do not
/// fit. A plain [SegmentedButton] would break a long word in the middle.
class Choices<T> extends StatelessWidget {
  const Choices({
    required this.choices,
    required this.selected,
    required this.onChanged,
    this.compact = false,
    super.key,
  });

  final List<({T value, String label, IconData? icon})> choices;
  final T selected;
  final ValueChanged<T> onChanged;

  /// Leaves out the check mark, so that the choices fit side by side in a narrow column.
  final bool compact;

  /// The padding of one segment.
  static const _padding = 24;

  /// Icon or check mark, and its gap.
  static const _icon = 18 + 8;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final style = Theme.of(context).textTheme.labelLarge;
      final textScaler = MediaQuery.textScalerOf(context);
      // Every segment is as wide as the widest one.
      final widest = choices
          .map(
            (c) => TextPainter.computeWidth(
              text: TextSpan(text: c.label, style: style),
              textDirection: Directionality.of(context),
              textScaler: textScaler,
            ),
          )
          .reduce(max);
      final icons = !compact || choices.any((c) => c.icon != null);
      final segment = widest + _padding + (icons ? _icon : 0);
      final fits = segment * choices.length <= constraints.maxWidth;
      return SegmentedButton<T>(
        direction: fits ? Axis.horizontal : Axis.vertical,
        showSelectedIcon: !compact,
        // The usual fully round ends would cut into the words of a tall stack.
        style: fits
            ? null
            : SegmentedButton.styleFrom(
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(20),
                ),
              ),
        segments: [
          for (final c in choices)
            ButtonSegment(
              value: c.value,
              label: Text(c.label),
              icon: c.icon == null ? null : Icon(c.icon),
            ),
        ],
        selected: {selected},
        onSelectionChanged: (picked) => onChanged(picked.single),
      );
    },
  );
}

/// The verification code, large, with what to do with it.
class VerificationCodeCard extends StatelessWidget {
  const VerificationCodeCard({
    required this.code,
    required this.otherName,
    super.key,
  });

  final String code;
  final String otherName;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card.outlined(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          children: [
            Text(
              context.l10n.verificationCode,
              style: theme.textTheme.labelLarge,
            ),
            const SizedBox(height: 8),
            SelectableText(
              groupCode(code),
              key: const Key('verification-code'),
              textAlign: TextAlign.center,
              style: codeStyle(theme.textTheme.headlineMedium)
                  ?.copyWith(letterSpacing: 2),
            ),
            const SizedBox(height: 8),
            Text(
              context.l10n.verificationCodeHelp(otherName),
              textAlign: TextAlign.center,
              style: theme.textTheme.bodySmall,
            ),
          ],
        ),
      ),
    );
  }
}

/// A progress bar that glides from one value to the next instead of jumping. A null [value] shows a
/// moving bar.
class SmoothProgress extends StatelessWidget {
  const SmoothProgress({required this.value, super.key});

  final double? value;

  /// A little longer than the time between two updates (see `EventBatcher`), so the bar never stops
  /// in between.
  static const _glide = Duration(milliseconds: 200);

  @override
  Widget build(BuildContext context) {
    final value = this.value?.clamp(0.0, 1.0);
    // Draws only the bar again on each frame, not the page around it.
    return RepaintBoundary(
      child: value == null || MediaQuery.disableAnimationsOf(context)
          ? LinearProgressIndicator(value: value)
          : TweenAnimationBuilder<double>(
              tween: Tween(end: value),
              duration: _glide,
              builder: (_, shown, _) => LinearProgressIndicator(value: shown),
            ),
    );
  }
}

/// One file with its own progress bar.
class FileProgressTile extends StatelessWidget {
  const FileProgressTile({
    required this.file,
    required this.bytes,
    this.done = false,
    this.note,
    this.error,
    this.markRisk = false,
    super.key,
  });

  final TransferFile file;
  final int bytes;
  final bool done;

  /// Something to know about a file that is [done].
  final String? note;
  final String? error;

  /// Whether to mark a file that can run code: for files from another device.
  final bool markRisk;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final size = file.size.toInt();
    final Widget trailing;
    if (error != null) {
      trailing = Icon(Icons.error_outline, color: theme.colorScheme.error);
    } else if (done) {
      trailing = Icon(Icons.check_circle, color: theme.colorScheme.primary);
    } else {
      trailing = Text(
        formatBytes(context.l10n, size),
        style: theme.textTheme.bodySmall,
      );
    }
    final risk = markRisk ? file.risk : null;
    return ListTile(
      dense: true,
      leading: risk != null
          ? Icon(Icons.warning_amber, color: theme.colorScheme.error)
          : const Icon(Icons.insert_drive_file_outlined),
      // The name has lines of its own and is never cut off at the end: that is where the kind of
      // file is, which matters before accepting it.
      title: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (file.folder case final folder? when folder.isNotEmpty)
            Text(
              visibleName(folder),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodySmall,
            ),
          Text(shortFileName(file.name)),
          if (risk != null)
            Text(
              riskMark(context.l10n, risk),
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.error,
              ),
            ),
        ],
      ),
      subtitle: error != null
          ? Text(
              // The reason comes from the core, in English.
              context.l10n.fileFailed(error!),
              style: TextStyle(color: theme.colorScheme.error),
            )
          : done && note != null
          ? Text(note!)
          : done || bytes == 0
          ? null
          : Padding(
              padding: const EdgeInsets.only(top: 4),
              child: SmoothProgress(value: size == 0 ? 1 : bytes / size),
            ),
      trailing: trailing,
    );
  }
}

/// Overall progress: percentage, bar, bytes, speed and time left.
class OverallProgress extends StatelessWidget {
  const OverallProgress({
    required this.done,
    required this.total,
    this.bytesPerSecond,
    this.timeLeft,
    super.key,
  });

  final int done;
  final int total;
  final double? bytesPerSecond;
  final Duration? timeLeft;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = context.l10n;
    final details = [
      l10n.sizeProgress(formatBytes(l10n, done), formatBytes(l10n, total)),
      if (bytesPerSecond != null) formatSpeed(l10n, bytesPerSecond!),
      if (timeLeft != null) l10n.timeLeft(formatDuration(l10n, timeLeft!)),
    ].join(' · ');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (total > 0) ...[
          Text(
            '${(done * 100 ~/ total).clamp(0, 100)}%',
            style: theme.textTheme.headlineMedium?.copyWith(
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
          const SizedBox(height: 8),
        ],
        SmoothProgress(value: total == 0 ? null : done / total),
        const SizedBox(height: 8),
        Text(
          details,
          // Digits of one width, so that the line does not wobble as they change.
          style: theme.textTheme.bodyMedium?.copyWith(
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
      ],
    );
  }
}

/// A button that does nothing for the first moment: a tap meant for what was on screen just before
/// must not accept an offer, or confirm a code, that the user has not seen. The moment starts again
/// whenever the app comes back to the front, for example when a click on a notification or the tray
/// icon opens the window with the button right under the pointer.
///
/// Give it a key of whatever it is about, so that the next one starts disabled again.
class CarefulButton extends StatefulWidget {
  const CarefulButton({
    required this.onPressed,
    required this.label,
    this.quiet = false,
    this.icon,
    super.key,
  });

  /// Null while it cannot be pressed.
  final VoidCallback? onPressed;
  final String label;

  /// Whether to look no more important than the buttons beside it.
  final bool quiet;

  /// With an icon it is a button within the page rather than the page's main one.
  final IconData? icon;

  @override
  State<CarefulButton> createState() => _CarefulButtonState();
}

class _CarefulButtonState extends State<CarefulButton> {
  static const _delay = Duration(milliseconds: 500);

  late final AppLifecycleListener _lifecycle;
  Timer? _timer;
  bool _ready = false;

  @override
  void initState() {
    super.initState();
    _wait();
    _lifecycle = AppLifecycleListener(onShow: _wait, onResume: _wait);
  }

  void _wait() {
    _timer?.cancel();
    _timer = Timer(_delay, () => setState(() => _ready = true));
    if (_ready) setState(() => _ready = false);
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final onPressed = _ready ? widget.onPressed : null;
    final label = Text(widget.label);
    if (widget.icon case final icon?) {
      return FilledButton.tonalIcon(
        icon: Icon(icon),
        label: label,
        onPressed: onPressed,
      );
    }
    return widget.quiet
        ? OutlinedButton(onPressed: onPressed, child: label)
        : FilledButton(onPressed: onPressed, child: label);
  }
}
