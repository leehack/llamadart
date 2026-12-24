import 'package:llamadart/llamadart.dart';
import 'package:llamadart/src/core/image/image_upscaler_driver.dart';
import 'package:test/test.dart';

void main() {
  test('needs both ESRGAN and a known positive scale', () {
    requireEsrganUpscaler((architecture: 'esrgan', scale: 4));
    for (final info in [
      (architecture: 'mosr', scale: 4),
      (architecture: '', scale: 0),
      (architecture: 'esrgan', scale: 0),
    ]) {
      expect(
        () => requireEsrganUpscaler(info),
        throwsA(isA<LlamaUnsupportedException>()),
      );
    }
  });
}
