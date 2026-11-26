// The mask resize must match cv2.resize (INTER_LINEAR, 1 channel, arm64
// OpenCV) byte for byte. Fixtures come from the ML team's reference
// environment (OpenCV 4.13, macOS arm64); see lib/document_detector/mask_resize.dart.

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dataspikemobilesdk/document_detector/mask_resize.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final cases =
      (json.decode(
                File('test/fixtures/mask_resize_cases.json').readAsStringSync(),
              )['cases']
              as List)
          .cast<Map<String, dynamic>>();

  for (final c in cases) {
    final h = c['h'] as int, w = c['w'] as int;
    final dh = c['dh'] as int, dw = c['dw'] as int;
    test('${c['kind']} $h x $w -> $dh x $dw', () {
      final src = Uint8List.fromList((c['src'] as List).cast<int>());
      final expected = Uint8List.fromList((c['out'] as List).cast<int>());
      final got = resizeMaskLinear(src, h, w, dh, dw);
      // handled here: enlarging both sides, identity, shrinking exactly by 2;
      // everything else is OpenCV's generic kernel (cv.resize)
      final handled = (dh >= h && dw >= w) || (h == 2 * dh && w == 2 * dw);
      if (!handled) {
        expect(got, isNull, reason: 'left to cv.resize');
        return;
      }
      expect(got, isNotNull);
      expect(got, expected);
    });
  }
}
