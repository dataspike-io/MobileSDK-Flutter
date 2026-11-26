// TFLite models of the veracity client pipeline (ML-402). All three take
// NHWC uint8 RGB and return final values: normalization and post-processing
// are inside the graphs.

import 'dart:typed_data';

import 'package:tflite_flutter/tflite_flutter.dart';

Interpreter _createInterpreter(Uint8List model, int threads) =>
    Interpreter.fromBuffer(
      model,
      options: InterpreterOptions()..threads = threads,
    );

int _elements(List<int> shape) => shape.fold(1, (a, b) => a * b);

Float32List _floats(Tensor t) =>
    Uint8List.fromList(t.data).buffer.asFloat32List();

Int32List _ints(Tensor t) => Uint8List.fromList(t.data).buffer.asInt32List();

class OrientationOutput {
  /// 0 / 90 / 180 / 270: clockwise rotation that makes the frame upright.
  final int angle;
  final List<double> probabilities;
  final double scanScore;

  const OrientationOutput(this.angle, this.probabilities, this.scanScore);
}

/// `orientation_scan_model.tflite`: input (1, 224, 224, 3) uint8.
class OrientationScanModel {
  static const int inputSize = 224;

  final Interpreter _interpreter;

  OrientationScanModel(Uint8List model, {int threads = 1})
    : _interpreter = _createInterpreter(model, threads) {
    _interpreter.allocateTensors();
  }

  OrientationOutput run(Uint8List rgb224) {
    _interpreter.getInputTensor(0).data = rgb224;
    _interpreter.invoke();

    int? angle;
    List<double>? probabilities;
    double? scanScore;
    // Outputs are told apart by type and size: angle is an int scalar,
    // probabilities 4 floats, scan_score a float scalar.
    for (final t in _interpreter.getOutputTensors()) {
      final n = _elements(t.shape);
      if (t.type == TensorType.int32) {
        angle = _ints(t)[0];
      } else if (t.type == TensorType.float32 && n == 4) {
        probabilities = _floats(t).map((v) => v.toDouble()).toList();
      } else if (t.type == TensorType.float32 && n == 1) {
        scanScore = _floats(t)[0];
      }
    }
    if (angle == null || probabilities == null || scanScore == null) {
      throw StateError('Unexpected outputs of the orientation model');
    }
    return OrientationOutput(angle, probabilities, scanScore);
  }

  void close() => _interpreter.close();
}

/// Valid YOLO detections, ordered by descending score.
class YoloOutput {
  final int count;

  /// xyxy in pixels of the (rotated) frame, 4 values per detection.
  final Float32List boxes;
  final Float32List scores;
  final Int32List classes;

  /// {0, 1} masks at the letterboxed input resolution, one per detection.
  final List<Uint8List> masks;
  final int maskHeight;
  final int maskWidth;

  const YoloOutput({
    required this.count,
    required this.boxes,
    required this.scores,
    required this.classes,
    required this.masks,
    required this.maskHeight,
    required this.maskWidth,
  });
}

/// `yolo_seg.tflite`: inputs `image` (1, H, W, 3) uint8 with dynamic H / W and
/// `orig_hw` (2,) float32; at most 8 detections, only the `valid` slots count.
class YoloSegModel {
  final Interpreter _interpreter;
  late final int _imageIndex;
  late final int _origHwIndex;
  int _height = -1;
  int _width = -1;

  YoloSegModel(Uint8List model, {int threads = 1})
    : _interpreter = _createInterpreter(model, threads) {
    final inputs = _interpreter.getInputTensors();
    _imageIndex = inputs.indexWhere((t) => t.type == TensorType.uint8);
    _origHwIndex = inputs.indexWhere((t) => t.type == TensorType.float32);
    if (_imageIndex < 0 || _origHwIndex < 0) {
      throw StateError('Unexpected inputs of the YOLO model');
    }
  }

  /// [letterboxRgb]: (height, width, 3) letterboxed frame; [origHeight] /
  /// [origWidth]: size of the frame before the letterbox.
  YoloOutput run(
    Uint8List letterboxRgb,
    int height,
    int width,
    int origHeight,
    int origWidth,
  ) {
    if (height != _height || width != _width) {
      // Once per frame shape, i.e. once for a camera with a fixed resolution.
      _interpreter.resizeInputTensor(_imageIndex, [1, height, width, 3]);
      _interpreter.allocateTensors();
      _height = height;
      _width = width;
    }
    _interpreter.getInputTensor(_imageIndex).data = letterboxRgb;
    _interpreter.getInputTensor(_origHwIndex).data = Float32List.fromList([
      origHeight.toDouble(),
      origWidth.toDouble(),
    ]).buffer.asUint8List();
    _interpreter.invoke();

    Float32List? boxes;
    Float32List? scores;
    Int32List? classes;
    Uint8List? masks;
    Uint8List? valid;
    for (final t in _interpreter.getOutputTensors()) {
      switch (t.type) {
        case TensorType.boolean:
          valid = Uint8List.fromList(t.data);
        case TensorType.int32:
          classes = _ints(t);
        case TensorType.uint8:
          masks = Uint8List.fromList(t.data);
        case TensorType.float32:
          if (t.shape.length == 2) {
            boxes = _floats(t);
          } else {
            scores = _floats(t);
          }
        default:
          break;
      }
    }
    if (boxes == null ||
        scores == null ||
        classes == null ||
        masks == null ||
        valid == null) {
      throw StateError('Unexpected outputs of the YOLO model');
    }

    final slots = valid.length;
    final maskSize = height * width;
    if (masks.length != slots * maskSize) {
      throw StateError('Unexpected mask size of the YOLO model');
    }
    final keep = [
      for (int i = 0; i < slots; i++)
        if (valid[i] != 0) i,
    ];
    return YoloOutput(
      count: keep.length,
      boxes: Float32List.fromList([
        for (final i in keep) ...boxes.sublist(i * 4, i * 4 + 4),
      ]),
      scores: Float32List.fromList([for (final i in keep) scores[i]]),
      classes: Int32List.fromList([for (final i in keep) classes[i]]),
      masks: [
        for (final i in keep)
          Uint8List.sublistView(masks, i * maskSize, (i + 1) * maskSize),
      ],
      maskHeight: height,
      maskWidth: width,
    );
  }

  void close() => _interpreter.close();
}

/// `iqa.tflite` (GhostNet-100): input (1, 336, 470, 3) uint8, output the
/// probability of poor quality.
class DocumentIqaModel {
  static const int inputHeight = 336;
  static const int inputWidth = 470;

  final Interpreter _interpreter;

  DocumentIqaModel(Uint8List model, {int threads = 1})
    : _interpreter = _createInterpreter(model, threads) {
    _interpreter.allocateTensors();
  }

  double run(Uint8List rgb) {
    _interpreter.getInputTensor(0).data = rgb;
    _interpreter.invoke();
    return _floats(_interpreter.getOutputTensor(0))[0];
  }

  void close() => _interpreter.close();
}
