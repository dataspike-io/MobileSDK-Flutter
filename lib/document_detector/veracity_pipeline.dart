// Client port of the first 4 steps veracity runs on every document image
// (ML-402, reference: pipeline_fused.py):
//   1. orientation model -> rotation angle and scan score, rotate upright
//   2. YOLOv8-seg        -> detections, document type; crop the document
//   3. alignment         -> perspective-warp the document to 700x500
//   4. IQA               -> blur score (NN) + empty document check
//
// Every function is a line-by-line port of the reference, quirks included:
// the result has to match the backend within the tolerances of the test set.
// Resizes, letterbox, rotation and alignment go through OpenCV 4.13 (the
// reference version; 4.14+ and 5.0 resize differently). Images are RGB and
// strictly 3-channel.

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:opencv_core/opencv.dart' as cv;

import 'mask_resize.dart';
import 'veracity_math.dart';
import 'veracity_models.dart';
import 'veracity_result.dart';

/// A frame the backend would reject at some step.
class _Reject implements Exception {
  final VeracityStatus status;
  final String message;
  final String? docType;
  final int? sidesNearBorder;

  _Reject(this.status, this.message, {this.docType, this.sidesNearBorder});
}

class _DocumentType {
  final String docType;
  final int sidesNearBorder;
  final List<Uint8List> masks;
  final List<List<double>> boxes;

  _DocumentType(this.docType, this.sidesNearBorder, this.masks, this.boxes);
}

class VeracityPipeline {
  /// Intermediate results of the frame being processed, for debugging the
  /// port against the reference; null when not requested.
  Map<String, Object?>? _trace;

  final OrientationScanModel _orientation;
  final YoloSegModel _yolo;
  final DocumentIqaModel _iqa;

  VeracityPipeline._(this._orientation, this._yolo, this._iqa);

  factory VeracityPipeline.fromBytes({
    required Uint8List orientationModel,
    required Uint8List yoloModel,
    required Uint8List iqaModel,
    int threads = 1,
  }) => VeracityPipeline._(
    OrientationScanModel(orientationModel, threads: threads),
    YoloSegModel(yoloModel, threads: threads),
    DocumentIqaModel(iqaModel, threads: threads),
  );

  void dispose() {
    _orientation.close();
    _yolo.close();
    _iqa.close();
  }

  /// Runs the 4 steps on one RGB frame (CV_8UC3). Never throws for a frame
  /// the backend would reject: the status says where the pipeline stopped.
  /// [checkLayout] / [checkScan] are off when the organization allows scans.
  VeracityFrameResult process(
    cv.Mat rgb, {
    bool checkLayout = true,
    bool checkScan = true,
    Map<String, Object?>? trace,
  }) {
    if (rgb.channels != 3) {
      throw ArgumentError('The frame must be 3-channel RGB');
    }
    _trace = trace;
    final frameWidth = rgb.cols;
    final frameHeight = rgb.rows;

    int? angle;
    List<double>? probabilities;
    double? scanScore;
    List<VeracityDetection>? detections;
    String? docType;
    int? sidesNearBorder;
    VeracityIqa? iqa;
    var status = VeracityStatus.ok;
    String? reason;

    cv.Mat? rotated;
    cv.Mat? aligned;
    try {
      // 1. orientation
      final orientation = _predictOrientation(rgb);
      angle = orientation.angle;
      probabilities = orientation.probabilities;
      scanScore = orientation.scanScore;
      if (checkScan && scanScore > VeracityConfig.scanThreshold) {
        // veracity rejects scans before running YOLO
        throw _Reject(VeracityStatus.scanProvided, 'Image is scan');
      }
      rotated = _rotate(rgb, angle);
      final image = rotated ?? rgb;

      // 2. YOLO detection + segmentation, crop
      final yolo = _predictYolo(image);
      detections = [
        for (int i = 0; i < yolo.count; i++)
          VeracityDetection(
            classId: yolo.classes[i],
            confidence: yolo.scores[i],
            x1: yolo.boxes[i * 4],
            y1: yolo.boxes[i * 4 + 1],
            x2: yolo.boxes[i * 4 + 2],
            y2: yolo.boxes[i * 4 + 3],
            mask: yolo.masks[i],
            maskHeight: yolo.maskHeight,
            maskWidth: yolo.maskWidth,
          ),
      ];
      final docs = _parseYoloResult(yolo);
      final document = _detectDocumentType(image, yolo, docs, checkLayout);
      docType = document.docType;
      sidesNearBorder = document.sidesNearBorder;

      // 3. alignment by the largest mask
      try {
        aligned = _cropAndAlign(image, docTypeGroupOf(docType), document);
      } on _Reject {
        rethrow;
      } catch (e) {
        // the backend wraps any alignment failure into AlignmentError
        throw _Reject(
          VeracityStatus.alignmentError,
          'Image alignment failed: $e',
        );
      }

      // 4. IQA
      _trace?['aligned_rgb'] = Uint8List.fromList(aligned.data);
      iqa = _predictIqa(aligned);
      if (iqa.poorQualityDetected && !iqa.emptyDocDetected) {
        // an empty (low-contrast) document is not rejected for quality
        status = VeracityStatus.poorQuality;
      }
    } on _Reject catch (e) {
      status = e.status;
      reason = e.message;
      docType ??= e.docType;
      sidesNearBorder ??= e.sidesNearBorder;
    } catch (e) {
      status = VeracityStatus.unknown;
      reason = e.toString();
    } finally {
      _trace = null;
      rotated?.dispose();
      aligned?.dispose();
    }

    return VeracityFrameResult(
      status: status,
      reason: reason,
      frameWidth: frameWidth,
      frameHeight: frameHeight,
      rotationAngle: angle,
      orientationProbabilities: probabilities,
      scanScore: scanScore,
      detections: detections,
      docType: docType,
      sidesNearBorder: sidesNearBorder,
      iqa: iqa,
    );
  }

  // ===========================================================================
  // Step 1. Orientation (orientation_scan_classifier.py)
  // ===========================================================================

  OrientationOutput _predictOrientation(cv.Mat rgb) {
    // INTER_AREA on purpose (antialiased, the closest cv2 mode to prod's
    // Pillow resize); INTER_LINEAR loses angle accuracy.
    final input = cv.resize(rgb, (
      OrientationScanModel.inputSize,
      OrientationScanModel.inputSize,
    ), interpolation: cv.INTER_AREA);
    try {
      return _orientation.run(input.data);
    } finally {
      input.dispose();
    }
  }

  /// Rotated copy, or null when the frame is already upright.
  cv.Mat? _rotate(cv.Mat image, int angle) => switch (angle) {
    90 => cv.rotate(image, cv.ROTATE_90_CLOCKWISE),
    180 => cv.rotate(image, cv.ROTATE_180),
    270 => cv.rotate(image, cv.ROTATE_90_COUNTERCLOCKWISE),
    _ => null,
  };

  // ===========================================================================
  // Step 2. YOLOv8-seg (ultralytics predict internals + yolo_document_detector.py)
  // ===========================================================================

  YoloOutput _predictYolo(cv.Mat image) {
    final p = LetterboxParams.of(
      image.rows,
      image.cols,
      newShape: VeracityConfig.yoloImageSize,
      stride: VeracityConfig.yoloStride,
    );
    cv.Mat? resized;
    if (image.cols != p.newW || image.rows != p.newH) {
      resized = cv.resize(image, (
        p.newW,
        p.newH,
      ), interpolation: cv.INTER_LINEAR);
    }
    final pad = VeracityConfig.yoloPadValue.toDouble();
    final input = cv.copyMakeBorder(
      resized ?? image,
      p.top,
      p.bottom,
      p.left,
      p.right,
      cv.BORDER_CONSTANT,
      value: cv.Scalar(pad, pad, pad, 0),
    );
    try {
      return _yolo.run(
        input.data,
        input.rows,
        input.cols,
        image.rows,
        image.cols,
      );
    } finally {
      resized?.dispose();
      input.dispose();
    }
  }

  /// YOLODocumentDetector.get_yolo_result (empty check) + parse_yolo_result:
  /// indices of the document detections.
  List<int> _parseYoloResult(YoloOutput yolo) {
    if (yolo.count == 0) {
      throw _Reject(VeracityStatus.documentNotFound, 'Document not found');
    }
    var docs = [
      for (int i = 0; i < yolo.count; i++)
        if (yolo.classes[i] != VeracityConfig.faceClassId) i,
    ];

    // One document detected as both id and driver license: prod keeps the
    // most confident detection.
    // NB: prod takes argmax over ALL detections (faces included) and indexes
    // the face-filtered arrays with it.
    const groups = [
      'driver_license',
      'driver_license',
      'passport',
      'id_card',
      'id_card',
      'face',
    ];
    if ({for (final i in docs) groups[yolo.classes[i]]}.length > 1) {
      int index = 0;
      for (int i = 1; i < yolo.count; i++) {
        if (yolo.scores[i] > yolo.scores[index]) index = i;
      }
      if (index >= docs.length) {
        // prod raises IndexError here
        throw _Reject(
          VeracityStatus.unknown,
          'Most confident detection is a face',
        );
      }
      docs = [docs[index]];
    }

    if (docs.isEmpty) {
      throw _Reject(VeracityStatus.documentNotFound, 'Document not found');
    }
    return docs;
  }

  /// yolo_document_detector.scale_image: masks from the letterboxed
  /// resolution to the image resolution. The masks are resized together as
  /// one multi-channel image, as prod does.
  List<Uint8List> _scaleMasks(
    List<Uint8List> masks,
    int maskH,
    int maskW,
    int imageH,
    int imageW,
  ) {
    if (maskH == imageH && maskW == imageW) return masks;
    final n = masks.length;
    final gain = math.min(maskH / imageH, maskW / imageW);
    final padX = (maskW - imageW * gain) / 2;
    final padY = (maskH - imageH * gain) / 2;
    final (top, bottom) = pySlice(
      pyRound(padY - 0.1),
      pyRound(maskH - padY + 0.1),
      maskH,
    );
    final (left, right) = pySlice(
      pyRound(padX - 0.1),
      pyRound(maskW - padX + 0.1),
      maskW,
    );
    final cropH = bottom - top;
    final cropW = right - left;

    if (n == 1) {
      // A single mask goes through OpenCV's single-channel kernel, which iOS
      // builds lack: use the bit-exact port (see mask_resize.dart).
      final crop = Uint8List(cropH * cropW);
      for (int y = 0; y < cropH; y++) {
        final s = (y + top) * maskW + left;
        crop.setRange(y * cropW, (y + 1) * cropW, masks[0], s);
      }
      final scaled = resizeMaskLinear(crop, cropH, cropW, imageH, imageW);
      if (scaled != null) return [scaled];
    }

    final src = cv.Mat.zeros(cropH, cropW, cv.MatType.CV_8UC(n));
    final srcData = src.data;
    for (int c = 0; c < n; c++) {
      final mask = masks[c];
      for (int y = 0; y < cropH; y++) {
        int s = (y + top) * maskW + left;
        int d = y * cropW * n + c;
        for (int x = 0; x < cropW; x++, s++, d += n) {
          srcData[d] = mask[s];
        }
      }
    }
    final dst = cv.resize(src, (imageW, imageH));
    final dstData = dst.data;
    final size = imageH * imageW;
    final out = List.generate(n, (_) => Uint8List(size));
    for (int c = 0; c < n; c++) {
      final mask = out[c];
      for (int i = 0, s = c; i < size; i++, s += n) {
        mask[i] = dstData[s];
      }
    }
    src.dispose();
    dst.dispose();
    return out;
  }

  /// common/utils/cv_utils.has_neighboring_trues
  bool _hasNeighboringTrues(List<List<bool>> rows) => rows.any(
    (r) => [
      for (int i = 0; i < r.length - 1; i++) r[i] && r[i + 1],
    ].contains(true),
  );

  /// YOLODocumentDetector.detect_document_type
  _DocumentType _detectDocumentType(
    cv.Mat image,
    YoloOutput yolo,
    List<int> docs,
    bool raiseExceptions,
  ) {
    final imageH = image.rows;
    final imageW = image.cols;
    var boxes = [
      for (final i in docs)
        [for (int k = 0; k < 4; k++) yolo.boxes[i * 4 + k].toDouble()],
    ];
    var masks = _scaleMasks(
      [for (final i in docs) yolo.masks[i]],
      yolo.maskHeight,
      yolo.maskWidth,
      imageH,
      imageW,
    );
    final areas = [for (final m in masks) m.fold<int>(0, (a, b) => a + b)];
    int indexMask = 0;
    for (int i = 1; i < areas.length; i++) {
      if (areas[i] > areas[indexMask]) indexMask = i;
    }

    List<List<double>> corners;
    // Full passport can be detected as 2 masks (upper and bottom page): keep
    // both and add their union
    if (masks.length == 2 &&
        areas.reduce(math.min) / areas.reduce(math.max) >= 0.7) {
      corners = [for (final b in boxes) List.of(b)];
      boxes = [
        ...boxes,
        [
          math.min(boxes[0][0], boxes[1][0]),
          math.min(boxes[0][1], boxes[1][1]),
          math.max(boxes[0][2], boxes[1][2]),
          math.max(boxes[0][3], boxes[1][3]),
        ],
      ];
      final union = Uint8List(masks[0].length);
      for (int i = 0; i < union.length; i++) {
        union[i] = math.max(masks[0][i], masks[1][i]);
      }
      masks = [...masks, union];
    } else {
      corners = [List.of(boxes[indexMask])];
    }

    for (final c in corners) {
      c[2] = f32(imageW - c[2]);
      c[3] = f32(imageH - c[3]);
    }
    final near = [
      for (final c in corners)
        [for (final v in c) v <= VeracityConfig.layoutBorderPx],
    ];
    // number of box sides within 4 px of the image border
    final sidesNearBorder = near.expand((r) => r).where((v) => v).length;

    final docType = VeracityConfig.yoloNames[yolo.classes[docs[indexMask]]];
    if (raiseExceptions) {
      if (sidesNearBorder > 0 && docType != 'passport') {
        throw _Reject(
          VeracityStatus.incorrectLayout,
          'Incorrect layout: document touches the image border',
          docType: docType,
          sidesNearBorder: sidesNearBorder,
        );
      }
      if (sidesNearBorder > 0 &&
          !_hasNeighboringTrues(near) &&
          docType == 'passport') {
        throw _Reject(
          VeracityStatus.incorrectLayout,
          'Incorrect layout: passport touches the image border',
          docType: docType,
          sidesNearBorder: sidesNearBorder,
        );
      }
    }
    return _DocumentType(docType, sidesNearBorder, masks, boxes);
  }

  /// common/utils/cv_utils.find_bboxes_inside_largest: the largest box first,
  /// then the boxes at least 40% inside it. Returns their indices.
  List<int> _findBoxesInsideLargest(List<List<double>> boxes) {
    int? largest;
    double maxArea = 0;
    for (int i = 0; i < boxes.length; i++) {
      final b = boxes[i];
      final area = f32(f32(b[2] - b[0]) * f32(b[3] - b[1]));
      if (area > maxArea) {
        largest = i;
        maxArea = area;
      }
    }
    if (largest == null) throw StateError('No box with a positive area');
    final l = boxes[largest];
    final indices = [largest];
    for (int i = 0; i < boxes.length; i++) {
      if (i == largest) continue;
      final b = boxes[i];
      final intersect = f32(
        math.max(0.0, f32(math.min(b[2], l[2]) - math.max(b[0], l[0]))) *
            math.max(0.0, f32(math.min(b[3], l[3]) - math.max(b[1], l[1]))),
      );
      if (f32(intersect / maxArea) >= 0.4) indices.add(i);
    }
    return indices;
  }

  /// YOLODocumentDetector.crop_image + the largest mask of the crop, then
  /// alignment.align_image.
  cv.Mat _cropAndAlign(cv.Mat image, String docTypeGroup, _DocumentType doc) {
    final indices = _findBoxesInsideLargest(doc.boxes);
    final boxes = [for (final i in indices) doc.boxes[i]];
    final masks = [for (final i in indices) doc.masks[i]];
    final xMin = boxes[0][0];
    final xMax = boxes[0][2];
    final yMax = boxes[0][3];
    num yMin = boxes[0][1];
    final width = f32(xMax - xMin);
    final height = f32(yMax - yMin);

    if (docTypeGroup == 'passport') {
      if (boxes.length == 2) {
        final insideYMin = boxes[1][1];
        final insideYMax = boxes[1][3];
        if ((yMax - insideYMax).abs() > (yMin - insideYMin).abs()) {
          // inside box is the upper page
          yMin = insideYMax.truncate();
        } else {
          yMin = insideYMin.truncate();
        }
      } else if (boxes.length == 3) {
        // bottom page holds the text data
        final bottom = boxes[1][3] <= boxes[2][3] ? 2 : 1;
        yMin = boxes[bottom][1].truncate();
      } else if (!(boxes.length == 1 && width > height)) {
        yMin = f32(yMax - f32(width / f32(1.4))).truncate();
      }
    }

    final (y0, y1) = pySlice(
      yMin.truncate(),
      f32(yMax + 1).truncate(),
      image.rows,
    );
    final (x0, x1) = pySlice(
      xMin.truncate(),
      f32(xMax + 1).truncate(),
      image.cols,
    );
    final cropH = y1 - y0;
    final cropW = x1 - x0;
    if (cropH == 0 || cropW == 0) {
      throw _Reject(VeracityStatus.alignmentError, 'Empty document crop');
    }

    // the largest mask inside the crop
    Uint8List? best;
    int bestArea = -1;
    for (final mask in masks) {
      final cropped = Uint8List(cropH * cropW);
      int area = 0;
      for (int y = 0; y < cropH; y++) {
        final s = (y + y0) * image.cols + x0;
        cropped.setRange(y * cropW, (y + 1) * cropW, mask, s);
        for (int x = 0; x < cropW; x++) {
          area += mask[s + x];
        }
      }
      if (area > bestArea) {
        best = cropped;
        bestArea = area;
      }
    }

    final maskMat = cv.Mat.zeros(cropH, cropW, cv.MatType.CV_8UC1);
    maskMat.data.setAll(0, best!);
    final region = image.region(cv.Rect(x0, y0, cropW, cropH));
    final cropped = region.clone();
    try {
      _trace?['crop'] = [x0, y0, cropW, cropH];
      _trace?['mask_area'] = bestArea;
      return _alignImage(cropped, maskMat);
    } finally {
      maskMat.dispose();
      region.dispose();
      cropped.dispose();
    }
  }

  // ===========================================================================
  // Step 3. Alignment (common/utils/alignment.py, common/utils/cv_utils.py)
  // ===========================================================================

  /// alignment.simplify_contour: binary search of the approxPolyDP epsilon
  /// for exactly 4 points; the contour itself when the search fails.
  cv.VecPoint _simplifyContour(cv.VecPoint contour) {
    double lb = 0;
    double ub = 1;
    for (int i = 0; i < 20; i++) {
      final k = (lb + ub) / 2;
      final approx = cv.approxPolyDP(
        contour,
        k * cv.arcLength(contour, true),
        true,
      );
      if (approx.length > 4) {
        lb = k;
      } else if (approx.length < 4) {
        ub = k;
      } else {
        return approx;
      }
    }
    return contour;
  }

  /// cv_utils.line_intersection(return_angle=False); null for parallel lines.
  (double, double)? _lineIntersection(List<int> l1, List<int> l2) {
    final xdiff = (l1[0] - l1[2], l2[0] - l2[2]);
    final ydiff = (l1[1] - l1[3], l2[1] - l2[3]);
    int det((int, int) a, (int, int) b) => a.$1 * b.$2 - a.$2 * b.$1;
    final div = det(xdiff, ydiff);
    if (div == 0) return null;
    final d = (
      det((l1[0], l1[1]), (l1[2], l1[3])),
      det((l2[0], l2[1]), (l2[2], l2[3])),
    );
    return (det(d, xdiff) / div, det(d, ydiff) / div);
  }

  /// One corner is cut off (e.g. by the image border): rebuilds it as the
  /// intersection of the adjacent sides. Port of the 5-corner branch of
  /// alignment.align_image, with its numpy indexing.
  List<List<double>> _rebuildFifthCorner(List<List<int>> pts) {
    final orderX = stableArgsort([for (final p in pts) p[0]]);
    final orderY = stableArgsort([for (final p in pts) p[1]]);
    final xMin = [orderX[0], orderX[1]];
    final xMax = [orderX[3], orderX[4]];
    final yMinIdx = [orderY[0], orderY[1]];
    final yMaxIdx = [orderY[3], orderY[4]];
    final remaining = [
      for (int i = 0; i < 5; i++)
        if (!xMin.contains(i) && !xMax.contains(i)) i,
    ].first;
    final extraX = pts[remaining][0];
    final extraY = pts[remaining][1];

    int argBy(List<int> side, bool max) {
      int best = 0;
      for (int i = 1; i < side.length; i++) {
        final v = pts[side[i]][1];
        final b = pts[side[best]][1];
        if (max ? v > b : v < b) best = i;
      }
      return side[best];
    }

    final bool leftSide =
        (extraX - pts[xMin[0]][0]).abs() < (pts[xMax[1]][0] - extraX).abs();
    final side = leftSide ? xMin : xMax;
    final yUpper = math.min(pts[side[0]][1], pts[side[1]][1]);
    final yLower = math.max(pts[side[0]][1], pts[side[1]][1]);
    final closerToUpper = (extraY - yUpper).abs() < (extraY - yLower).abs();
    // prod quirk: on the right side "closer to the upper corner" means bottom
    final up = leftSide ? closerToUpper : !closerToUpper;

    final ySide = up ? yMinIdx : yMaxIdx;
    final dropIndex = argBy(side, !up);

    final line1 = [...pts[side[0]], ...pts[side[1]]];
    final line2 = [...pts[ySide[0]], ...pts[ySide[1]]];
    final intersection = _lineIntersection(line1, line2);
    if (intersection == null) {
      throw StateError('Could not rebuild the fifth corner');
    }
    final newCorner = [
      intersection.$1.truncateToDouble(),
      math.max(intersection.$2, 0.0).truncateToDouble(),
    ];
    return [
      for (int i = 0; i < 5; i++)
        if (i != dropIndex && i != remaining)
          [pts[i][0].toDouble(), pts[i][1].toDouble()],
      newCorner,
    ];
  }

  /// cv_utils.order_points: [tr, br, bl, tl].
  List<List<double>> _orderPoints(List<List<double>> points) {
    final byX = stableArgsort([for (final p in points) p[0]]);
    final xSorted = [for (final i in byX) points[i]];
    var leftMost = xSorted.sublist(0, 2);
    final rightMost = xSorted.sublist(2);
    final byY = stableArgsort([for (final p in leftMost) p[1]]);
    leftMost = [for (final i in byY) leftMost[i]];
    final tl = leftMost[0];
    final bl = leftMost[1];
    final d = [
      for (final p in rightMost)
        math.sqrt(
          (p[0] - tl[0]) * (p[0] - tl[0]) + (p[1] - tl[1]) * (p[1] - tl[1]),
        ),
    ];
    final byD = stableArgsort(d).reversed.toList();
    final br = rightMost[byD[0]];
    final tr = rightMost[byD[1]];
    return [tr, br, bl, tl];
  }

  /// alignment.align_image with prod defaults.
  cv.Mat _alignImage(cv.Mat image, cv.Mat mask) {
    final kernel = cv.Mat.ones(5, 5, cv.MatType.CV_8UC1);
    final dilated = cv.dilate(mask, kernel, iterations: 2);
    final (contours, hierarchy) = cv.findContours(
      dilated,
      cv.RETR_EXTERNAL,
      cv.CHAIN_APPROX_SIMPLE,
    );
    kernel.dispose();
    dilated.dispose();
    hierarchy.dispose();
    if (contours.isEmpty) {
      throw StateError('No contours in the document mask');
    }
    int longest = 0;
    for (int i = 1; i < contours.length; i++) {
      if (contours[i].length > contours[longest].length) longest = i;
    }
    final hullMat = cv.convexHull(contours[longest]);
    final hull = cv.VecPoint.fromMat(hullMat);
    hullMat.dispose();
    var approx = cv.approxPolyDP(hull, 0.01 * cv.arcLength(hull, true), true);
    if (approx.length != 4) {
      approx = _simplifyContour(hull);
    }

    final pts = [
      for (int i = 0; i < approx.length; i++) [approx[i].x, approx[i].y],
    ];
    final List<List<double>> corners;
    if (pts.length == 5) {
      try {
        corners = _rebuildFifthCorner(pts);
      } catch (_) {
        throw _Reject(
          VeracityStatus.alignmentError,
          'Could not rebuild the fifth corner',
        );
      }
    } else if (pts.length == 4) {
      corners = [
        for (final p in pts) [p[0].toDouble(), p[1].toDouble()],
      ];
    } else {
      throw _Reject(
        VeracityStatus.alignmentError,
        'Could not align image: ${pts.length} corners found',
      );
    }

    const w = VeracityConfig.alignedWidth;
    const h = VeracityConfig.alignedHeight;
    final ordered = _orderPoints(corners).reversed.toList();
    _trace?['hull'] = hull.length;
    _trace?['corners'] = pts;
    _trace?['ordered'] = ordered;
    final src = cv.VecPoint2f.fromList([
      for (final p in ordered) cv.Point2f(p[0], p[1]),
    ]);
    final dst = cv.VecPoint2f.fromList([
      cv.Point2f(0, 0),
      cv.Point2f(0, h.toDouble()),
      cv.Point2f(w.toDouble(), h.toDouble()),
      cv.Point2f(w.toDouble(), 0),
    ]);
    final matrix = cv.getPerspectiveTransform2f(src, dst);
    try {
      return cv.warpPerspective(image, matrix, (w, h));
    } finally {
      matrix.dispose();
      src.dispose();
      dst.dispose();
    }
  }

  // ===========================================================================
  // Step 4. IQA (docs_image_quality_assessment.py)
  // ===========================================================================

  /// DocsIQA.get_reference_interval: width of the [5%, 99%] gray-level
  /// interval; small for empty documents.
  double _referenceInterval(cv.Mat alignedRgb) {
    final gray = cv.cvtColor(alignedRgb, cv.COLOR_RGB2GRAY);
    final ratio = math.sqrt(1e5 / (gray.rows * gray.cols));
    final small = cv.resize(gray, (0, 0), fx: ratio, fy: ratio);
    final (y0, y1) = pySlice(24, -24, small.rows);
    final (x0, x1) = pySlice(24, -24, small.cols);
    final data = small.data;
    final values = Uint8List((y1 - y0) * (x1 - x0));
    int o = 0;
    for (int y = y0; y < y1; y++) {
      for (int x = x0; x < x1; x++) {
        values[o++] = data[y * small.cols + x];
      }
    }
    gray.dispose();
    small.dispose();
    return quantileU8(values, 0.99) - quantileU8(values, 0.05);
  }

  /// DocsIQA.check_doc (the normalization is inside the model).
  VeracityIqa _predictIqa(cv.Mat alignedRgb) {
    final input = cv.resize(alignedRgb, (
      DocumentIqaModel.inputWidth,
      DocumentIqaModel.inputHeight,
    ), interpolation: cv.INTER_LINEAR);
    try {
      final nnScore = _iqa.run(input.data);
      return VeracityIqa(nnScore, _referenceInterval(alignedRgb));
    } finally {
      input.dispose();
    }
  }
}
