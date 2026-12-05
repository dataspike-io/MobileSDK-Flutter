/// On-device model versions reported per frame for analytics, so the
/// backend can track when the liveness models change. Values are the model
/// paths as published on the CDN (same identifiers as the web SDK).
class LivenessBatchModelVersions {
  static const String iqaBlurModel =
      'models/v3/iqa_mobilenetv3small100_sigmoid.tflite';
  static const String mediapipeModel =
      'models/v4/face_landmarks_detector.tflite';
  static const Map<String, String> otherModels = {
    'face_detector': 'models/v4/face_detector.tflite',
  };

  static Map<String, dynamic> toJson() => {
    'iqa_blur_model': iqaBlurModel,
    'mediapipe_model': mediapipeModel,
    'other_models': otherModels,
  };
}

/// On-device quality scores of one frame and the thresholds they are judged
/// with: proto `IQAResults` (liveness.proto). The server compares both with
/// its own, so the thresholds must be sent too.
class LivenessIqaResults {
  /// Face crop area in pixels.
  final int resolution;

  /// Share (0..1) of light pixels of the face crop.
  final double lightScore;

  /// Share (0..1) of dark pixels of the face crop.
  final double darkScore;

  /// 0 = sharp, 1 = blurry.
  final double blurProb;

  final int resolutionThreshold;
  final double lightThreshold;
  final double darkThreshold;
  final double blurThreshold;

  const LivenessIqaResults({
    required this.resolution,
    required this.lightScore,
    required this.darkScore,
    required this.blurProb,
    required this.resolutionThreshold,
    required this.lightThreshold,
    required this.darkThreshold,
    required this.blurThreshold,
  });

  Map<String, dynamic> toJson() => {
    'scores': {
      'resolution': resolution,
      'light_score': lightScore,
      'dark_score': darkScore,
      'blur_prob': blurProb,
    },
    'thresholds': {
      'resolution_threshold': resolutionThreshold,
      'light_threshold': lightThreshold,
      'dark_threshold': darkThreshold,
      'blur_threshold': blurThreshold,
    },
  };
}

class LivenessBatchFrameMeta {
  final String frameId;

  /// Null when no face was found on the frame, so IQA was not performed.
  final LivenessIqaResults? iqaResults;

  const LivenessBatchFrameMeta({required this.frameId, this.iqaResults});

  Map<String, dynamic> toJson() => {
    'frame_id': frameId,
    if (iqaResults != null) 'iqa_results': iqaResults!.toJson(),
    'model_versions': LivenessBatchModelVersions.toJson(),
  };
}

class LivenessBatchMetadata {
  final List<LivenessBatchFrameMeta> frames;

  const LivenessBatchMetadata({required this.frames});

  Map<String, dynamic> toJson() => {
    'frames': frames.map((f) => f.toJson()).toList(),
  };
}

class LivenessBatchFrame {
  final String frameId; 
  final List<int> fileBytes;
  final String ext;
  final String fileName;
  final LivenessIqaResults? iqaResults;

  const LivenessBatchFrame({
    required this.frameId,
    required this.fileBytes,
    required this.ext,
    required this.fileName,
    this.iqaResults,
  });
}