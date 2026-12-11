import 'dart:math' as math;
import 'package:dataspikemobilesdk/face_detector/ml_processing/image/rgb_frame.dart';

/// Port of illumination_scores (analyze_selfies.py, production SelfieIQA):
/// the HSV value (max of R, G, B) of the face crop is scaled to ~100k pixels,
/// 32 px are cut off each side, and the shares of light and dark pixels are
/// counted.
class BrightnessChecker {
  /// A pixel is light if its value is above this.
  static const int lightValue = 230;

  /// A pixel is dark if its value is at or below this.
  static const int darkValue = 45;
  static const double highIlluminationThreshold = 0.59;
  static const double lowIlluminationThreshold = 0.4;

  static Map<String, double> check(RgbFrame face) {
    const expectedPixels = 1e5;
    final ratio = math.sqrt(expectedPixels / (face.width * face.height));
    final rsw = math.max(1, (face.width * ratio).round());
    final rsh = math.max(1, (face.height * ratio).round());

    const margin = 32;
    final x0 = math.min(margin, rsw ~/ 4);
    final y0 = math.min(margin, rsh ~/ 4);
    final x1 = math.max(x0 + 1, rsw - x0);
    final y1 = math.max(y0 + 1, rsh - y0);

    // cv2.resize(INTER_LINEAR) with fx = fy = ratio: the sampling step is
    // 1 / ratio, not source size / output size. The value is taken before
    // the interpolation, as in the reference.
    final xs = [for (int x = x0; x < x1; x++) _sample(x, ratio, face.width)];
    final rgb = face.rgb;
    int value(int x, int y) {
      final i = (y * face.width + x) * 3;
      return math.max(rgb[i], math.max(rgb[i + 1], rgb[i + 2]));
    }

    int light = 0;
    int dark = 0;
    int total = 0;
    for (int y = y0; y < y1; y++) {
      final (top, bottom, fy) = _sample(y, ratio, face.height);
      for (final (left, right, fx) in xs) {
        final tl = value(left, top);
        final bl = value(left, bottom);
        final upper = tl + (value(right, top) - tl) * fx;
        final lower = bl + (value(right, bottom) - bl) * fx;
        final v = (upper + (lower - upper) * fy).round();
        if (v > lightValue) light++;
        if (v <= darkValue) dark++;
        total++;
      }
    }

    if (total == 0) return {'brightRatio': 0, 'darkRatio': 0};
    return {'brightRatio': light / total, 'darkRatio': dark / total};
  }

  /// Source pixels and weight of output pixel [dst], edge-clamped.
  static (int, int, double) _sample(int dst, double ratio, int size) {
    final src = (dst + 0.5) / ratio - 0.5;
    var i = src.floor();
    var f = src - i;
    if (i < 0) {
      i = 0;
      f = 0;
    }
    if (i >= size - 1) return (size - 1, size - 1, 0);
    return (i, i + 1, f);
  }

  static bool isTooBright(Map<String, double> result) =>
      result['brightRatio']! > highIlluminationThreshold;

  static bool isTooDark(Map<String, double> result) =>
      result['darkRatio']! > lowIlluminationThreshold;
}
