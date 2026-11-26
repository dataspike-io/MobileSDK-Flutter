// Numeric helpers of the veracity client pipeline. Each one reproduces the
// exact Python / numpy behaviour the reference (pipeline_fused.py, ML-402)
// relies on: the port has to match the backend pixel for pixel.

import 'dart:typed_data';

/// Python `round()`: half to even ("banker's rounding").
int pyRound(double x) {
  final floor = x.floorToDouble();
  final diff = x - floor;
  final f = floor.toInt();
  if (diff > 0.5) return f + 1;
  if (diff < 0.5) return f;
  return f.isEven ? f : f + 1;
}

final Float32List _f32 = Float32List(1);

/// Rounds to float32, as numpy does for float32 arithmetic.
double f32(double v) {
  _f32[0] = v;
  return _f32[0];
}

/// Python slice `[start:stop]` over a sequence of [length]: negative indices
/// count from the end, everything is clamped, an inverted range is empty.
(int, int) pySlice(int start, int stop, int length) {
  int clamp(int v) {
    if (v < 0) v += length;
    if (v < 0) return 0;
    if (v > length) return length;
    return v;
  }

  final s = clamp(start);
  final e = clamp(stop);
  return (s, e < s ? s : e);
}

/// `np.argsort` on a short list (numpy sorts up to 16 items with a stable
/// insertion sort), ascending.
List<int> stableArgsort(List<num> values) {
  final idx = List<int>.generate(values.length, (i) => i);
  for (int i = 1; i < idx.length; i++) {
    final v = idx[i];
    int j = i - 1;
    while (j >= 0 && values[idx[j]] > values[v]) {
      idx[j + 1] = idx[j];
      j--;
    }
    idx[j + 1] = v;
  }
  return idx;
}

/// `np.quantile(values, q)` (linear interpolation) over 8-bit samples.
double quantileU8(Uint8List values, double q) {
  final sorted = Uint8List.fromList(values)..sort();
  final n = sorted.length;
  final virtual = q * (n - 1);
  final lo = virtual.floor();
  final gamma = virtual - lo;
  final a = sorted[lo].toDouble();
  final b = sorted[lo + 1 < n ? lo + 1 : lo].toDouble();
  final diff = b - a;
  // numpy _lerp
  return gamma >= 0.5 ? b - diff * (1 - gamma) : a + diff * gamma;
}

/// ultralytics `LetterBox(auto=True)` geometry for one image shape.
class LetterboxParams {
  final int newW;
  final int newH;
  final int top;
  final int bottom;
  final int left;
  final int right;

  const LetterboxParams(
    this.newW,
    this.newH,
    this.top,
    this.bottom,
    this.left,
    this.right,
  );

  int get height => newH + top + bottom;
  int get width => newW + left + right;

  factory LetterboxParams.of(
    int h,
    int w, {
    int newShape = 640,
    int stride = 32,
  }) {
    final rh = newShape / h;
    final rw = newShape / w;
    final r = rh < rw ? rh : rw;
    final newW = pyRound(w * r);
    final newH = pyRound(h * r);
    final dw = ((newShape - newW) % stride) / 2;
    final dh = ((newShape - newH) % stride) / 2;
    return LetterboxParams(
      newW,
      newH,
      pyRound(dh - 0.1),
      pyRound(dh + 0.1),
      pyRound(dw - 0.1),
      pyRound(dw + 0.1),
    );
  }
}

/// `FrameMask.rle`: lengths of alternating runs of 0 and 1 in row-major
/// order, starting with a run of zeros (0 when the mask starts with 1).
List<int> maskToRle(Uint8List mask) {
  final runs = <int>[];
  if (mask.isEmpty) return runs;
  int current = 0;
  int run = 0;
  for (int i = 0; i < mask.length; i++) {
    final v = mask[i] > 0 ? 1 : 0;
    if (v == current) {
      run++;
    } else {
      runs.add(run);
      current = v;
      run = 1;
    }
  }
  runs.add(run);
  return runs;
}
