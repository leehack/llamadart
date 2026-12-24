@TestOn('vm')
library;

import 'dart:io';

import 'package:llamadart/llamadart.dart';
import 'package:llamadart/src/core/image/image_upscaler_driver_io.dart';
import 'package:test/test.dart';

void main() {
  test('resolves and sizes a regular local upscaler file', () async {
    final dir = Directory.systemTemp.createTempSync('upscaler-test');
    addTearDown(() => dir.deleteSync(recursive: true));
    final weights = File('${dir.path}/weights')..writeAsBytesSync([1, 2, 3]);
    final driver = createImageUpscalerDriver();
    final path = await driver.resolveFile(
      ModelSource.path(weights.path),
      ModelFileStore(),
      ModelLoadOptions.defaults,
      null,
    );
    expect(driver.fileSize(path), 3);
    expect(driver.fileSize(dir.path), isNull);
  });
}
