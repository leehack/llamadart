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

  test('a library without diffusion exports returns no ABI', () {
    final library = DynamicLibrary.open(switch (Platform.operatingSystem) {
      'macos' => '/usr/lib/libSystem.B.dylib',
      'windows' => 'kernel32.dll',
      _ => 'libc.so.6',
    });
    addTearDown(library.close);

    final api = DiffusionNativeApi.tryLoad(
      isWindows: Platform.isWindows,
      readVersion: () =>
          library.lookupFunction<Uint32 Function(), int Function()>(
            'llama_dart_diffusion_api_version',
          )(),
    );
    expect(api, isNull);
  });
}
