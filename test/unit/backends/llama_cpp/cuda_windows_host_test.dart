@TestOn('vm')
library;

import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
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

  // Without these flags Windows also searches the current directory and PATH
  // for the libraries an import names.
  test('loads a library searching only its directory and System32', () {
    final asked = <(String, int)>[];
    final host = NativeCudaWindowsHost(
      loadWithFlags: (library, flags) {
        asked.add((library, flags));
        return true;
      },
    );
    final runtime = path.join(path.current, 'cudart64_12.dll');

    host.loadLibrary(runtime);
    host.loadLibrary('nvcuda.dll');

    expect(asked, [(runtime, 0x100 | 0x800), ('nvcuda.dll', 0x800)]);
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

    test('finds the exports of a module under a non-ASCII path', () {
      final directory = Directory(path.join(temporary.path, 'José 홍길동'))
        ..createSync();
      final module = File(
        path.join(Platform.environment['SystemRoot']!, 'System32/version.dll'),
      ).copySync(path.join(directory.path, 'llamadart_probe.dll')).path;
      // Windows cannot delete a loaded library.
      addTearDown(() => _free(module));

      expect(native.loadLibrary(module), isTrue);
      expect(native.moduleExport(module, 'GetFileVersionInfoW'), isNot(isNull));
      expect(native.moduleExport(module, 'llamadart_none'), isNull);
      expect(
        native.moduleExport(
          path.join(temporary.path, 'none.dll'),
          'GetFileVersionInfoW',
        ),
        isNull,
      );
    });

    test('loads and releases a module under a non-ASCII path', () {
      final directory = Directory(path.join(temporary.path, 'José 홍길동'))
        ..createSync();
      final module = File(
        path.join(Platform.environment['SystemRoot']!, 'System32/version.dll'),
      ).copySync(path.join(directory.path, 'llamadart_module.dll')).path;

      final handle = native.loadModule(module.replaceAll(r'\', '/'));

      expect(handle, isNot(nullptr));
      expect(native.moduleSymbol(handle, 'GetFileVersionInfoW'), isNot(isNull));
      expect(native.moduleSymbol(handle, 'llamadart_none'), isNull);
      native.freeModule(handle);
      expect(native.loadedModulePath('llamadart_module.dll'), isNull);
      expect(native.loadModule(path.join(directory.path, 'none.dll')), nullptr);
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

void _free(String module) {
  final kernel32 = DynamicLibrary.open('kernel32.dll');
  final handle = kernel32
      .lookupFunction<
        IntPtr Function(Pointer<Utf16>),
        int Function(Pointer<Utf16>)
      >('GetModuleHandleW');
  final free = kernel32
      .lookupFunction<Int32 Function(IntPtr), int Function(int)>('FreeLibrary');
  using((arena) => free(handle(module.toNativeUtf16(allocator: arena))));
}
