import 'dart:async';

/// Speed and time left for a transfer, from a sliding window of byte counts.
class RateMeter {
  RateMeter({
    DateTime Function()? clock,
    this.window = const Duration(seconds: 3),
  }) : _clock = clock ?? DateTime.now;

  final DateTime Function() _clock;

  /// How far back the speed looks.
  final Duration window;

  final List<(DateTime, int)> _samples = [];

  /// Records that `bytes` have been moved in total so far.
  void record(int bytes) {
    final now = _clock();
    _samples.add((now, bytes));
    final cutoff = now.subtract(window);
    while (_samples.length > 2 && _samples[1].$1.isBefore(cutoff)) {
      _samples.removeAt(0);
    }
  }

  /// Bytes per second over the window, or null until there is enough data.
  double? get bytesPerSecond {
    if (_samples.length < 2) {
      return null;
    }
    final (t0, b0) = _samples.first;
    final (t1, b1) = _samples.last;
    final seconds = t1.difference(t0).inMicroseconds / 1e6;
    if (seconds < 0.2) {
      return null;
    }
    return (b1 - b0) / seconds;
  }

  double? _steady;
  DateTime? _steadyAt;

  /// [bytesPerSecond] for showing on screen: it changes at most once a second, so that the number
  /// can be read while the transfer runs.
  double? get steadySpeed {
    final now = _clock();
    final at = _steadyAt;
    if (_steady == null ||
        at == null ||
        now.difference(at) >= const Duration(seconds: 1)) {
      _steady = bytesPerSecond;
      _steadyAt = now;
    }
    return _steady;
  }

  /// Time left to reach `total` bytes at [steadySpeed].
  Duration? timeLeft(int total) {
    final speed = steadySpeed;
    if (speed == null || speed <= 0 || _samples.isEmpty) {
      return null;
    }
    final remaining = total - _samples.last.$2;
    if (remaining <= 0) {
      return Duration.zero;
    }
    return Duration(milliseconds: (remaining / speed * 1000).round());
  }
}

/// Hands on events that come in quick succession in batches, at most one per [interval].
///
/// A fast transfer, or one of thousands of small files, reports progress hundreds of times a
/// second. Working out and drawing a new state for each of them would keep the app too busy to
/// scroll smoothly. The first event is passed on at once, so nothing feels late.
class EventBatcher<E> {
  EventBatcher(
    this._apply, {
    this.interval = const Duration(milliseconds: 100),
  });

  final void Function(List<E> events) _apply;

  /// Shortest time between two batches.
  final Duration interval;

  List<E> _waiting = [];
  Timer? _timer;

  /// Passes `event` on now, or with the next batch.
  void add(E event) {
    _waiting.add(event);
    if (_timer == null) _next();
  }

  /// Passes on what is waiting now. Call it before anything that depends on being up to date.
  void flush() {
    if (_waiting.isEmpty) return;
    final events = _waiting;
    _waiting = [];
    _apply(events);
  }

  void _next() {
    _timer = null;
    if (_waiting.isEmpty) return;
    _timer = Timer(interval, _next);
    flush();
  }

  /// Drops what is waiting.
  void dispose() {
    _timer?.cancel();
    _timer = null;
    _waiting = [];
  }
}
