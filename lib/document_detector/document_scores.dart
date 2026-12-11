// On-device scores of an analysed document frame, for the debug modes
// (`DataspikeDependencies.showMlScores` / `showCapturedFrameScores`): the
// fields of the proto `DocumentFrame` the pipeline produced, in one place.

import 'veracity_result.dart';

class DocumentDetectionScore {
  final String label;
  final double confidence;

  const DocumentDetectionScore(this.label, this.confidence);
}

class DocumentFrameScores {
  final String status;
  final int? frameWidth;
  final int? frameHeight;
  final double? processingMs;

  /// Rotation the orientation model asked for, degrees; null when step 1 was
  /// not reached (same for the other optional blocks).
  final int? rotationDegrees;
  final double? scanScore;
  final double? scanThreshold;

  final List<DocumentDetectionScore>? detections;
  final String? documentType;
  final String? documentSide;

  final double? nnScore;
  final double? nnThreshold;
  final double? referenceInterval;
  final double? referenceThreshold;

  const DocumentFrameScores({
    required this.status,
    this.frameWidth,
    this.frameHeight,
    this.processingMs,
    this.rotationDegrees,
    this.scanScore,
    this.scanThreshold,
    this.detections,
    this.documentType,
    this.documentSide,
    this.nnScore,
    this.nnThreshold,
    this.referenceInterval,
    this.referenceThreshold,
  });

  /// From a proto `DocumentFrame` map ([VeracityFrameResult.toDocumentFrame]).
  factory DocumentFrameScores.fromDocumentFrame(Map<String, dynamic> frame) {
    final orientation = frame['orientation'];
    final document = frame['document'];
    final iqa = frame['iqa'];

    double? number(Object? v) => v is num ? v.toDouble() : null;

    List<DocumentDetectionScore>? detections;
    if (document is Map && document['detections'] is List) {
      detections = [
        for (final d in document['detections'] as List)
          if (d is Map)
            DocumentDetectionScore(
              _label(d['class_id']),
              number(d['confidence']) ?? 0,
            ),
      ];
    }

    return DocumentFrameScores(
      status: frame['status'] as String? ?? VeracityStatus.unknown.protoName,
      frameWidth: frame['frame_width'] as int?,
      frameHeight: frame['frame_height'] as int?,
      processingMs: number(frame['processing_time_ms']),
      rotationDegrees: orientation is Map
          ? ((orientation['rotation_angle_index'] as int?) ?? 0) * 90
          : null,
      scanScore: orientation is Map ? number(orientation['scan_score']) : null,
      scanThreshold: orientation is Map
          ? number(orientation['scan_threshold'])
          : null,
      detections: detections,
      documentType: document is Map
          ? document['detected_document_type'] as String?
          : null,
      documentSide: document is Map
          ? document['document_side'] as String?
          : null,
      nnScore: iqa is Map ? number(iqa['nn_score']) : null,
      nnThreshold: iqa is Map ? number(iqa['nn_score_threshold']) : null,
      referenceInterval: iqa is Map ? number(iqa['reference_interval']) : null,
      referenceThreshold: iqa is Map
          ? number(iqa['reference_interval_threshold'])
          : null,
    );
  }

  static String _label(Object? classId) {
    final i = classId is int ? classId : -1;
    return i >= 0 && i < VeracityConfig.yoloNames.length
        ? VeracityConfig.yoloNames[i]
        : 'class $classId';
  }

  bool get scanPassed =>
      scanScore == null || scanScore! <= (scanThreshold ?? double.infinity);

  bool get qualityPassed =>
      nnScore == null || nnScore! <= (nnThreshold ?? double.infinity);

  /// A blank document (small gray-level spread) is not rejected for quality.
  bool get referencePassed =>
      referenceInterval == null ||
      referenceInterval! >= (referenceThreshold ?? 0);
}

/// One analysed frame of the live preview, as shown by the scores overlay.
class DocumentScoresSnapshot {
  final int frameNumber;
  final DateTime updatedAt;
  final DocumentFrameScores scores;

  /// Ok frames of the running capture attempt, and how many are wanted;
  /// [accepted] is null while no attempt is running.
  final int? accepted;
  final int target;

  /// Why the frame did not count, when it was set aside before the pipeline
  /// verdict was used (e.g. the other side of the document).
  final String? note;

  const DocumentScoresSnapshot({
    required this.frameNumber,
    required this.updatedAt,
    required this.scores,
    required this.accepted,
    required this.target,
    this.note,
  });
}
