import 'dart:math' as math;
import 'dart:typed_data';

import 'package:test/test.dart';

bool hasSpatialRgbVariation(Uint8List pixels) {
  for (var i = 3; i < pixels.length; i++) {
    if (pixels[i] != pixels[i % 3]) return true;
  }
  return false;
}

double _rgbMae(Uint8List left, Uint8List right) {
  expect(left.length, right.length);
  var sum = 0;
  for (var i = 0; i < left.length; i++) {
    sum += (left[i] - right[i]).abs();
  }
  return sum / left.length;
}

double expectDefaultIpAdapterParity({
  required Uint8List actual,
  required Uint8List nativeParity,
  required Uint8List unconditioned,
}) {
  expect(
    hasSpatialRgbVariation(actual),
    isTrue,
    reason: 'Default IP-Adapter output must vary across pixels.',
  );
  final mae = _rgbMae(actual, nativeParity);
  final unconditionedMae = _rgbMae(unconditioned, nativeParity);
  // Metal measured 0.38 with defaults and 81.38 without conditioning.
  // Allow cross-kernel drift while requiring a clear margin over plain output.
  final limit = math.min(12.0, unconditionedMae / 2);
  expect(
    mae,
    lessThan(limit),
    reason:
        'Default IP-Adapter RGB MAE must stay within $limit of native '
        'parity. Unconditioned RGB MAE was $unconditionedMae.',
  );
  return mae;
}
