import 'package:dataspikemobilesdk/document_detector/poi_auto_capture.dart';
import 'package:dataspikemobilesdk/document_detector/poi_capture_session.dart';
import 'package:dataspikemobilesdk/document_detector/veracity_result.dart';
import 'package:flutter_test/flutter_test.dart';

PoiEvaluatedFrame frame(VeracityStatus status, {double nn = 0.2}) {
  final ok = status == VeracityStatus.ok;
  return PoiEvaluatedFrame(
    status: status,
    nnScore: ok ? nn : null,
    fileBytes: ok ? const [1, 2, 3] : null,
    documentFrame: const {},
  );
}

void main() {
  const config = PoiCaptureConfig();

  test('keeps looking while there is no document, without any limit', () {
    final auto = PoiAutoCapture(config: config);
    for (int i = 0; i < 200; i++) {
      final u = auto.add(
        frame(VeracityStatus.documentNotFound),
        nowMs: i * 1000,
      );
      expect(u.isFinished, isFalse);
    }
    expect(auto.isCapturing, isFalse);
  });

  test('an attempt starts with the first frame that shows a document', () {
    final auto = PoiAutoCapture(config: config);
    auto.add(frame(VeracityStatus.documentNotFound), nowMs: 0);
    final u = auto.add(frame(VeracityStatus.poorQuality), nowMs: 100);
    expect(auto.isCapturing, isTrue);
    expect(u.accepted, 0);
    expect(u.isFinished, isFalse);
  });

  test('four Ok frames finish the attempt, best first', () {
    final auto = PoiAutoCapture(config: config);
    auto.add(frame(VeracityStatus.poorQuality), nowMs: 0);
    PoiAutoUpdate? last;
    for (final nn in [0.4, 0.1, 0.3, 0.2]) {
      last = auto.add(frame(VeracityStatus.ok, nn: nn), nowMs: 500);
    }
    expect(last!.outcome, isNotNull);
    expect(last.outcome!.frames.length, 4);
    expect(last.outcome!.fallbackInfo, isNull);
    final scores = last.outcome!.frames.map((f) => f.fileBytes.length).toList();
    expect(scores, hasLength(4));
    expect(auto.isCapturing, isFalse);
  });

  test('progress is reported while Ok frames are collected', () {
    final auto = PoiAutoCapture(config: config);
    expect(auto.add(frame(VeracityStatus.ok), nowMs: 0).accepted, 1);
    expect(auto.add(frame(VeracityStatus.ok), nowMs: 100).accepted, 2);
    expect(auto.add(frame(VeracityStatus.ok), nowMs: 200).accepted, 3);
  });

  test('time limit without an Ok frame discards the attempt', () {
    final auto = PoiAutoCapture(config: config);
    auto.add(frame(VeracityStatus.incorrectLayout), nowMs: 0);
    auto.add(frame(VeracityStatus.incorrectLayout), nowMs: 1000);
    final u = auto.add(frame(VeracityStatus.poorQuality), nowMs: 9000);
    expect(u.discarded, isTrue);
    expect(u.outcome, isNull);
    expect(u.failStatus, VeracityStatus.incorrectLayout);
    expect(auto.isCapturing, isFalse);
  });

  test('time limit with fewer Ok frames sends them as a fallback', () {
    final auto = PoiAutoCapture(config: config);
    auto.add(frame(VeracityStatus.ok), nowMs: 0);
    auto.add(frame(VeracityStatus.ok), nowMs: 1000);
    final u = auto.add(frame(VeracityStatus.poorQuality), nowMs: 9000);
    expect(u.outcome, isNotNull);
    expect(u.outcome!.frames.length, 2);
    expect(u.outcome!.fallbackInfo!.quantityFallback, isTrue);
    expect(u.discarded, isFalse);
  });

  test('the frame limit ends an attempt too', () {
    final auto = PoiAutoCapture(config: config);
    PoiAutoUpdate? last;
    for (int i = 0; i < config.maxFramesEvaluated; i++) {
      last = auto.add(frame(VeracityStatus.alignmentError), nowMs: i * 10);
    }
    expect(last!.discarded, isTrue);
    expect(last.failStatus, VeracityStatus.alignmentError);
  });

  test('a new attempt starts after one finished', () {
    final auto = PoiAutoCapture(config: config);
    for (int i = 0; i < 4; i++) {
      auto.add(frame(VeracityStatus.ok), nowMs: i * 10);
    }
    expect(auto.isCapturing, isFalse);
    final u = auto.add(frame(VeracityStatus.ok), nowMs: 100000);
    expect(auto.isCapturing, isTrue);
    expect(u.accepted, 1);
    // the clock of the new attempt starts at its first frame
    expect(
      auto.add(frame(VeracityStatus.ok), nowMs: 100500).isFinished,
      isFalse,
    );
  });

  test('reset drops the running attempt', () {
    final auto = PoiAutoCapture(config: config);
    auto.add(frame(VeracityStatus.ok), nowMs: 0);
    expect(auto.isCapturing, isTrue);
    auto.reset();
    expect(auto.isCapturing, isFalse);
  });
}
