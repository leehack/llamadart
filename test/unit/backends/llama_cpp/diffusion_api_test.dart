@TestOn('vm')
library;

import 'dart:ffi';
import 'dart:io';

import 'package:llamadart/src/backends/llama_cpp/diffusion_api.dart';
import 'package:test/test.dart';

void main() {
  test('optional ABI has the pinned native structure sizes and defaults', () {
    final api = DiffusionNativeApi.tryLoad(isWindows: Platform.isWindows);
    final expected = Platform.environment['LLAMADART_EXPECT_DIFFUSION_ABI'];
    if (expected != null) {
      expect(api != null, expected == '1', reason: 'Selected runtime ABI');
    }
    if (api == null) {
      expect(DiffusionNativeApi.runtimeRequirement, contains('v1.2.0-6'));
      return;
    }
    final params = api.paramsDefault();
    expect(params.structSize, sizeOf<DiffusionNativeParams>());
    expect(params.schedule, -1);
    expect(params.steps, 128);
    expect(params.maxOutputBytes, 1 << 30);
  });
}
