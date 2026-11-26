import 'dart:io';

import 'package:device_info_plus/device_info_plus.dart';
import 'package:flutter/foundation.dart';

import 'package:dataspikemobilesdk/data/api/dataspike_sdk_info.dart';

/// Versions of the on-device document models: proto `DocumentModelVersions`.
/// The values are the prod checkpoints the bundled TFLite files were
/// converted from; `pipeline` is the version of the client pipeline code.
class PoiBatchModelVersions {
  static const String orientationModel = 'check_orientations_scans_scripted';
  static const String yoloModel = 'yolov8_instance_segmentation_v5';
  static const String iqaModel = 'doc_iqa_ghostnet100';
  static const String pipeline = 'flutter-$dataspikeSdkVersion';

  static Map<String, dynamic> toJson() => {
    'orientation_model': orientationModel,
    'yolo_model': yoloModel,
    'iqa_model': iqaModel,
    'pipeline': pipeline,
  };
}

/// proto `DeviceMetadata` (liveness.proto), sent once per request.
class PoiBatchDeviceMetadata {
  final String platform;
  final String osVersion;
  final String deviceModel;

  const PoiBatchDeviceMetadata({
    required this.platform,
    required this.osVersion,
    required this.deviceModel,
  });

  static Future<PoiBatchDeviceMetadata>? _current;

  static Future<PoiBatchDeviceMetadata> current() => _current ??= _load();

  static Future<PoiBatchDeviceMetadata> _load() async {
    try {
      final deviceInfo = DeviceInfoPlugin();
      if (Platform.isAndroid) {
        final info = await deviceInfo.androidInfo;
        return PoiBatchDeviceMetadata(
          platform: 'ANDROID',
          osVersion: info.version.release,
          deviceModel: '${info.manufacturer} ${info.model}',
        );
      }
      if (Platform.isIOS) {
        final info = await deviceInfo.iosInfo;
        return PoiBatchDeviceMetadata(
          platform: 'IOS',
          osVersion: info.systemVersion,
          deviceModel: info.utsname.machine,
        );
      }
    } catch (e) {
      debugPrint('PoiBatchDeviceMetadata error: $e');
    }
    return PoiBatchDeviceMetadata(
      platform: Platform.isAndroid
          ? 'ANDROID'
          : Platform.isIOS
          ? 'IOS'
          : 'PLATFORM_UNKNOWN',
      osVersion: Platform.operatingSystemVersion,
      deviceModel: '',
    );
  }

  Map<String, dynamic> toJson() => {
    'platform': platform,
    'os_version': osVersion,
    'device_model': deviceModel,
    'app_version': dataspikeSdkVersion,
  };
}

/// proto `FrameCaptureConfig` (liveness.proto).
class PoiBatchCaptureConfig {
  final int targetMin;
  final int targetMax;
  final int maxCaptureTimeMs;
  final int maxFramesEvaluated;
  final int minTimeBetweenAcceptedMs;
  final int fallbackMinSend;

  const PoiBatchCaptureConfig({
    required this.targetMin,
    required this.targetMax,
    required this.maxCaptureTimeMs,
    required this.maxFramesEvaluated,
    required this.minTimeBetweenAcceptedMs,
    required this.fallbackMinSend,
  });

  Map<String, dynamic> toJson() => {
    'target_min': targetMin,
    'target_max': targetMax,
    'max_capture_time_ms': maxCaptureTimeMs,
    'max_frames_evaluated': maxFramesEvaluated,
    'min_time_between_accepted_ms': minTimeBetweenAcceptedMs,
    'fallback_min_send': fallbackMinSend,
  };
}

/// proto `DocumentCaptureStats`. `accepted_frames_count` plus the sum of
/// `fail_counts` equals `total_frames_evaluated`.
class PoiBatchCaptureStats {
  final int totalFramesEvaluated;
  final int acceptedFramesCount;
  final int totalCaptureTimeMs;

  /// Rejected frames by status name ("DocumentNotFound": 12, ...).
  final Map<String, int> failCounts;

  const PoiBatchCaptureStats({
    required this.totalFramesEvaluated,
    required this.acceptedFramesCount,
    required this.totalCaptureTimeMs,
    required this.failCounts,
  });

  Map<String, dynamic> toJson() => {
    'total_frames_evaluated': totalFramesEvaluated,
    'accepted_frames_count': acceptedFramesCount,
    'total_capture_time_ms': totalCaptureTimeMs,
    'fail_counts': failCounts,
  };
}

/// proto `FallbackInfo` (liveness.proto); sent only when a fallback happened.
class PoiBatchFallbackInfo {
  final bool quantityFallback;
  final bool lowQualityFallback;
  final int acceptedCount;
  final List<String> failReasonsSummary;

  const PoiBatchFallbackInfo({
    required this.quantityFallback,
    required this.lowQualityFallback,
    required this.acceptedCount,
    required this.failReasonsSummary,
  });

  Map<String, dynamic> toJson() => {
    'quantity_fallback': quantityFallback,
    'accepted_count': acceptedCount,
    'fail_reasons_summary': failReasonsSummary,
    'low_quality_fallback': lowQualityFallback,
  };
}

/// One frame of the batch: the encoded image exactly as the pipeline
/// processed it (same size, no EXIF rotation) and its proto `DocumentFrame`.
/// The file part is named by [frameId]; the two are never matched by index.
class PoiBatchFrame {
  final String frameId;
  final List<int> fileBytes;
  final String ext;
  final Map<String, dynamic> documentFrame;

  const PoiBatchFrame({
    required this.frameId,
    required this.fileBytes,
    required this.ext,
    required this.documentFrame,
  });
}

/// The `metadata` part of the poi-batch request: JSON of the proto
/// `ValidateFileMultiFrameRequest`. organization_id, verification_id,
/// applicant_id, allow_scans, desktop_allowed and the frames' s3_path are
/// filled by the backend.
class PoiBatchRequest {
  final String documentType;
  final String? side;

  /// Best first.
  final List<PoiBatchFrame> frames;
  final PoiBatchDeviceMetadata deviceMetadata;
  final PoiBatchCaptureConfig captureConfig;
  final PoiBatchCaptureStats captureStats;
  final PoiBatchFallbackInfo? fallbackInfo;

  const PoiBatchRequest({
    required this.documentType,
    required this.frames,
    required this.deviceMetadata,
    required this.captureConfig,
    required this.captureStats,
    this.side,
    this.fallbackInfo,
  });

  Map<String, dynamic> metadataJson() => {
    'frames': [for (final f in frames) f.documentFrame],
    'model_versions': PoiBatchModelVersions.toJson(),
    'device_metadata': deviceMetadata.toJson(),
    'capture_config': captureConfig.toJson(),
    'capture_stats': captureStats.toJson(),
    if (fallbackInfo != null) 'fallback_info': fallbackInfo!.toJson(),
  };
}
