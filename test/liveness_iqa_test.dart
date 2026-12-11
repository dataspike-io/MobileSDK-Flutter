import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';

import 'package:dataspikemobilesdk/data/models/request/image_selfie_v2_request_body.dart';
import 'package:dataspikemobilesdk/face_detector/ml_processing/brightness_checker/brightness_checker.dart';
import 'package:dataspikemobilesdk/face_detector/ml_processing/image/rgb_frame.dart';

RgbFrame _flat(int value) => RgbFrame(
  Uint8List(200 * 200 * 3)..fillRange(0, 200 * 200 * 3, value),
  200,
  200,
);

void main() {
  test('light and dark cut-offs match analyze_selfies.py', () {
    // light: V > 230, dark: V <= 45
    expect(BrightnessChecker.check(_flat(230))['brightRatio'], 0);
    expect(BrightnessChecker.check(_flat(231))['brightRatio'], 1);
    expect(BrightnessChecker.check(_flat(45))['darkRatio'], 1);
    expect(BrightnessChecker.check(_flat(46))['darkRatio'], 0);
  });

  test('frame metadata carries iqa_results as proto IQAResults', () {
    const meta = LivenessBatchFrameMeta(
      frameId: 'frame_0',
      iqaResults: LivenessIqaResults(
        resolution: 120000,
        lightScore: 0.1,
        darkScore: 0.2,
        blurProb: 0.3,
        resolutionThreshold: 10000,
        lightThreshold: 0.59,
        darkThreshold: 0.4,
        blurThreshold: 0.55,
      ),
    );
    expect(meta.toJson()['iqa_results'], {
      'scores': {
        'resolution': 120000,
        'light_score': 0.1,
        'dark_score': 0.2,
        'blur_prob': 0.3,
      },
      'thresholds': {
        'resolution_threshold': 10000,
        'light_threshold': 0.59,
        'dark_threshold': 0.4,
        'blur_threshold': 0.55,
      },
    });
  });

  test('a frame without a face has no iqa_results', () {
    const meta = LivenessBatchFrameMeta(frameId: 'frame_0');
    expect(meta.toJson().containsKey('iqa_results'), isFalse);
  });
}
