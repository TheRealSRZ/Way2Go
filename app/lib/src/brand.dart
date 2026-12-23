import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:material_ui/material_ui.dart';

/// The Way2Go palette: deep teal and mint, with a neutral and an ink.
///
/// Masters and the full brand sheet live in `docs/brand/`.
abstract final class BrandColors {
  /// Primary: the app icon's tile.
  static const teal = Color(0xFF0B4F4A);

  /// Accent: the W stroke, and the primary colour on dark grounds.
  static const mint = Color(0xFF7CF2C9);

  /// Light background.
  static const neutral = Color(0xFFF3F7F5);

  /// Text on light grounds, and the dark background.
  static const ink = Color(0xFF0A1F1E);

  /// Secondary text on light grounds.
  static const muted = Color(0xFF3C5553);

  /// Soft mint for containers on light grounds.
  static const softMint = Color(0xFFB5E8D8);

  /// The "2" of the wordmark on light grounds, where mint is too pale to read.
  static const green = Color(0xFF12A383);
}

/// The app's theme. Material 3 throughout; only the colours are Way2Go's.
ThemeData way2goTheme(Brightness brightness) {
  final base = ColorScheme.fromSeed(
    seedColor: BrandColors.teal,
    brightness: brightness,
  );
  final scheme = brightness == Brightness.light
      ? base.copyWith(
          primary: BrandColors.teal,
          onPrimary: Colors.white,
          primaryContainer: BrandColors.softMint,
          onPrimaryContainer: BrandColors.ink,
          secondary: BrandColors.green,
          onSecondary: Colors.white,
          secondaryContainer: BrandColors.mint,
          onSecondaryContainer: BrandColors.ink,
          surface: BrandColors.neutral,
          onSurface: BrandColors.ink,
          onSurfaceVariant: BrandColors.muted,
        )
      : base.copyWith(
          primary: BrandColors.mint,
          onPrimary: BrandColors.ink,
          primaryContainer: BrandColors.teal,
          onPrimaryContainer: const Color(0xFFD7FBEE),
          secondary: BrandColors.mint,
          onSecondary: BrandColors.ink,
          secondaryContainer: BrandColors.teal,
          onSecondaryContainer: BrandColors.mint,
        );
  return ThemeData(
    colorScheme: scheme,
    fontFamilyFallback: _chineseFonts,
    progressIndicatorTheme: ProgressIndicatorThemeData(
      // Quiet, so that the part that is done stands out. Mint would look like the finished part.
      linearTrackColor: scheme.surfaceContainerHighest,
      linearMinHeight: 6,
      borderRadius: BorderRadius.circular(3),
    ),
  );
}

/// Windows has no single font for every script. Without a name to go by, Chinese text can come out
/// in a mix of fonts and weights. Every Windows 10 and 11 has this one.
List<String>? get _chineseFonts =>
    defaultTargetPlatform == TargetPlatform.windows
    ? const ['Microsoft YaHei UI', 'Microsoft YaHei']
    : null;

/// [style] in letters of one width, for codes that people compare by eye.
TextStyle? codeStyle(TextStyle? style) => style?.copyWith(
  fontFamily: 'monospace',
  // Windows knows no font called monospace.
  fontFamilyFallback: const ['Consolas'],
);

/// The app icon: a teal tile on light grounds, a mint tile on dark ones.
class Way2GoLogo extends StatelessWidget {
  const Way2GoLogo({this.size = 28, super.key});

  final double size;

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    return Image.asset(
      dark ? 'assets/brand/logo_on_dark.png' : 'assets/brand/logo.png',
      width: size,
      height: size,
      // The wordmark beside it already says Way2Go.
      excludeFromSemantics: true,
      filterQuality: FilterQuality.medium,
    );
  }
}

/// "Way2Go" in Montserrat Bold, with the 2 in the accent colour.
class Way2GoWordmark extends StatelessWidget {
  const Way2GoWordmark({this.fontSize = 22, super.key});

  final double fontSize;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final dark = theme.brightness == Brightness.dark;
    final style = TextStyle(
      fontFamily: 'Montserrat',
      fontWeight: FontWeight.w700,
      fontSize: fontSize,
      letterSpacing: -0.4,
      color: theme.colorScheme.onSurface,
    );
    return Text.rich(
      TextSpan(
        style: style,
        children: [
          const TextSpan(text: 'Way'),
          TextSpan(
            text: '2',
            style: TextStyle(
              color: dark ? BrandColors.mint : BrandColors.green,
            ),
          ),
          const TextSpan(text: 'Go'),
        ],
      ),
      semanticsLabel: 'Way2Go',
    );
  }
}

/// The logo and wordmark side by side, for the home screen's app bar.
class Way2GoTitle extends StatelessWidget {
  const Way2GoTitle({super.key});

  @override
  Widget build(BuildContext context) => const Row(
    mainAxisSize: MainAxisSize.min,
    children: [Way2GoLogo(), SizedBox(width: 10), Way2GoWordmark()],
  );
}
