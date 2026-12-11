// Result of the veracity client pipeline for one frame and its mapping to
// the proto `VeracitySchema.DocumentFrame` (proto field and enum names).

import 'dart:typed_data';

import 'veracity_math.dart';

/// Thresholds and names of the reference pipeline; they are the backend's
/// values and change together with the models.
class VeracityConfig {
  static const double scanThreshold = 0.6;
  static const double iqaNnThreshold = 0.58;
  static const double iqaReferenceIntervalThreshold = 47;
  static const int layoutBorderPx = 4;

  static const int yoloImageSize = 640;
  static const int yoloStride = 32;
  static const int yoloPadValue = 114;
  static const int faceClassId = 5;

  static const List<String> yoloNames = [
    'driver_license_front',
    'driver_license_back',
    'passport',
    'id_card_front',
    'id_card_back',
    'face',
  ];

  // config.DocType values, in the enum order used by map_text_to_enum
  static const List<String> docTypeGroups = [
    'id_card',
    'passport',
    'residence_permit',
    'driver_license',
  ];

  static const int alignedWidth = 700;
  static const int alignedHeight = 500;
}

/// Client status of a frame: proto `VeracitySchema.Status` names.
enum VeracityStatus {
  ok('Ok'),
  poorQuality('PoorQuality'),
  scanProvided('ScanProvided'),
  documentNotFound('DocumentNotFound'),
  incorrectLayout('IncorrectLayout'),
  alignmentError('AlignmentError'),
  unknown('Unknown');

  final String protoName;
  const VeracityStatus(this.protoName);
}

class VeracityDetection {
  final int classId;
  final double confidence;

  /// xyxy in pixels of the frame after rotation.
  final double x1;
  final double y1;
  final double x2;
  final double y2;

  /// {0, 1} mask at the letterboxed YOLO input resolution, row-major.
  final Uint8List mask;
  final int maskHeight;
  final int maskWidth;

  const VeracityDetection({
    required this.classId,
    required this.confidence,
    required this.x1,
    required this.y1,
    required this.x2,
    required this.y2,
    required this.mask,
    required this.maskHeight,
    required this.maskWidth,
  });

  String get label => VeracityConfig.yoloNames[classId];

  Map<String, dynamic> toJson() => {
    'class_id': classId,
    'confidence': confidence,
    'box': {'x1': x1, 'y1': y1, 'x2': x2, 'y2': y2},
    'mask': {'height': maskHeight, 'width': maskWidth, 'rle': maskToRle(mask)},
  };
}

class VeracityIqa {
  /// Blur / quality score, higher = worse.
  final double nnScore;

  /// Gray-level spread; small for empty (blank) documents.
  final double referenceInterval;

  const VeracityIqa(this.nnScore, this.referenceInterval);

  bool get poorQualityDetected => nnScore > VeracityConfig.iqaNnThreshold;

  bool get emptyDocDetected =>
      referenceInterval < VeracityConfig.iqaReferenceIntervalThreshold;

  Map<String, dynamic> toJson() => {
    'nn_score': nnScore,
    'reference_interval': referenceInterval,
    'nn_score_threshold': VeracityConfig.iqaNnThreshold,
    'reference_interval_threshold':
        VeracityConfig.iqaReferenceIntervalThreshold,
  };
}

String docTypeGroupOf(String label) => VeracityConfig.docTypeGroups.firstWhere(
  label.contains,
  orElse: () => throw StateError("Text '$label' not found in Enum."),
);

class VeracityFrameResult {
  final VeracityStatus status;
  final String? reason;

  /// Size of the processed frame before rotation.
  final int frameWidth;
  final int frameHeight;

  // Step 1; null when the step was not reached (same for the fields below).
  final int? rotationAngle;
  final List<double>? orientationProbabilities;
  final double? scanScore;

  // Step 2: all YOLO detections, by descending confidence.
  final List<VeracityDetection>? detections;
  final String? docType;
  final int? sidesNearBorder;

  // Step 4.
  final VeracityIqa? iqa;

  const VeracityFrameResult({
    required this.status,
    required this.frameWidth,
    required this.frameHeight,
    this.reason,
    this.rotationAngle,
    this.orientationProbabilities,
    this.scanScore,
    this.detections,
    this.docType,
    this.sidesNearBorder,
    this.iqa,
  });

  /// A frame the client accepts: all four steps passed with good quality.
  bool get isOk => status == VeracityStatus.ok;

  String? get docTypeGroup => docType == null ? null : docTypeGroupOf(docType!);

  /// proto `VeracityDocumentType`.
  String get protoDocumentType => switch (docTypeGroup) {
    'passport' => 'Passport',
    'id_card' => 'IdCard',
    'driver_license' => 'DriverLicense',
    'residence_permit' => 'ResidencePermit',
    _ => 'Undetected',
  };

  /// proto `DocumentSide`: passports are one-side documents, else from the label.
  String get protoDocumentSide {
    final type = docType;
    if (type == null) return 'UnknownSide';
    if (docTypeGroup == 'passport') return 'OneSideDocument';
    if (type.contains('front')) return 'Front';
    if (type.contains('back')) return 'Back';
    return 'UnknownSide';
  }

  /// proto `DocumentFrame`. `s3_path` is filled by the backend. Blocks of the
  /// steps that were not reached are left out.
  Map<String, dynamic> toDocumentFrame({
    required String frameId,
    required int timestampMs,
    required double processingTimeMs,
  }) {
    final frame = <String, dynamic>{
      'timestamp': timestampMs,
      'frame_id': frameId,
      'frame_width': frameWidth,
      'frame_height': frameHeight,
      'status': status.protoName,
      'processing_time_ms': (processingTimeMs * 10).round() / 10,
    };
    if (rotationAngle != null) {
      frame['orientation'] = {
        'rotation_angle_index': rotationAngle! ~/ 90,
        'probabilities': orientationProbabilities,
        'scan_score': scanScore,
        'scan_threshold': VeracityConfig.scanThreshold,
      };
    }
    if (detections != null) {
      frame['document'] = {
        'detections': [for (final d in detections!) d.toJson()],
        'detected_document_type': protoDocumentType,
        'document_side': protoDocumentSide,
      };
    }
    if (iqa != null) {
      frame['iqa'] = iqa!.toJson();
    }
    return frame;
  }
}
