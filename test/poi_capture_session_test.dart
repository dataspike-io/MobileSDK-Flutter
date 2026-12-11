import 'package:dataspikemobilesdk/document_detector/poi_capture_session.dart';
import 'package:dataspikemobilesdk/document_detector/veracity_math.dart';
import 'package:dataspikemobilesdk/document_detector/veracity_result.dart';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';

PoiEvaluatedFrame _ok(double nnScore) => PoiEvaluatedFrame(
  status: VeracityStatus.ok,
  nnScore: nnScore,
  fileBytes: const [1, 2, 3],
  documentFrame: {'status': 'Ok', 'frame_width': 10, 'frame_height': 20},
);

PoiEvaluatedFrame _fail(VeracityStatus status) => PoiEvaluatedFrame(
  status: status,
  documentFrame: {'status': status.protoName},
);

void main() {
  group('PoiCaptureSession', () {
    test('sends the 4 best Ok frames, best first', () {
      final session = PoiCaptureSession();
      final scores = [0.5, 0.1, 0.4, 0.3, 0.2];
      for (int i = 0; i < scores.length; i++) {
        // the 5th frame arrives although 4 are accepted: still ranked
        session.add(_ok(scores[i]), timestampMs: 100 * (i + 1));
      }
      expect(session.isComplete, isTrue);

      final outcome = session.finish(totalCaptureTimeMs: 600);
      expect(outcome.frames.map((f) => f.frameId), [
        'frame_2',
        'frame_5',
        'frame_4',
        'frame_3',
      ]);
      expect(outcome.fallbackInfo, isNull);
      // frame_id and timestamp are those of the frame, not of its position
      expect(outcome.frames.first.documentFrame['frame_id'], 'frame_2');
      expect(outcome.frames.first.documentFrame['timestamp'], 200);
      final ids = outcome.frames.map((f) => f.frameId).toSet();
      expect(ids.length, outcome.frames.length);
    });

    test('accepted + fail counts = evaluated', () {
      final session = PoiCaptureSession();
      session.add(_fail(VeracityStatus.documentNotFound), timestampMs: 1);
      session.add(_fail(VeracityStatus.documentNotFound), timestampMs: 2);
      session.add(_fail(VeracityStatus.poorQuality), timestampMs: 3);
      session.add(_ok(0.2), timestampMs: 4);
      session.add(_fail(VeracityStatus.incorrectLayout), timestampMs: 5);
      final stats = session.finish(totalCaptureTimeMs: 10).stats;

      expect(stats.failCounts, {
        'DocumentNotFound': 2,
        'PoorQuality': 1,
        'IncorrectLayout': 1,
      });
      expect(
        stats.acceptedFramesCount +
            stats.failCounts.values.reduce((a, b) => a + b),
        stats.totalFramesEvaluated,
      );
    });

    test('fewer Ok frames than the target: quantity fallback', () {
      final session = PoiCaptureSession();
      session.add(_ok(0.3), timestampMs: 100);
      session.add(_fail(VeracityStatus.poorQuality), timestampMs: 200);
      session.add(_fail(VeracityStatus.poorQuality), timestampMs: 300);
      session.add(_fail(VeracityStatus.alignmentError), timestampMs: 400);
      expect(session.isComplete, isFalse);
      session.expire();
      expect(session.isComplete, isTrue);

      final outcome = session.finish(totalCaptureTimeMs: 8000);
      expect(outcome.frames, hasLength(1));
      expect(outcome.fallbackInfo!.quantityFallback, isTrue);
      expect(outcome.fallbackInfo!.lowQualityFallback, isFalse);
      expect(outcome.fallbackInfo!.acceptedCount, 1);
      expect(outcome.fallbackInfo!.failReasonsSummary, [
        'PoorQuality',
        'AlignmentError',
      ]);
    });

    test('no Ok frame: nothing to send, the main rejection is reported', () {
      final session = PoiCaptureSession();
      session.add(_fail(VeracityStatus.scanProvided), timestampMs: 100);
      session.add(_fail(VeracityStatus.incorrectLayout), timestampMs: 200);
      session.add(_fail(VeracityStatus.incorrectLayout), timestampMs: 300);
      final outcome = session.finish(totalCaptureTimeMs: 8000);

      expect(outcome.hasFrames, isFalse);
      expect(outcome.mainFailStatus, VeracityStatus.incorrectLayout);
    });

    test('stops at the frame limit', () {
      final session = PoiCaptureSession(
        config: const PoiCaptureConfig(maxFramesEvaluated: 3),
      );
      for (int i = 0; i < 3; i++) {
        expect(session.isComplete, isFalse);
        session.add(_fail(VeracityStatus.documentNotFound), timestampMs: i);
      }
      expect(session.isComplete, isTrue);
    });
  });

  group('veracity math', () {
    test('pyRound rounds half to even', () {
      expect(pyRound(0.5), 0);
      expect(pyRound(1.5), 2);
      expect(pyRound(2.5), 2);
      expect(pyRound(-0.5), 0);
      expect(pyRound(-1.5), -2);
      expect(pyRound(2.4), 2);
      expect(pyRound(2.6), 3);
    });

    test('letterbox shape matches ultralytics rect letterbox', () {
      // 1280x960 -> 480x640, 720x1280 -> 640x384, 757x350 -> 320x640
      var p = LetterboxParams.of(960, 1280);
      expect((p.height, p.width), (480, 640));
      p = LetterboxParams.of(1280, 720);
      expect((p.height, p.width), (640, 384));
      p = LetterboxParams.of(350, 757);
      expect((p.height, p.width), (320, 640));
    });

    test('pySlice follows Python slicing', () {
      expect(pySlice(2, 5, 10), (2, 5));
      expect(pySlice(-3, 20, 10), (7, 10));
      expect(pySlice(24, -24, 100), (24, 76));
      expect(pySlice(8, 3, 10), (8, 8));
      expect(pySlice(-50, 4, 10), (0, 4));
    });

    test('maskToRle starts with a run of zeros', () {
      expect(maskToRle(Uint8List.fromList([0, 0, 1, 1, 1, 0])), [2, 3, 1]);
      expect(maskToRle(Uint8List.fromList([1, 1, 0])), [0, 2, 1]);
      expect(maskToRle(Uint8List.fromList([0, 0])), [2]);
      expect(maskToRle(Uint8List(0)), isEmpty);
    });

    test('quantileU8 interpolates like numpy', () {
      final v = Uint8List.fromList([10, 20, 30, 40]);
      expect(quantileU8(v, 0.5), 25);
      expect(quantileU8(v, 0), 10);
      expect(quantileU8(v, 1), 40);
      expect(quantileU8(v, 0.25), closeTo(17.5, 1e-12));
    });

    test('stableArgsort keeps the order of equal items', () {
      expect(stableArgsort([3, 1, 3, 1, 2]), [1, 3, 4, 0, 2]);
    });
  });
}
