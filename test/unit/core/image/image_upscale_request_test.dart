import 'dart:typed_data';

import 'package:llamadart/llamadart.dart';
import 'package:llamadart/src/core/image/image_upscale_request.dart';
import 'package:test/test.dart';

ImageUpscalePixels _rgb(int width, int height) => ImageUpscalePixels.rgb(
  width: width,
  height: height,
  pixels: Uint8List(width * height * 3),
);

void main() {
  test('retains owned pixels for an odd-sized RGB image', () {
    final bytes = Uint8List(15)..[0] = 42;
    final image = ImageUpscalePixels.rgb(width: 5, height: 1, pixels: bytes);
    bytes[0] = 0;
    expect(image.pixels[0], 42);
    expect(() => image.pixels[0] = 0, throwsUnsupportedError);
  });

  test('refuses dimensions and lengths outside the RGB contract', () {
    for (final (width, height, length) in [
      (0, 1, 0),
      (1, 4097, 0),
      (1, 1, 4),
    ]) {
      expect(
        () => ImageUpscalePixels.rgb(
          width: width,
          height: height,
          pixels: Uint8List(length),
        ),
        throwsA(isA<LlamaImageGenerationException>()),
      );
    }
  });

  test('bounds repeats and actual output dimensions', () {
    final input = _rgb(80, 80);
    for (final repeats in [0, 5]) {
      expect(
        () => ImageUpscaleRequest(image: input, repeats: repeats),
        throwsA(isA<LlamaImageGenerationException>()),
      );
    }
    expect(
      imageUpscaleOutputSize(ImageUpscaleRequest(image: input, repeats: 2), 4),
      (width: 1280, height: 1280),
    );
    for (final (width, height) in [(65, 1), (33, 32)]) {
      expect(
        () => imageUpscaleOutputSize(
          ImageUpscaleRequest(image: _rgb(width, height), repeats: 4),
          4,
        ),
        throwsA(isA<LlamaImageGenerationException>()),
      );
    }
  });
}
