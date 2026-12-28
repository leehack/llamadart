@TestOn('vm')
library;

import 'dart:ffi';
import 'dart:io';

import 'package:llamadart/src/backends/llama_cpp/bindings.dart';
import 'package:llamadart/src/backends/llama_cpp/cuda_runtime_loader.dart';
import 'package:llamadart/src/core/exceptions.dart';
import 'package:llamadart/src/core/runtime/llama_cpp_cuda_runtime.dart';
import 'package:llamadart/src/hook/native_release_pins.dart';
import 'package:path/path.dart' as path;
import 'package:test/test.dart';

import '../../../support/cuda_runtime_fixture.dart';

void main() {
  late Directory temporary;
  late Directory install;
  late FakeCudaHost host;
  late List<Pointer<ggml_backend_reg>> registered;
  late List<String> diagnostics;
  late bool registers;

  final identity =
      'llamadart-native-build/1;owner=$llamaCppNativeCommit;llama.cpp=x';

  setUp(() {
    temporary = Directory.systemTemp.createTempSync('llamadart_cuda_load_');
    install = writeCudaRuntime(Directory(path.join(temporary.path, 'runtime')));
    host = FakeCudaHost();
    registered = [];
    diagnostics = [];
    registers = true;
    addTearDown(host.close);
    addTearDown(() => temporary.deleteSync(recursive: true));
  });

  CudaRuntimeLoader loader({
    String operatingSystem = 'windows',
    Abi abi = Abi.windowsX64,
    String pinnedCommit = llamaCppNativeCommit,
  }) => CudaRuntimeLoader(
    host: host,
    operatingSystem: operatingSystem,
    abi: abi,
    pinnedCommit: pinnedCommit,
  );

  String load({
    CudaRuntimeLoader? using,
    String? directory,
    String? core = '',
  }) => (using ?? loader()).load(
    directory ?? install.path,
    coreBuildIdentity: core == '' ? identity : core,
    register: (reg) {
      registered.add(reg);
      return registers;
    },
    onDiagnostic: diagnostics.add,
  );

  Matcher unsupported(String message) => throwsA(
    isA<LlamaUnsupportedException>().having(
      (error) => error.message,
      'message',
      contains(message),
    ),
  );

  Matcher fails(LlamaCppCudaRuntimeFailure reason) => throwsA(
    isA<LlamaCppCudaRuntimeException>()
        .having((error) => error.reason, 'reason', reason)
        .having((error) => '$error', 'text', isNot(contains(temporary.path))),
  );

  test('loads the driver and each library in import order', () {
    final module = load();

    expect(module, path.join(install.path, 'ggml-cuda.dll'));
    expect(host.loaded, [
      'nvcuda.dll',
      path.join(install.path, 'cudart64_12.dll'),
      path.join(install.path, 'cublaslt64_12.dll'),
      path.join(install.path, 'cublas64_12.dll'),
      module,
    ]);
    expect(registered, [host.registry]);
    expect(diagnostics, isEmpty);
  });

  // ggml would decode a path with the ANSI code page, so none reaches it.
  test('registers the loaded module of a non-ASCII directory', () {
    final directory = writeCudaRuntime(
      Directory(path.join(temporary.path, 'José 홍길동')),
    );

    final module = load(directory: directory.path);

    expect(host.exportsAsked, contains((module, 'ggml_backend_init')));
    expect(registered, [host.registry]);
  });

  for (final (name, broken, says) in [
    (
      'exports no ggml_backend_init',
      (FakeCudaHost host) => host.exportsInit = false,
      'no ggml_backend_init',
    ),
    (
      'returns no backend',
      (FakeCudaHost host) => host.initReturnsNull = true,
      'returned null',
    ),
    (
      'has another backend API version',
      (FakeCudaHost host) => host.apiVersion = 2,
      'API version 2',
    ),
    (
      'scores this system unsupported',
      (FakeCudaHost host) => host.score = 0,
      'not supported',
    ),
  ]) {
    test('does not register a module that $name', () {
      broken(host);

      expect(
        load,
        throwsA(
          isA<LlamaCppCudaRuntimeException>()
              .having(
                (e) => e.reason,
                'reason',
                LlamaCppCudaRuntimeFailure.loadFailed,
              )
              .having((e) => e.message, 'message', contains(says)),
        ),
      );
      expect(registered, isEmpty);
      expect(diagnostics.single, contains(says));
    });
  }

  test('registers a module that scores this system supported', () {
    host.score = 1;

    load();

    expect(registered, [host.registry]);
  });

  test('refuses every host but Windows x64 before reading anything', () {
    for (final (os, abi) in [
      ('linux', Abi.linuxX64),
      ('windows', Abi.windowsArm64),
      ('macos', Abi.macosArm64),
    ]) {
      expect(
        () => load(
          using: loader(operatingSystem: os, abi: abi),
        ),
        unsupported('Windows x64'),
      );
    }
    expect(host.calls, isEmpty);
  });

  test('refuses a relative directory', () {
    expect(
      () => load(directory: 'runtime'),
      throwsA(isA<LlamaArgumentException>()),
    );
    expect(host.loaded, isEmpty);
  });

  test('refuses an elevated process before loading anything', () {
    host.elevated = true;

    expect(load, unsupported('elevated'));
    expect(host.loaded, isEmpty);
  });

  test('refuses a directory that is not an installation', () {
    expect(
      () => load(directory: path.join(temporary.path, 'missing')),
      fails(LlamaCppCudaRuntimeFailure.invalidInstallation),
    );
    File(path.join(install.path, 'cudart64_12.dll')).writeAsStringSync('');
    expect(load, fails(LlamaCppCudaRuntimeFailure.invalidInstallation));
    expect(host.loaded, isEmpty);
  });

  test('refuses an installation of another pinned archive', () {
    final other = writeCudaRuntime(
      Directory(path.join(temporary.path, 'other')),
      nativeTag: 'v0.0.1',
    );

    expect(
      () => load(directory: other.path),
      fails(LlamaCppCudaRuntimeFailure.invalidInstallation),
    );
    expect(host.loaded, isEmpty);
  });

  test('refuses a core that is not the pinned native build', () {
    for (final core in [
      null,
      '',
      'llamadart-native-build/1;owner=${'b' * 40};llama.cpp=x',
      'llamadart-native-build/1;owner=$llamaCppNativeCommit+dirty.0;x',
    ]) {
      expect(
        () => loader().load(
          install.path,
          coreBuildIdentity: core,
          register: (_) => true,
          onDiagnostic: diagnostics.add,
        ),
        unsupported('native'),
        reason: '$core',
      );
    }
    expect(host.loaded, isEmpty);
  });

  test('matches no core without a pinned native commit', () {
    expect(
      () => load(
        using: loader(pinnedCommit: ''),
        core: 'llamadart-native-build/1;owner=;llama.cpp=x',
      ),
      unsupported('native'),
    );
    expect(host.loaded, isEmpty);
  });

  test('refuses libraries under a path Windows cannot load', () {
    var directory = temporary.path;
    while (directory.length < 250) {
      directory = path.join(directory, 'a' * 40);
    }
    final long = writeCudaRuntime(
      Directory(directory.substring(0, 250).replaceAll(RegExp(r'/$'), 'a')),
    );

    expect(
      () => load(directory: long.path),
      throwsA(
        isA<LlamaCppCudaRuntimeException>()
            .having(
              (e) => e.reason,
              'reason',
              LlamaCppCudaRuntimeFailure.storage,
            )
            .having((e) => e.message, 'message', contains('limit 250')),
      ),
    );
    expect(host.loaded, isEmpty);
  });

  test('refuses a second CUDA backend in the process', () {
    host.modules['ggml-cuda.dll'] = path.join(temporary.path, 'ggml-cuda.dll');

    expect(
      load,
      throwsA(
        isA<LlamaUnsupportedException>().having(
          (error) => error.message,
          'message',
          allOf(contains('one CUDA'), isNot(contains(temporary.path))),
        ),
      ),
    );
    expect(host.loaded, isEmpty);
  });

  // Each engine loads in its own isolate, so another can load between the
  // check and this load.
  test('registers nothing when another directory was loaded first', () {
    host.beforeLoad = (library) {
      if (path.basename(library) != 'ggml-cuda.dll') return;
      host.modules['ggml-cuda.dll'] = path.join(temporary.path, 'other.dll');
    };

    expect(load, unsupported('one CUDA'));
    expect(registered, isEmpty);
    expect(File(path.join(install.path, cudaRecordName)).existsSync(), isTrue);
  });

  test('registers libraries already loaded from the directory', () {
    host.modules['ggml-cuda.dll'] = path.join(install.path, 'ggml-cuda.dll');

    load();

    expect(host.loaded, isEmpty);
    expect(host.probes, 0);
    expect(registered, [host.registry]);
  });

  test('loads only the driver when it cannot run the runtime', () {
    host.report = (
      driverVersion: 11080,
      computeCapabilities: [(major: 7, minor: 5)],
    );

    expect(load, unsupported('11.8'));
    expect(host.loaded, ['nvcuda.dll']);
  });

  test('reports a missing NVIDIA driver', () {
    host.failing.add('nvcuda.dll');

    expect(load, unsupported('NVIDIA driver'));
    expect(host.probes, 0);
  });

  test('passes on the diagnostic for a driver older than CUDA 12.8', () {
    host.report = (
      driverVersion: 12000,
      computeCapabilities: [(major: 7, minor: 5)],
    );

    load();

    expect(diagnostics.single, contains('12.0'));
  });

  test('reports a CUDA library another directory already supplied', () {
    host.modules['cudart64_12.dll'] = path.join(temporary.path, 'cudart.dll');

    load();

    expect(diagnostics.single, contains('cudart64_12.dll'));
  });

  test('keeps an intact runtime that Windows cannot load', () {
    host.failing.add('cublas64_12.dll');

    expect(load, fails(LlamaCppCudaRuntimeFailure.loadFailed));
    expect(registered, isEmpty);
    expect(File(path.join(install.path, cudaRecordName)).existsSync(), isTrue);
  });

  test('keeps an intact runtime that llama.cpp refuses', () {
    registers = false;

    expect(load, fails(LlamaCppCudaRuntimeFailure.loadFailed));
    expect(File(path.join(install.path, cudaRecordName)).existsSync(), isTrue);
  });

  for (final refusedByWindows in [true, false]) {
    test('discards a damaged runtime that '
        '${refusedByWindows ? 'Windows' : 'llama.cpp'} cannot load', () {
      final module = File(path.join(install.path, 'ggml-cuda.dll'));
      module.writeAsBytesSync(List.filled(module.lengthSync(), 0));
      if (refusedByWindows) {
        host.failing.add('ggml-cuda.dll');
      } else {
        registers = false;
      }

      expect(load, fails(LlamaCppCudaRuntimeFailure.digestMismatch));
      expect(
        File(path.join(install.path, cudaRecordName)).existsSync(),
        isFalse,
      );
    });
  }
}
