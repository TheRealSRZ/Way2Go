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

  /// Time left to reach `total` bytes at the current speed.
  Duration? timeLeft(int total) {
    final speed = bytesPerSecond;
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
