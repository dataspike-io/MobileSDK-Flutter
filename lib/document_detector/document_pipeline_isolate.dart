// Runs the veracity client pipeline (ML-402) on camera frames in a
// background isolate, so that neither the pixel work nor the models block
// the UI isolate.

import 'dart:io' show Platform;
import 'dart:isolate';
import 'dart:math' as math;

import 'package:camera/camera.dart';
import 'package:flutter/services.dart';
import 'package:opencv_core/opencv.dart' as cv;

import 'poi_capture_session.dart';
import 'veracity_pipeline.dart';
import 'veracity_result.dart';

/// Frames are taken from the camera video stream, long side at most this:
/// the models do not gain from more, the OpenCV steps only get slower.
const int _maxLongSide = 1920;

/// The frame is sent as JPEG: a lossless PNG of a camera frame is several
/// megabytes. The pipeline runs on the decoded JPEG, so the predictions
/// describe exactly the pixels of the uploaded file.
const int _jpegQuality = 95;
const String _frameExt = 'jpg';

/// A raw camera frame and how to make it upright.
class DocumentCameraFrame {
  final Uint8List? bgra;
  final int bgraRowStride;
  final Uint8List? yPlane;
  final Uint8List? uPlane;
  final Uint8List? vPlane;
  final int yRowStride;
  final int uvRowStride;
  final int uvPixelStride;
  final int width;
  final int height;

  /// Clockwise rotation (0 / 90 / 180 / 270) that makes the frame upright.
  final int rotation;

  const DocumentCameraFrame._({
    required this.width,
    required this.height,
    required this.rotation,
    this.bgra,
    this.bgraRowStride = 0,
    this.yPlane,
    this.uPlane,
    this.vPlane,
    this.yRowStride = 0,
    this.uvRowStride = 0,
    this.uvPixelStride = 0,
  });

  /// An upright BGRA frame (the iOS camera format).
  factory DocumentCameraFrame.bgra({
    required Uint8List bytes,
    required int width,
    required int height,
    int? rowStride,
    int rotation = 0,
  }) => DocumentCameraFrame._(
    width: width,
    height: height,
    rotation: rotation,
    bgra: bytes,
    bgraRowStride: rowStride ?? width * 4,
  );

  /// [sensorOrientation] is the camera's; iOS delivers frames that are
  /// already upright for the locked portrait orientation.
  factory DocumentCameraFrame.fromCameraImage(
    CameraImage image, {
    required int sensorOrientation,
  }) {
    if (image.format.group == ImageFormatGroup.bgra8888) {
      final plane = image.planes[0];
      return DocumentCameraFrame._(
        width: image.width,
        height: image.height,
        rotation: 0,
        bgra: plane.bytes,
        bgraRowStride: plane.bytesPerRow,
      );
    }
    return DocumentCameraFrame._(
      width: image.width,
      height: image.height,
      rotation: sensorOrientation % 360,
      yPlane: image.planes[0].bytes,
      uPlane: image.planes[1].bytes,
      vPlane: image.planes[2].bytes,
      yRowStride: image.planes[0].bytesPerRow,
      uvRowStride: image.planes[1].bytesPerRow,
      uvPixelStride: image.planes[1].bytesPerPixel ?? 1,
    );
  }

  Map<String, dynamic> _toMessage() => {
    'width': width,
    'height': height,
    'rotation': rotation,
    if (bgra != null) ...{
      'bgra': TransferableTypedData.fromList([bgra!]),
      'bgraRowStride': bgraRowStride,
    } else ...{
      'yPlane': TransferableTypedData.fromList([yPlane!]),
      'uPlane': TransferableTypedData.fromList([uPlane!]),
      'vPlane': TransferableTypedData.fromList([vPlane!]),
      'yRowStride': yRowStride,
      'uvRowStride': uvRowStride,
      'uvPixelStride': uvPixelStride,
    },
  };
}

Uint8List _bytes(Object? transferable) =>
    (transferable as TransferableTypedData).materialize().asUint8List();

/// BGRA (iOS) -> RGB, downscaled so that the long side fits [_maxLongSide].
cv.Mat _bgraToRgb(Map<String, dynamic> m) {
  final width = m['width'] as int;
  final height = m['height'] as int;
  final stride = m['bgraRowStride'] as int;
  final bytes = _bytes(m['bgra']);

  final bgra = cv.Mat.zeros(height, width, cv.MatType.CV_8UC4);
  final data = bgra.data;
  if (stride == width * 4) {
    data.setRange(0, height * width * 4, bytes);
  } else {
    for (int y = 0; y < height; y++) {
      data.setRange(y * width * 4, (y + 1) * width * 4, bytes, y * stride);
    }
  }
  final rgb = cv.cvtColor(bgra, cv.COLOR_BGRA2RGB);
  bgra.dispose();

  final longSide = math.max(width, height);
  if (longSide <= _maxLongSide) return rgb;
  final scale = _maxLongSide / longSide;
  final resized = cv.resize(rgb, (
    (width * scale).round(),
    (height * scale).round(),
  ), interpolation: cv.INTER_AREA);
  rgb.dispose();
  return resized;
}

/// A strided camera plane as a compact [rows] x [cols] single-channel Mat.
cv.Mat _compactPlane(Uint8List bytes, int rowStride, int rows, int cols) {
  final mat = cv.Mat.zeros(rows, cols, cv.MatType.CV_8UC1);
  final data = mat.data;
  for (int r = 0; r < rows; r++) {
    final start = r * rowStride;
    if (start >= bytes.length) break;
    final end = math.min(start + cols, bytes.length);
    data.setRange(r * cols, r * cols + (end - start), bytes, start);
  }
  return mat;
}

/// A chroma plane (U or V) at half resolution as a compact Mat. Planes with
/// a pixel stride of 2 hold U and V interleaved: every other byte is taken.
cv.Mat _chromaPlane(
  Uint8List bytes,
  int rowStride,
  int pixelStride,
  int rows,
  int cols,
) {
  if (pixelStride == 1) return _compactPlane(bytes, rowStride, rows, cols);
  if (pixelStride == 2 && rowStride.isEven && rowStride ~/ 2 >= cols) {
    // the bytes as 2-channel pixels: channel 0 is the plane's own samples
    final view = cv.Mat.zeros(rows, rowStride ~/ 2, cv.MatType.CV_8UC2);
    view.data.setRange(0, math.min(bytes.length, rows * rowStride), bytes);
    final channel = cv.extractChannel(view, 0);
    view.dispose();
    final region = channel.region(cv.Rect(0, 0, cols, rows));
    final compact = region.clone();
    region.dispose();
    channel.dispose();
    return compact;
  }
  final mat = cv.Mat.zeros(rows, cols, cv.MatType.CV_8UC1);
  final data = mat.data;
  for (int r = 0; r < rows; r++) {
    for (int c = 0; c < cols; c++) {
      final i = r * rowStride + c * pixelStride;
      if (i < bytes.length) data[r * cols + c] = bytes[i];
    }
  }
  return mat;
}

/// YUV420 planes (Android) -> RGB, downscaled so that the long side fits
/// [_maxLongSide]. Native conversion with the full-range BT.601 matrix
/// (JFIF) that camera frames use: YCrCb -> RGB; chroma is repeated per pixel.
cv.Mat _yuvToRgb(Map<String, dynamic> m) {
  final width = m['width'] as int;
  final height = m['height'] as int;
  final yPlane = _bytes(m['yPlane']);
  final uPlane = _bytes(m['uPlane']);
  final vPlane = _bytes(m['vPlane']);
  final yRowStride = m['yRowStride'] as int;
  final uvRowStride = m['uvRowStride'] as int;
  final uvPixelStride = m['uvPixelStride'] as int;
  final chromaW = (width + 1) ~/ 2;
  final chromaH = (height + 1) ~/ 2;

  final y = _compactPlane(yPlane, yRowStride, height, width);
  final u = _chromaPlane(uPlane, uvRowStride, uvPixelStride, chromaH, chromaW);
  final v = _chromaPlane(vPlane, uvRowStride, uvPixelStride, chromaH, chromaW);
  final uFull = cv.resize(u, (width, height), interpolation: cv.INTER_NEAREST);
  final vFull = cv.resize(v, (width, height), interpolation: cv.INTER_NEAREST);
  u.dispose();
  v.dispose();
  final channels = cv.VecMat.fromList([y, vFull, uFull]); // Y, Cr (V), Cb (U)
  final ycrcb = cv.merge(channels);
  channels.dispose();
  y.dispose();
  uFull.dispose();
  vFull.dispose();
  final rgb = cv.cvtColor(ycrcb, cv.COLOR_YCrCb2RGB);
  ycrcb.dispose();

  final longSide = math.max(width, height);
  if (longSide <= _maxLongSide) return rgb;
  final scale = _maxLongSide / longSide;
  final resized = cv.resize(rgb, (
    (width * scale).round(),
    (height * scale).round(),
  ), interpolation: cv.INTER_AREA);
  rgb.dispose();
  return resized;
}

cv.Mat _upright(cv.Mat rgb, int rotation) {
  final code = switch (rotation) {
    90 => cv.ROTATE_90_CLOCKWISE,
    180 => cv.ROTATE_180,
    270 => cv.ROTATE_90_COUNTERCLOCKWISE,
    _ => null,
  };
  if (code == null) return rgb;
  final rotated = cv.rotate(rgb, code);
  rgb.dispose();
  return rotated;
}

/// Encodes the frame and returns the file together with the pixels a
/// decoder gets back from it: those are the frame the pipeline processes.
(Uint8List, cv.Mat) _encodeFrame(cv.Mat rgb) {
  final bgr = cv.cvtColor(rgb, cv.COLOR_RGB2BGR);
  final params = cv.VecI32.fromList([cv.IMWRITE_JPEG_QUALITY, _jpegQuality]);
  final (ok, encoded) = cv.imencode('.$_frameExt', bgr, params: params);
  params.dispose();
  bgr.dispose();
  if (!ok) throw StateError('Could not encode the frame');
  // EXIF is ignored (there is none): the file is the frame as processed
  final decodedBgr = cv.imdecode(
    encoded,
    cv.IMREAD_COLOR | cv.IMREAD_IGNORE_ORIENTATION,
  );
  final decoded = cv.cvtColor(decodedBgr, cv.COLOR_BGR2RGB);
  decodedBgr.dispose();
  return (encoded, decoded);
}

Map<String, dynamic> _evaluate(
  VeracityPipeline pipeline,
  Map<String, dynamic> message,
) {
  final watch = Stopwatch()..start();
  final raw = message.containsKey('bgra')
      ? _bgraToRgb(message)
      : _yuvToRgb(message);
  final upright = _upright(raw, message['rotation'] as int);
  final (file, frame) = _encodeFrame(upright);
  upright.dispose();

  final VeracityFrameResult result;
  try {
    result = pipeline.process(frame);
  } finally {
    frame.dispose();
  }
  watch.stop();

  return {
    'status': result.status.index,
    'nnScore': result.iqa?.nnScore,
    // frame_id and timestamp are set by the capture session
    'documentFrame': result.toDocumentFrame(
      frameId: '',
      timestampMs: 0,
      processingTimeMs: watch.elapsedMicroseconds / 1000,
    ),
    if (result.isOk) 'file': TransferableTypedData.fromList([file]),
  };
}

class _IsolateInit {
  final SendPort toMain;
  final Uint8List orientationModel;
  final Uint8List yoloModel;
  final Uint8List iqaModel;
  final int threads;

  _IsolateInit({
    required this.toMain,
    required this.orientationModel,
    required this.yoloModel,
    required this.iqaModel,
    required this.threads,
  });
}

void _isolateEntry(_IsolateInit init) async {
  final fromMain = ReceivePort();

  VeracityPipeline pipeline;
  try {
    pipeline = VeracityPipeline.fromBytes(
      orientationModel: init.orientationModel,
      yoloModel: init.yoloModel,
      iqaModel: init.iqaModel,
      threads: init.threads,
    );
  } catch (e) {
    init.toMain.send({'initError': e.toString()});
    fromMain.close();
    return;
  }
  init.toMain.send(fromMain.sendPort);

  await for (final msg in fromMain) {
    if (msg == 'dispose') {
      pipeline.dispose();
      fromMain.close();
      return;
    }
    final request = msg as Map<String, dynamic>;
    final replyPort = request['replyPort'] as SendPort;
    try {
      replyPort.send(_evaluate(pipeline, request));
    } catch (e) {
      replyPort.send({'error': e.toString()});
    }
  }
}

class DocumentPipelineIsolate {
  static const _assets = 'packages/dataspikemobilesdk/assets/ml';

  late final SendPort _toIsolate;
  late final Isolate _isolate;
  bool _disposed = false;

  static Future<DocumentPipelineIsolate> create() async {
    Future<Uint8List> asset(String name) async =>
        (await rootBundle.load('$_assets/$name')).buffer.asUint8List();

    final instance = DocumentPipelineIsolate();
    final fromIsolate = ReceivePort();
    instance._isolate = await Isolate.spawn(
      _isolateEntry,
      _IsolateInit(
        toMain: fromIsolate.sendPort,
        orientationModel: await asset('orientation_scan_model.tflite'),
        yoloModel: await asset('yolo_seg.tflite'),
        iqaModel: await asset('iqa.tflite'),
        // no more threads than performance cores
        threads: math.min(4, math.max(1, Platform.numberOfProcessors ~/ 2)),
      ),
    );

    final first = await fromIsolate.first;
    fromIsolate.close();
    if (first is Map && first.containsKey('initError')) {
      instance._isolate.kill();
      throw Exception('Document pipeline init failed: ${first['initError']}');
    }
    instance._toIsolate = first as SendPort;
    return instance;
  }

  /// Runs the pipeline on one camera frame.
  Future<PoiEvaluatedFrame> evaluate(DocumentCameraFrame frame) async {
    final replyPort = ReceivePort();
    _toIsolate.send({...frame._toMessage(), 'replyPort': replyPort.sendPort});
    final response = await replyPort.first as Map<String, dynamic>;
    replyPort.close();
    if (response.containsKey('error')) throw Exception(response['error']);

    final file = response['file'] as TransferableTypedData?;
    return PoiEvaluatedFrame(
      status: VeracityStatus.values[response['status'] as int],
      nnScore: response['nnScore'] as double?,
      fileBytes: file?.materialize().asUint8List(),
      ext: _frameExt,
      documentFrame: (response['documentFrame'] as Map).cast<String, dynamic>(),
    );
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    // the isolate frees the models and exits by itself
    _toIsolate.send('dispose');
  }
}
