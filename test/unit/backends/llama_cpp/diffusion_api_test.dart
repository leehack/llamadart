@TestOn('vm')
library;

import 'dart:ffi';
import 'dart:io';

import 'package:llamadart/src/backends/llama_cpp/diffusion_api.dart';
import 'package:test/test.dart';

void main() {
  test('the pinned runtime exports diffusion ABI 1 with native defaults', () {
    final api = DiffusionNativeApi.tryLoad(isWindows: Platform.isWindows);
    expect(api, isNotNull);
    final params = api!.paramsDefault();
    expect(params.structSize, sizeOf<DiffusionNativeParams>());
    expect(params.schedule, -1);
    expect(params.steps, 128);
    expect(params.maxOutputBytes, 1 << 30);
  });
}
