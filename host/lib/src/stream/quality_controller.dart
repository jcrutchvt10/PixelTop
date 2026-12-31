/// Adaptive per-window push-cadence controller (texture windows).
///
/// The pacer throttles how often finished frames are pushed to the Flutter
/// texture. When decode is expensive or frames back up we shed fps toward a
/// floor instead of dropping whole packets (RESET_VIDEO) — the packet path
/// stays intact, only the push cadence adapts. Pure function over StreamStats
/// samples so it is unit-testable without a device.
library;

class QualityController {
  static const double kSlowDecodeMs = 12.0;
  static const int kFloorFps = 24;
  static const int kCeilFps = 240;

  double _emaMs = 0;
  int _sampleCount = 0;
  int _currentFps;
  int _shedStreak = 0;

  QualityController({int initialFps = 60}) : _currentFps = initialFps.clamp(kFloorFps, kCeilFps);

  int get currentFps => _currentFps;
  double get emaDecodeMs => _emaMs;

  /// Feed one packet's decode time. Returns the (possibly updated) target fps,
  /// or null when no change was warranted this sample.
  int? sample(int decodeMicros, {int framesShedThisTick = 0}) {
    final ms = decodeMicros / 1000.0;
    _emaMs = _sampleCount == 0 ? ms : (_emaMs * 0.9 + ms * 0.1);
    _sampleCount++;
    if (framesShedThisTick > 0) {
      _shedStreak++;
    } else {
      _shedStreak = 0;
    }

    var next = _currentFps;
    if (_emaMs > kSlowDecodeMs || _shedStreak >= 3) {
      // Step down toward the floor but never below it.
      next = (_currentFps * 0.8).round();
      if (next < kFloorFps) next = kFloorFps;
      if (next == _currentFps) next = kFloorFps;
    } else if (_emaMs < 6.0 && _shedStreak == 0 && _sampleCount > 12) {
      // Recover slowly toward the encoder cap; the pace is capped by the
      // caller via setTargetFps, so only nudge up here.
      next = _currentFps + 5;
      if (next > kCeilFps) next = kCeilFps;
    }
    if (next == _currentFps) return null;
    _currentFps = next;
    return next;
  }

  void reset({int? fps}) {
    _emaMs = 0;
    _sampleCount = 0;
    _shedStreak = 0;
    if (fps != null) _currentFps = fps.clamp(kFloorFps, kCeilFps);
  }
}
