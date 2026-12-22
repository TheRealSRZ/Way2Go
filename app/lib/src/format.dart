/// Text formatting shared by the screens.
library;

import 'package:intl/intl.dart' show NumberFormat;

import '../l10n/app_localizations.dart';

/// Shows the first 32 hex digits in groups of four, for reading aloud.
String groupFingerprint(String hex) {
  final head = hex.length > 32 ? hex.substring(0, 32) : hex;
  final groups = <String>[
    for (var i = 0; i < head.length; i += 4)
      head.substring(i, i + 4 > head.length ? head.length : i + 4),
  ];
  return groups.join(' ').toUpperCase();
}

/// The first 8 hex digits, as `ABCD 1234`, for lists.
String shortFingerprint(String hex) =>
    groupFingerprint(hex.length > 8 ? hex.substring(0, 8) : hex);

/// Splits a 12-character verification code into three groups of four.
String groupCode(String code) {
  final groups = <String>[
    for (var i = 0; i < code.length; i += 4)
      code.substring(i, i + 4 > code.length ? code.length : i + 4),
  ];
  return groups.join(' ');
}

/// The last part of a file or folder path, with either kind of slash.
String baseName(String path) => path
    .split(RegExp(r'[\\/]'))
    .lastWhere((part) => part.isNotEmpty, orElse: () => path);

/// Bytes as B, KB, MB, GB or TB (powers of 1024), with one decimal above KB.
String formatBytes(AppLocalizations l10n, int bytes) {
  const units = ['B', 'KB', 'MB', 'GB', 'TB'];
  if (bytes < 1024) {
    return '$bytes B';
  }
  var value = bytes.toDouble();
  var unit = 0;
  while (value >= 1024 && unit < units.length - 1) {
    value /= 1024;
    unit++;
  }
  // Decimal sign as the language writes it. No grouping: only terabytes could need it.
  final number = NumberFormat.decimalPatternDigits(
    locale: l10n.localeName,
    decimalDigits: unit == 1 || value >= 100 ? 0 : 1,
  )..turnOffGrouping();
  return '${number.format(value)} ${units[unit]}';
}

/// Bytes per second as a speed.
String formatSpeed(AppLocalizations l10n, double bytesPerSecond) =>
    l10n.speed(formatBytes(l10n, bytesPerSecond.round()));

/// A duration as "5 s", "3 min" or "1 h 20 min".
String formatDuration(AppLocalizations l10n, Duration d) {
  final seconds = d.inSeconds;
  if (seconds < 60) {
    return l10n.durationSeconds(seconds < 1 ? 1 : seconds);
  }
  final minutes = (seconds / 60).round();
  if (minutes < 60) {
    return l10n.durationMinutes(minutes);
  }
  final hours = minutes ~/ 60;
  final rest = minutes % 60;
  return rest == 0
      ? l10n.durationHours(hours)
      : l10n.durationHoursMinutes(hours, rest);
}
