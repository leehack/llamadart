import 'package:llamadart/llamadart.dart';
import 'package:llamadart/src/core/image/image_upscaler_driver.dart';
import 'package:test/test.dart';

void main() {
  test('requires a supported family and a known positive scale', () {
    requireSupportedUpscaler((architecture: 'esrgan', scale: 4), 'linux-x64');
    requireSupportedUpscaler((architecture: 'mosr', scale: 4), 'macos-arm64');
    for (final info in [
      (architecture: 'mosr', scale: 0),
      (architecture: '', scale: 0),
      (architecture: 'esrgan', scale: 0),
    ]) {
      expect(
        () => requireSupportedUpscaler(info, 'macos-arm64'),
        throwsA(isA<LlamaUnsupportedException>()),
      );
    }
  });
}
