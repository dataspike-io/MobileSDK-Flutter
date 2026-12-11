// Runs frames of the ML test set through the background isolate the document
// screen uses (camera frame conversion, JPEG encoding, pipeline), i.e. the
// path of a live capture without the camera.
//
// flutter test integration_test/poi_isolate_test.dart -d <device> \
//   --dart-define=TESTSET_DIR=/abs/path/to/frontend_test_set

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:opencv_core/opencv.dart' as cv;

import 'package:dataspikemobilesdk/document_detector/document_pipeline_isolate.dart';
import 'package:dataspikemobilesdk/document_detector/poi_capture_session.dart';
import 'package:dataspikemobilesdk/document_detector/veracity_result.dart';

import 'testset_reader.dart';

const _testSetDir = String.fromEnvironment('TESTSET_DIR');

Future<DocumentCameraFrame> _frame(String file) async {
  final bgr = cv.imdecode(
    await readTestSetFile(_testSetDir, file),
    cv.IMREAD_COLOR | cv.IMREAD_IGNORE_ORIENTATION,
  );
  final bgra = cv.cvtColor(bgr, cv.COLOR_BGR2BGRA);
  final frame = DocumentCameraFrame.bgra(
    bytes: Uint8List.fromList(bgra.data),
    width: bgra.cols,
    height: bgra.rows,
  );
  bgr.dispose();
  bgra.dispose();
  return frame;
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('document pipeline isolate', (tester) async {
    expect(_testSetDir, isNotEmpty, reason: 'pass --dart-define=TESTSET_DIR');
    final pipeline = await DocumentPipelineIsolate.create();
    final session = PoiCaptureSession();

    // sharp documents: accepted, and the file is the processed frame
    const good = [
      'images/Ok/alphaex_1067.png',
      'images/Ok/alphaex_11607.png',
      'images/Ok/alphaex_12197.png',
      'images/Ok/alphaex_13224.png',
    ];
    for (int i = 0; i < good.length; i++) {
      final watch = Stopwatch()..start();
      final evaluated = await pipeline.evaluate(await _frame(good[i]));
      // ignore: avoid_print
      print(
        'POI_ISOLATE ${good[i]} ${evaluated.status.protoName} '
        'nn=${evaluated.nnScore} ${watch.elapsedMilliseconds}ms '
        'file=${evaluated.fileBytes?.length}',
      );
      expect(evaluated.status, VeracityStatus.ok, reason: good[i]);

      final decoded = cv.imdecode(
        Uint8List.fromList(evaluated.fileBytes!),
        cv.IMREAD_COLOR,
      );
      expect(decoded.cols, evaluated.documentFrame['frame_width']);
      expect(decoded.rows, evaluated.documentFrame['frame_height']);
      decoded.dispose();
      for (final block in ['orientation', 'document', 'iqa']) {
        expect(evaluated.documentFrame.containsKey(block), isTrue);
      }
      session.add(evaluated, timestampMs: 100 * (i + 1));
    }

    // rejected frames carry no file
    for (final (file, status) in [
      (
        'images/ScanProvided/scan_driving__scans__10350.png',
        VeracityStatus.scanProvided,
      ),
      (
        'images/DocumentNotFound/alphaex_140.png',
        VeracityStatus.documentNotFound,
      ),
    ]) {
      final evaluated = await pipeline.evaluate(await _frame(file));
      expect(evaluated.status, status, reason: file);
      expect(evaluated.fileBytes, isNull);
      session.add(evaluated, timestampMs: 1000);
    }
    pipeline.dispose();

    final outcome = session.finish(totalCaptureTimeMs: 1200);
    expect(outcome.frames, hasLength(4));
    expect(outcome.fallbackInfo, isNull);
    expect(outcome.stats.failCounts, {
      'ScanProvided': 1,
      'DocumentNotFound': 1,
    });
    final scores = [
      for (final f in outcome.frames) f.documentFrame['iqa']['nn_score'] as num,
    ];
    expect(scores, [...scores]..sort(), reason: 'best frame first');
  }, timeout: const Timeout(Duration(minutes: 10)));
}
