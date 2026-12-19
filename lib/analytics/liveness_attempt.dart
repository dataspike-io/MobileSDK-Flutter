import 'package:dataspikemobilesdk/analytics/analytics.dart';

/// Counters of one selfie attempt, reported as `liveness_attempt_finished`.
class LivenessAttempt {
  final Stopwatch _clock = Stopwatch();
  final Map<String, int> _hints = {};
  int _rejectedFrames = 0;
  bool _running = false;

  /// Does nothing while an attempt is already running.
  void start() {
    if (_running) return;
    _running = true;
    _hints.clear();
    _rejectedFrames = 0;
    _clock
      ..reset()
      ..start();
  }

  void hint(String group) {
    if (_running) _hints[group] = (_hints[group] ?? 0) + 1;
  }

  void rejectedFrame() {
    if (_running) _rejectedFrames++;
  }

  /// [result]: `success`, `rejected`, `interrupted`, `capture_timeout`,
  /// `network_error`, `abandoned` or `error`.
  void finish(String result, {String? errorCode}) {
    if (!_running) return;
    _running = false;
    Analytics.instance.track(
      AnalyticsEventName.livenessAttemptFinished,
      errorCode: errorCode,
      step: AnalyticsStep.liveness,
      payload: {
        'result': result,
        'duration_ms': _clock.elapsedMilliseconds,
        'timeout': result == 'capture_timeout',
        'hints': Map.of(_hints),
        'rejected_frames': _rejectedFrames,
      },
    );
  }

  void reset() => _running = false;
}
