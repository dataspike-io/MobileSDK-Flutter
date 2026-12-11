// Multi-frame POI capture session (ML-402): collects the frames the
// on-device pipeline evaluated, selects the best ones and builds the
// analytics of the poi-batch request.

import 'package:dataspikemobilesdk/data/models/request/poi_batch_request_body.dart';

import 'veracity_result.dart';

/// Capture constants; they are also sent as `capture_config`.
class PoiCaptureConfig {
  /// Frames with the status Ok to collect and send.
  final int targetFrames;

  /// The session stops after this time even when fewer frames were accepted.
  final int maxCaptureTimeMs;

  /// The session stops after this many evaluated frames.
  final int maxFramesEvaluated;

  /// Frames are evaluated one at a time (a few per second), so accepted
  /// frames are never closer than one pipeline run.
  final int minTimeBetweenAcceptedMs;

  /// Fewer accepted frames than [targetFrames] are still sent, down to this.
  final int fallbackMinSend;

  const PoiCaptureConfig({
    this.targetFrames = 4,
    this.maxCaptureTimeMs = 8000,
    this.maxFramesEvaluated = 40,
    this.minTimeBetweenAcceptedMs = 0,
    this.fallbackMinSend = 1,
  });

  PoiBatchCaptureConfig toBatchConfig() => PoiBatchCaptureConfig(
    targetMin: targetFrames,
    targetMax: targetFrames,
    maxCaptureTimeMs: maxCaptureTimeMs,
    maxFramesEvaluated: maxFramesEvaluated,
    minTimeBetweenAcceptedMs: minTimeBetweenAcceptedMs,
    fallbackMinSend: fallbackMinSend,
  );
}

/// One frame the pipeline evaluated during the session.
class PoiEvaluatedFrame {
  final VeracityStatus status;

  /// IQA score of an Ok frame, lower = sharper.
  final double? nnScore;

  /// The encoded frame exactly as the pipeline processed it; only for the
  /// frames that may be sent (status Ok).
  final List<int>? fileBytes;
  final String ext;

  /// proto `DocumentFrame` without `frame_id` and `timestamp`.
  final Map<String, dynamic> documentFrame;

  const PoiEvaluatedFrame({
    required this.status,
    required this.documentFrame,
    this.nnScore,
    this.fileBytes,
    this.ext = 'jpg',
  });
}

/// What the session ended with: the frames to send, or nothing to send and
/// the status that rejected most of the frames.
class PoiCaptureOutcome {
  /// Best first; empty when no frame was accepted.
  final List<PoiBatchFrame> frames;
  final PoiBatchCaptureStats stats;
  final PoiBatchFallbackInfo? fallbackInfo;

  /// The most frequent rejection, to explain a failed capture to the user.
  final VeracityStatus? mainFailStatus;

  const PoiCaptureOutcome({
    required this.frames,
    required this.stats,
    this.fallbackInfo,
    this.mainFailStatus,
  });

  bool get hasFrames => frames.isNotEmpty;
}

class _Accepted {
  final PoiEvaluatedFrame frame;
  final String frameId;
  final int timestampMs;

  _Accepted(this.frame, this.frameId, this.timestampMs);
}

class PoiCaptureSession {
  final PoiCaptureConfig config;

  PoiCaptureSession({this.config = const PoiCaptureConfig()});

  // The best accepted frames so far, by ascending IQA score (best first);
  // never more than config.targetFrames, to bound the memory.
  final List<_Accepted> _best = [];
  final Map<String, int> _failCounts = {};
  int _evaluated = 0;
  int _accepted = 0;
  int _lastTimestampMs = 0;

  int get evaluatedFrames => _evaluated;
  int get acceptedFrames => _accepted;

  /// True when enough frames were accepted or a limit of the session is hit.
  bool get isComplete =>
      _accepted >= config.targetFrames ||
      _evaluated >= config.maxFramesEvaluated ||
      _lastTimestampMs >= config.maxCaptureTimeMs;

  /// Registers a frame evaluated [timestampMs] after the session start.
  void add(PoiEvaluatedFrame frame, {required int timestampMs}) {
    _evaluated++;
    if (timestampMs > _lastTimestampMs) _lastTimestampMs = timestampMs;

    if (frame.status != VeracityStatus.ok || frame.fileBytes == null) {
      final name = frame.status == VeracityStatus.ok
          ? VeracityStatus.unknown.protoName
          : frame.status.protoName;
      _failCounts[name] = (_failCounts[name] ?? 0) + 1;
      return;
    }

    _accepted++;
    _best.add(_Accepted(frame, 'frame_$_evaluated', timestampMs));
    // stable: equal scores keep the capture order
    _best.sort(
      (a, b) => (a.frame.nnScore ?? 1.0).compareTo(b.frame.nnScore ?? 1.0),
    );
    if (_best.length > config.targetFrames) _best.removeLast();
  }

  /// Marks the session as timed out (no frame arrived in time to do it).
  void expire() => _lastTimestampMs = config.maxCaptureTimeMs;

  PoiCaptureOutcome finish({required int totalCaptureTimeMs}) {
    final stats = PoiBatchCaptureStats(
      totalFramesEvaluated: _evaluated,
      acceptedFramesCount: _accepted,
      totalCaptureTimeMs: totalCaptureTimeMs,
      failCounts: Map.of(_failCounts),
    );

    // most frequent first; ties keep the order the statuses appeared in
    final reasons = _failCounts.keys.toList()
      ..sort((a, b) => _failCounts[b]!.compareTo(_failCounts[a]!));
    final mainFail = reasons.isEmpty
        ? null
        : VeracityStatus.values.firstWhere((s) => s.protoName == reasons.first);

    final enough =
        _best.length >= config.targetFrames ||
        (_best.isNotEmpty && _best.length >= config.fallbackMinSend);
    if (!enough) {
      return PoiCaptureOutcome(
        frames: const [],
        stats: stats,
        mainFailStatus: mainFail ?? VeracityStatus.documentNotFound,
      );
    }

    final frames = [
      for (final a in _best)
        PoiBatchFrame(
          frameId: a.frameId,
          fileBytes: a.frame.fileBytes!,
          ext: a.frame.ext,
          documentFrame: {
            ...a.frame.documentFrame,
            'frame_id': a.frameId,
            'timestamp': a.timestampMs,
          },
        ),
    ];
    return PoiCaptureOutcome(
      frames: frames,
      stats: stats,
      mainFailStatus: mainFail,
      // fewer good frames than the target: quantity fallback
      fallbackInfo: _best.length < config.targetFrames
          ? PoiBatchFallbackInfo(
              quantityFallback: true,
              lowQualityFallback: false,
              acceptedCount: _accepted,
              failReasonsSummary: reasons,
            )
          : null,
    );
  }
}
