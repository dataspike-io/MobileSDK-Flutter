// Runs the on-device veracity client pipeline (ML-402) over the ML team's
// test set and compares every frame with expected.json, within the
// tolerances of the test set README.
//
// flutter test integration_test/poi_testset_test.dart -d <simulator> \
//   --dart-define=TESTSET_DIR=/abs/path/to/frontend_test_set
//
// TESTSET_DIR may also be an http:// URL of the folder (e.g. served with
// `python3 -m http.server` and reached from the Android emulator as
// http://10.0.2.2:8000), for devices that cannot read the host's files.

import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:opencv_core/opencv.dart' as cv;

import 'package:dataspikemobilesdk/document_detector/veracity_pipeline.dart';

import 'testset_reader.dart';

const _testSetDir = String.fromEnvironment('TESTSET_DIR');

// Optional: only the frames whose path contains one of these comma-separated
// strings, and a directory for the intermediate results of the port.
const _filter = String.fromEnvironment('POI_FILTER');
const _traceDir = String.fromEnvironment('POI_TRACE_DIR');

// Tolerances of the test set README.
const _scoreTolerance = 1e-4;
const _boxTolerance = 0.5;
const _iqaTolerance = 1e-3;
const _maskPixelTolerance = 5; // "identical (at most a few differing pixels)"

Future<Uint8List> _asset(String name) async => (await rootBundle.load(
  'packages/dataspikemobilesdk/assets/ml/$name',
)).buffer.asUint8List();

Uint8List _decodeRle(Map<String, dynamic> mask) {
  final out = Uint8List((mask['height'] as int) * (mask['width'] as int));
  int pos = 0;
  int value = 0;
  for (final run in (mask['rle'] as List).cast<int>()) {
    if (value == 1) out.fillRange(pos, pos + run, 1);
    pos += run;
    value ^= 1;
  }
  return out;
}

/// Differences between the frame the port produced and the expected one.
List<String> _compare(Map<String, dynamic> got, Map<String, dynamic> exp) {
  final diffs = <String>[];
  void exact(String name, Object? a, Object? b) {
    if (a != b) diffs.add('$name: $a != $b');
  }

  void close(String name, num a, num b, double tolerance) {
    if ((a - b).abs() > tolerance) diffs.add('$name: $a != $b');
  }

  exact('frame_width', got['frame_width'], exp['frame_width']);
  exact('frame_height', got['frame_height'], exp['frame_height']);
  exact('status', got['status'], exp['status']);
  for (final block in ['orientation', 'document', 'iqa']) {
    exact('has $block', got.containsKey(block), exp.containsKey(block));
  }
  if (diffs.isNotEmpty) return diffs;

  if (exp.containsKey('orientation')) {
    final g = got['orientation'], e = exp['orientation'];
    exact('angle', g['rotation_angle_index'], e['rotation_angle_index']);
    close('scan_score', g['scan_score'], e['scan_score'], _scoreTolerance);
    close('scan_threshold', g['scan_threshold'], e['scan_threshold'], 0);
    for (int i = 0; i < 4; i++) {
      close(
        'probabilities[$i]',
        g['probabilities'][i],
        e['probabilities'][i],
        _scoreTolerance,
      );
    }
  }

  if (exp.containsKey('document')) {
    final g = got['document'], e = exp['document'];
    exact('doc type', g['detected_document_type'], e['detected_document_type']);
    exact('doc side', g['document_side'], e['document_side']);
    final gd = g['detections'] as List, ed = e['detections'] as List;
    exact('detections', gd.length, ed.length);
    if (gd.length == ed.length) {
      for (int i = 0; i < gd.length; i++) {
        final a = gd[i], b = ed[i];
        exact('det[$i].class_id', a['class_id'], b['class_id']);
        close(
          'det[$i].confidence',
          a['confidence'],
          b['confidence'],
          _scoreTolerance,
        );
        for (final k in ['x1', 'y1', 'x2', 'y2']) {
          close('det[$i].$k', a['box'][k], b['box'][k], _boxTolerance);
        }
        exact('det[$i].mask.h', a['mask']['height'], b['mask']['height']);
        exact('det[$i].mask.w', a['mask']['width'], b['mask']['width']);
        if (a['mask']['height'] == b['mask']['height'] &&
            a['mask']['width'] == b['mask']['width']) {
          final ma = _decodeRle(a['mask']), mb = _decodeRle(b['mask']);
          int differing = 0;
          for (int p = 0; p < ma.length; p++) {
            if (ma[p] != mb[p]) differing++;
          }
          if (differing > _maskPixelTolerance) {
            diffs.add('det[$i].mask: $differing differing pixels');
          }
        }
      }
    }
  }

  if (exp.containsKey('iqa')) {
    final g = got['iqa'], e = exp['iqa'];
    close('nn_score', g['nn_score'], e['nn_score'], _iqaTolerance);
    close(
      'reference_interval',
      g['reference_interval'],
      e['reference_interval'],
      0,
    );
    close(
      'nn_score_threshold',
      g['nn_score_threshold'],
      e['nn_score_threshold'],
      0,
    );
    close(
      'reference_interval_threshold',
      g['reference_interval_threshold'],
      e['reference_interval_threshold'],
      0,
    );
  }
  return diffs;
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('veracity POI test set', (tester) async {
    expect(_testSetDir, isNotEmpty, reason: 'pass --dart-define=TESTSET_DIR');

    final pipeline = VeracityPipeline.fromBytes(
      orientationModel: await _asset('orientation_scan_model.tflite'),
      yoloModel: await _asset('yolo_seg.tflite'),
      iqaModel: await _asset('iqa.tflite'),
    );

    final expected =
        (json.decode(
                  utf8.decode(
                    await readTestSetFile(_testSetDir, 'expected.json'),
                  ),
                )
                as List)
            .cast<Map<String, dynamic>>();

    final failures = <String>[];
    final timings = <int>[];
    for (final entry in expected) {
      final file = entry['file'] as String;
      if (_filter.isNotEmpty && !_filter.split(',').any(file.contains)) {
        continue;
      }
      // PNG on purpose: start from these exact pixels. EXIF is ignored.
      final bgr = cv.imdecode(
        await readTestSetFile(_testSetDir, file),
        cv.IMREAD_COLOR | cv.IMREAD_IGNORE_ORIENTATION,
      );
      final rgb = cv.cvtColor(bgr, cv.COLOR_BGR2RGB);
      bgr.dispose();

      final watch = Stopwatch()..start();
      final trace = _traceDir.isEmpty ? null : <String, Object?>{};
      final result = pipeline.process(rgb, trace: trace);
      watch.stop();
      timings.add(watch.elapsedMilliseconds);
      rgb.dispose();

      final frame = result.toDocumentFrame(
        frameId: (entry['document_frame'] as Map)['frame_id'] as String,
        timestampMs: 0,
        processingTimeMs: watch.elapsedMicroseconds / 1000,
      );
      final diffs = _compare(
        // through JSON, as the frame is sent
        json.decode(json.encode(frame)) as Map<String, dynamic>,
        entry['document_frame'] as Map<String, dynamic>,
      );
      if (result.status.protoName != entry['expected_status']) {
        diffs.insert(
          0,
          'expected_status: ${result.status.protoName} != '
          '${entry['expected_status']} (${result.reason})',
        );
      }
      if ((result.rotationAngle ?? -1) != (entry['rotation_angle'] ?? -1)) {
        diffs.add(
          'rotation_angle: ${result.rotationAngle} != ${entry['rotation_angle']}',
        );
      }
      if (result.docType != entry['doc_type']) {
        diffs.add('doc_type: ${result.docType} != ${entry['doc_type']}');
      }
      if (trace != null) {
        final name = file.split('/').last.replaceAll('.png', '');
        final aligned = trace.remove('aligned_rgb') as Uint8List?;
        if (aligned != null) {
          File('$_traceDir/$name.aligned.rgb').writeAsBytesSync(aligned);
        }
        // ignore: avoid_print
        print('POI_TRACE $file $trace');
      }
      if (diffs.isNotEmpty) {
        failures.add('$file\n    ${diffs.join('\n    ')}');
      }
      // ignore: avoid_print
      print(
        'POI_FRAME ${diffs.isEmpty ? 'ok  ' : 'FAIL'} $file '
        '${result.status.protoName} ${watch.elapsedMilliseconds}ms',
      );
    }
    pipeline.dispose();

    timings.sort();
    // ignore: avoid_print
    print(
      'POI_SUMMARY frames=${expected.length} failed=${failures.length} '
      'median_ms=${timings[timings.length ~/ 2]} max_ms=${timings.last}',
    );
    for (final f in failures) {
      // ignore: avoid_print
      print('POI_DIFF $f');
    }
    expect(failures, isEmpty, reason: failures.join('\n'));
  }, timeout: const Timeout(Duration(minutes: 30)));
}
