import 'dart:typed_data';

import 'package:llamadart/llamadart.dart';

/// Deterministic RGB gradients and sharp edges away from the tile seams.
ImageUpscalePixels upscaleInput(int width, int height) {
  final rgb = Uint8List(width * height * 3);
  for (var y = 0; y < height; y++) {
    for (var x = 0; x < width; x++) {
      final index = (y * width + x) * 3;
      final check = (x ~/ 19 + y ~/ 23).isEven ? 6 : 0;
      rgb[index] = x * 128 ~/ width + check + (x < 23 ? 0 : 48);
      rgb[index + 1] = y * 128 ~/ height + check + (y < 93 ? 0 : 48);
      rgb[index + 2] = (x + y) * 200 ~/ (width + height) + check;
    }
  }
  return ImageUpscalePixels.rgb(width: width, height: height, pixels: rgb);
}
