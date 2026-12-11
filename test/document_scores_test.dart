import 'package:dataspikemobilesdk/document_detector/document_scores.dart';
import 'package:flutter_test/flutter_test.dart';

Map<String, dynamic> okFrame() => {
  'status': 'Ok',
  'frame_width': 720,
  'frame_height': 1280,
  'processing_time_ms': 161.5,
  'orientation': {
    'rotation_angle_index': 1,
    'probabilities': [0.0, 1.0, 0.0, 0.0],
    'scan_score': 0.12,
    'scan_threshold': 0.6,
  },
  'document': {
    'detections': [
      {'class_id': 3, 'confidence': 0.93},
      {'class_id': 5, 'confidence': 0.88},
    ],
    'detected_document_type': 'IdCard',
    'document_side': 'Front',
  },
  'iqa': {
    'nn_score': 0.32,
    'reference_interval': 147.0,
    'nn_score_threshold': 0.58,
    'reference_interval_threshold': 47.0,
  },
};

void main() {
  test('reads every block of an Ok frame', () {
    final s = DocumentFrameScores.fromDocumentFrame(okFrame());
    expect(s.status, 'Ok');
    expect(s.frameWidth, 720);
    expect(s.processingMs, 161.5);
    expect(s.rotationDegrees, 90);
    expect(s.scanScore, 0.12);
    expect(s.detections!.map((d) => d.label), ['id_card_front', 'face']);
    expect(s.detections!.first.confidence, 0.93);
    expect(s.documentType, 'IdCard');
    expect(s.documentSide, 'Front');
    expect(s.nnScore, 0.32);
    expect(s.referenceInterval, 147.0);
    expect(s.scanPassed && s.qualityPassed && s.referencePassed, isTrue);
  });

  test('steps that were not reached stay empty', () {
    final s = DocumentFrameScores.fromDocumentFrame({
      'status': 'ScanProvided',
      'orientation': {
        'rotation_angle_index': 0,
        'scan_score': 0.9,
        'scan_threshold': 0.6,
      },
    });
    expect(s.scanScore, 0.9);
    expect(s.scanPassed, isFalse);
    expect(s.detections, isNull);
    expect(s.nnScore, isNull);
    expect(s.qualityPassed, isTrue);
  });

  test('a frame without any block is Unknown', () {
    final s = DocumentFrameScores.fromDocumentFrame(const {});
    expect(s.status, 'Unknown');
    expect(s.rotationDegrees, isNull);
    expect(s.detections, isNull);
  });

  test('no detections is an empty list, not a missing step', () {
    final s = DocumentFrameScores.fromDocumentFrame({
      'status': 'DocumentNotFound',
      'document': {
        'detections': <Object>[],
        'detected_document_type': 'Undetected',
        'document_side': 'UnknownSide',
      },
    });
    expect(s.detections, isEmpty);
  });

  test('quality and blank-document checks use the thresholds of the frame', () {
    final poor = okFrame();
    (poor['iqa'] as Map<String, dynamic>)['nn_score'] = 0.7;
    final s = DocumentFrameScores.fromDocumentFrame(poor);
    expect(s.qualityPassed, isFalse);

    final blank = okFrame();
    (blank['iqa'] as Map<String, dynamic>)['reference_interval'] = 28.0;
    expect(
      DocumentFrameScores.fromDocumentFrame(blank).referencePassed,
      isFalse,
    );
  });
}
