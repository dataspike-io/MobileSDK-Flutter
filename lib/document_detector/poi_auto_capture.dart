// Automatic multi-frame capture (ML-402): there is no shutter button, the
// camera stream is analysed all the time. A capture attempt starts with the
// first frame that shows a document, collects frames like a
// [PoiCaptureSession] and ends with the frames to send or with nothing.

import 'poi_capture_session.dart';
import 'veracity_result.dart';

/// What happened when a frame was fed to [PoiAutoCapture].
class PoiAutoUpdate {
  /// Status of the frame that was just added.
  final VeracityStatus status;

  /// Ok frames of the running attempt (0 while no attempt is running).
  final int accepted;
  final int target;

  /// The attempt is over and these frames are to be sent.
  final PoiCaptureOutcome? outcome;

  /// The attempt is over and no frame is good enough to send; [failStatus]
  /// is the most frequent rejection.
  final bool discarded;
  final VeracityStatus? failStatus;

  const PoiAutoUpdate({
    required this.status,
    required this.accepted,
    required this.target,
    this.outcome,
    this.discarded = false,
    this.failStatus,
  });

  bool get isFinished => outcome != null || discarded;
}

class PoiAutoCapture {
  final PoiCaptureConfig config;

  PoiAutoCapture({this.config = const PoiCaptureConfig()});

  PoiCaptureSession? _session;
  int _startMs = 0;

  /// True while an attempt is running (a document was seen).
  bool get isCapturing => _session != null;

  /// Adds a frame evaluated at [nowMs] (any monotonic clock, in ms).
  PoiAutoUpdate add(PoiEvaluatedFrame frame, {required int nowMs}) {
    var session = _session;
    if (session == null) {
      if (frame.status == VeracityStatus.documentNotFound) {
        // nothing to capture yet: keep looking, no limits apply
        return PoiAutoUpdate(
          status: frame.status,
          accepted: 0,
          target: config.targetFrames,
        );
      }
      session = _session = PoiCaptureSession(config: config);
      _startMs = nowMs;
    }

    final elapsed = nowMs - _startMs;
    session.add(frame, timestampMs: elapsed);
    if (!session.isComplete) {
      return PoiAutoUpdate(
        status: frame.status,
        accepted: session.acceptedFrames,
        target: config.targetFrames,
      );
    }

    _session = null;
    final outcome = session.finish(totalCaptureTimeMs: elapsed);
    return PoiAutoUpdate(
      status: frame.status,
      accepted: session.acceptedFrames,
      target: config.targetFrames,
      outcome: outcome.hasFrames ? outcome : null,
      discarded: !outcome.hasFrames,
      failStatus: outcome.hasFrames ? null : outcome.mainFailStatus,
    );
  }

  /// Drops the running attempt, e.g. when the camera was paused.
  void reset() => _session = null;
}
