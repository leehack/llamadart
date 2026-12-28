@TestOn('vm')
library;

import 'dart:io';

import 'package:llamadart/src/backends/llama_cpp/cuda_windows_host.dart';
import 'package:llamadart/src/core/exceptions.dart';
import 'package:llamadart/src/core/runtime/llama_cpp_cuda_runtime.dart';
import 'package:path/path.dart' as path;
import 'package:test/test.dart';

import '../../../support/cuda_runtime_fixture.dart';

void main() {
  final unsupported = throwsA(isA<LlamaUnsupportedException>());

  test('requireUnelevated refuses an elevated process', () {
    final host = FakeCudaHost();
    requireUnelevated(host);

    host.elevated = true;

    expect(() => requireUnelevated(host), unsupported);
  });

  test('requireCudaGpu loads the driver before probing it', () {
    final host = FakeCudaHost();

    expect(requireCudaGpu(host, LlamaCppCudaVariant.cuda12), isNull);
    expect(host.loaded, ['nvcuda.dll']);
    expect(host.probes, 1);
  });

  test('requireCudaGpu refuses a host without the driver library', () {
    final host = FakeCudaHost()..failing.add('nvcuda.dll');

    expect(() => requireCudaGpu(host, LlamaCppCudaVariant.cuda12), unsupported);
    expect(host.probes, 0);
  });

  group('NativeCudaWindowsHost', () {
    final native = NativeCudaWindowsHost();
    late Directory temporary;

    setUp(() {
      temporary = Directory.systemTemp.createTempSync('llamadart_cuda_host_');
      addTearDown(() => temporary.deleteSync(recursive: true));
    });

    test('loads system libraries and reports where they are', () {
      expect(native.loadLibrary('version.dll'), isTrue);
      expect(
        native.loadedModulePath('version.dll')!.toLowerCase(),
        endsWith(r'\version.dll'),
      );
      expect(native.loadedModulePath('llamadart-none.dll'), isNull);
    });

    test('fails to load what is not there', () {
      expect(
        native.loadLibrary(path.join(temporary.path, 'none.dll')),
        isFalse,
      );
    });

    test('answers whether the process is elevated', () {
      expect(native.isProcessElevated(), isA<bool>());
    });

    test('reports the free space of a directory that exists', () {
      expect(native.freeDiskBytes(temporary.path), greaterThan(0));
      expect(
        native.freeDiskBytes(path.join(temporary.path, 'missing')),
        isNull,
      );
    });

    test('reads the driver when the host has one', () {
      if (!native.loadLibrary('nvcuda.dll')) return;
      expect(
        native.probeDriver,
        anyOf(returnsNormally, throwsA(isA<LlamaUnsupportedException>())),
      );
    });
  }, testOn: 'windows');
}
