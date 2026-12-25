import 'package:flutter_test/flutter_test.dart';
import 'package:way2go/src/format.dart';
import 'package:way2go/src/state/progress.dart';

import 'helpers.dart';

void main() {
  test('groupFingerprint handles short input', () {
    expect(groupFingerprint('abcdef'), 'ABCD EF');
  });

  test('codes and short fingerprints are grouped', () {
    expect(groupCode('ABCD1234WXYZ'), 'ABCD 1234 WXYZ');
    expect(shortFingerprint('0123456789abcdef'), '0123 4567');
  });

  test('bytes are formatted in binary units', () {
    expect(formatBytes(en, 0), '0 B');
    expect(formatBytes(en, 1023), '1023 B');
    expect(formatBytes(en, 1536), '2 KB');
    expect(formatBytes(en, 5 * 1024 * 1024 + 300 * 1024), '5.3 MB');
    expect(formatBytes(en, 150 * 1024 * 1024), '150 MB');
    expect(formatBytes(en, 3 * 1024 * 1024 * 1024), '3.0 GB');
  });

  test('durations read naturally', () {
    expect(formatDuration(en, const Duration(milliseconds: 200)), '1 s');
    expect(formatDuration(en, const Duration(seconds: 42)), '42 s');
    expect(
      formatDuration(en, const Duration(minutes: 3, seconds: 20)),
      '3 min',
    );
    expect(
      formatDuration(en, const Duration(hours: 1, minutes: 20)),
      '1 h 20 min',
    );
    expect(formatDuration(en, const Duration(hours: 2)), '2 h');
  });

  test('rate meter measures over its window', () {
    var now = DateTime(2026);
    final meter = RateMeter(clock: () => now);
    expect(meter.bytesPerSecond, isNull);
    meter.record(0);
    now = now.add(const Duration(seconds: 1));
    meter.record(1000);
    expect(meter.bytesPerSecond, 1000);
    expect(meter.timeLeft(3000), const Duration(seconds: 2));
    // Old samples drop out of the window.
    now = now.add(const Duration(seconds: 5));
    meter.record(11000);
    now = now.add(const Duration(seconds: 1));
    meter.record(13000);
    expect(meter.bytesPerSecond, 2000);
  });

  test('a long file name keeps its end', () {
    expect(shortFileName('photo.jpg'), 'photo.jpg');
    expect(shortFileName('a' * 72), 'a' * 72);
    final hidden = shortFileName('invoice.pdf${' ' * 200}.exe');
    expect(hidden, startsWith('invoice.pdf'));
    expect(hidden, endsWith('.exe'));
    expect(hidden.length, 72);
    // Counts what a reader sees as one character, and never cuts one in half.
    final families = shortFileName('👨\u200D👩\u200D👧' * 80);
    expect(
      families,
      '${'👨\u200D👩\u200D👧' * 45}…${'👨\u200D👩\u200D👧' * 26}',
    );
  });

  test('names from other devices show no invisible characters', () {
    expect(visibleName('a\u200Eb\u200Fc\u061Cd\u200Be\uFEFF.exe'), 'abcde.exe');
    // Persian needs this one.
    expect(visibleName('می\u200Cخواهم.txt'), 'می\u200Cخواهم.txt');
  });
}
