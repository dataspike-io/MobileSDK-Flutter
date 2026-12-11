// Bilinear resize of a single-channel uint8 mask, bit-exact with what the
// reference (cv2.resize, INTER_LINEAR) produces on arm64 builds of OpenCV.
//
// Why it exists: OpenCV's arm64 builds (the Python wheels the ML team used,
// Android) resize 8-bit single-channel images with a dedicated 7-bit
// fixed-point kernel; the iOS build of opencv_core (DartCvIOS) does not have
// it and falls back to the generic kernel, which moves mask edges by one
// pixel. That shifts the document corners, the perspective warp and finally
// the IQA score (ML-402). Reimplementing the kernel here makes the result
// independent of the OpenCV build.
//
// The kernel was reverse engineered from cv2.resize and verified against it:
// exact on every single-channel mask of the 72-frame test set and on random
// up-scales (see test/mask_resize_test.dart for fixtures).

import 'dart:typed_data';

import 'veracity_math.dart';

/// Resizes [src] (h x w, row-major) to [dh] x [dw] for the size combinations
/// the dedicated OpenCV kernel handles: enlarging (or keeping) both sides, and
/// shrinking both sides exactly by 2. For every other combination OpenCV uses
/// its generic kernel, which is the same on every platform, and this returns
/// null so that the caller uses cv.resize.
Uint8List? resizeMaskLinear(Uint8List src, int h, int w, int dh, int dw) {
  if (dh == h && dw == w) return Uint8List.fromList(src);
  if (h == 2 * dh && w == 2 * dw) return _halve(src, dh, dw, w);
  if (dh < h || dw < w) return null;
  if (dh == 2 * h && dw == 2 * w) return _double(src, h, w);
  return _general(src, h, w, dh, dw);
}

/// Exact 2x down-scale: average of 2x2 blocks, rounded.
Uint8List _halve(Uint8List src, int dh, int dw, int w) {
  final out = Uint8List(dh * dw);
  for (int y = 0; y < dh; y++) {
    final r0 = 2 * y * w;
    final r1 = r0 + w;
    for (int x = 0; x < dw; x++) {
      final i = 2 * x;
      out[y * dw + x] =
          (src[r0 + i] + src[r0 + i + 1] + src[r1 + i] + src[r1 + i + 1] + 2) >>
          2;
    }
  }
  return out;
}

/// Exact 2x up-scale: weights 3/4 and 1/4 per axis, one rounding at the end,
/// the border pixel is replicated.
Uint8List _double(Uint8List src, int h, int w) {
  final dw = 2 * w;
  final out = Uint8List(4 * h * w);
  final vy = Int32List(w);
  for (int y = 0; y < 2 * h; y++) {
    final ys = y >> 1;
    final ny = (y & 1) == 0
        ? (ys - 1 < 0 ? 0 : ys - 1)
        : (ys + 1 >= h ? h - 1 : ys + 1);
    final a = ys * w;
    final b = ny * w;
    for (int x = 0; x < w; x++) {
      vy[x] = 3 * src[a + x] + src[b + x];
    }
    for (int x = 0; x < dw; x++) {
      final xs = x >> 1;
      final nx = (x & 1) == 0
          ? (xs - 1 < 0 ? 0 : xs - 1)
          : (xs + 1 >= w ? w - 1 : xs + 1);
      out[y * dw + x] = (3 * vy[xs] + vy[nx] + 8) >> 4;
    }
  }
  return out;
}

class _Taps {
  final Int32List i0;
  final Int32List i1;
  final Int32List a0;
  final Int32List a1;
  _Taps(int n)
    : i0 = Int32List(n),
      i1 = Int32List(n),
      a0 = Int32List(n),
      a1 = Int32List(n);
}

/// Source taps and 7-bit weights of every destination index, computed in
/// float32 as the reference does.
_Taps _taps(int ssize, int dsize) {
  final taps = _Taps(dsize);
  final scale = f32(f32(ssize.toDouble()) / f32(dsize.toDouble()));
  for (int d = 0; d < dsize; d++) {
    // one rounding: the reference computes it with a fused multiply-add
    final fx = f32((d + 0.5) * scale - 0.5);
    int sx = fx.floor();
    double fr = f32(fx - sx);
    if (sx < 0) {
      fr = 0;
      sx = 0;
    }
    if (sx >= ssize - 1) {
      fr = 0;
      sx = ssize - 1;
    }
    final a0 = fr == 0 ? 128 : (f32(1.0 - fr) * 128).floor();
    taps.i0[d] = sx;
    taps.i1[d] = sx + 1 < ssize ? sx + 1 : ssize - 1;
    taps.a0[d] = a0;
    taps.a1[d] = 128 - a0;
  }
  return taps;
}

/// General case: vertical pass first, rounded back to 8 bits, then the
/// horizontal pass, both with 7-bit weights.
Uint8List _general(Uint8List src, int h, int w, int dh, int dw) {
  final tx = _taps(w, dw);
  final ty = _taps(h, dh);
  final out = Uint8List(dh * dw);
  final row = Uint8List(w);
  for (int y = 0; y < dh; y++) {
    final r0 = ty.i0[y] * w;
    final r1 = ty.i1[y] * w;
    final b0 = ty.a0[y];
    final b1 = ty.a1[y];
    for (int x = 0; x < w; x++) {
      row[x] = (src[r0 + x] * b0 + src[r1 + x] * b1 + 64) >> 7;
    }
    final o = y * dw;
    for (int x = 0; x < dw; x++) {
      out[o + x] =
          (row[tx.i0[x]] * tx.a0[x] + row[tx.i1[x]] * tx.a1[x] + 64) >> 7;
    }
  }
  return out;
}
