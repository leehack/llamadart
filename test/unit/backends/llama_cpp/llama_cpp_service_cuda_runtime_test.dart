@TestOn('vm')
library;

import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:llamadart/src/backends/llama_cpp/bindings.dart';
import 'package:llamadart/src/backends/llama_cpp/cuda_runtime_loader.dart';
import 'package:llamadart/src/backends/llama_cpp/llama_cpp_service.dart';
import 'package:llamadart/src/core/exceptions.dart';
import 'package:llamadart/src/core/llama_logger.dart';
import 'package:llamadart/src/core/models/config/log_level.dart';
import 'package:llamadart/src/core/models/config/compute_device.dart';
import 'package:llamadart/src/core/models/config/gpu_backend.dart';
import 'package:llamadart/src/core/models/inference/model_params.dart';
import 'package:llamadart/src/hook/native_release_pins.dart';
import 'package:path/path.dart' as path;
import 'package:test/test.dart';

import '../../../support/cuda_runtime_fixture.dart';

void main() {
  late Directory temporary;
  late Directory runtime;
  late Directory modules;
  late FakeCudaHost host;
  late List<Pointer<ggml_backend_reg>> registered;
  late LlamaCppService service;
  late String model;

  void Function()? onRegister;

  LlamaCppService start({String operatingSystem = 'windows'}) =>
      LlamaCppService(
        buildIdentity: () =>
            'llamadart-native-build/1;owner=$llamaCppNativeCommit;'
            'llama.cpp=$admittedLlamaCppCommit;',
        cudaRuntimeLoader: CudaRuntimeLoader(
          host: host,
          operatingSystem: operatingSystem,
          abi: Abi.windowsX64,
        ),
        cudaModuleRegistrar: (reg) {
          registered.add(reg);
          onRegister?.call();
          return true;
        },
      );

  setUp(() {
    temporary = Directory.systemTemp.createTempSync('llamadart_cuda_service_');
    runtime = writeCudaRuntime(Directory(path.join(temporary.path, 'runtime')));
    modules = Directory(path.join(temporary.path, 'modules'))..createSync();
    model = path.join(temporary.path, 'model.gguf');
    File(model).writeAsBytesSync([...'GGUF'.codeUnits, 3, 0, 0, 0]);
    host = FakeCudaHost();
    registered = [];
    onRegister = null;
    service = start();
    addTearDown(host.close);
    addTearDown(() => temporary.deleteSync(recursive: true));
  });

  void load({Directory? moduleDirectory}) =>
      service.debugLoadCudaRuntimeForTesting(
        runtime.path,
        moduleDirectory: (moduleDirectory ?? modules).path,
      );

  void bundle(String backend) {
    // Every name the host's library candidates accept for the module.
    for (final name in [
      'libggml-$backend.so',
      'libggml-$backend.dylib',
      'ggml-$backend.dll',
    ]) {
      File(path.join(modules.path, name)).createSync();
    }
  }

  test('registers the downloaded module and lists CUDA', () {
    bundle('cpu');
    load();

    expect(registered, [host.registry]);
    expect(
      host.exportsAsked,
      contains((path.join(runtime.path, 'ggml-cuda.dll'), 'ggml_backend_init')),
    );
    expect(service.getAvailableBackendInfo(), contains('CUDA'));
    expect(
      service.debugTryLoadBackendModuleForTesting(
        'cuda',
        moduleDirectory: modules.path,
      ),
      isTrue,
    );
  });

  test('a bundled CUDA module wins, with a diagnostic', () {
    bundle('cpu');
    bundle('cuda');

    load();

    expect(registered, isEmpty);
    expect(host.calls, isEmpty);
    expect(
      service.getStartupDiagnostics().join('\n'),
      contains('bundled CUDA'),
    );
  });

  test('warns once that a bundled module wins over cudaRuntimeDir', () {
    final records = <LlamaLogRecord>[];
    final level = LlamaLogger.instance.level;
    LlamaLogger.instance
      ..setLevel(LlamaLogLevel.warn)
      ..setHandler(records.add);
    addTearDown(
      () => LlamaLogger.instance
        ..setLevel(level)
        ..setHandler(null),
    );
    bundle('cpu');
    bundle('cuda');

    load();
    load();

    expect(records.single.level, LlamaLogLevel.warn);
    expect(records.single.message, contains('bundled CUDA'));
  });

  test('the registrar logs a new backend and reports a refused one', () async {
    Future<String> run(String executable, List<String> arguments) async {
      final result = await Process.run(executable, arguments);
      expect(result.exitCode, 0, reason: '${result.stdout}\n${result.stderr}');
      return '${result.stdout}';
    }

    final sdk = path.dirname(path.dirname(Platform.resolvedExecutable));
    // The Dart executable exports no ggml symbol.
    final assets = File(path.join(temporary.path, 'assets.json'))
      ..writeAsStringSync(
        jsonEncode({
          'format-version': [1, 0, 0],
          'native-assets': {
            '${Abi.current()}': {
              'package:llamadart/llamadart': ['executable'],
            },
          },
        }),
      );
    final kernel = path.join(temporary.path, 'registrar.dill');
    await run(
      path.join(
        sdk,
        'bin',
        Platform.isWindows ? 'dartaotruntime.exe' : 'dartaotruntime',
      ),
      [
        path.join(sdk, 'bin', 'snapshots', 'gen_kernel_aot.dart.snapshot'),
        '--platform',
        path.join(sdk, 'lib', '_internal', 'vm_platform_strong.dill'),
        '--packages',
        path.absolute('.dart_tool/package_config.json'),
        '--native-assets',
        assets.path,
        '--output',
        kernel,
        'test/fixtures/cuda_registrar_checks.dart',
      ],
    );

    final output = await run(Platform.resolvedExecutable, [kernel]);

    expect(const LineSplitter().convert(output), [
      'true 1',
      'true 1',
      'false 1',
      '[16]',
    ]);
  }, timeout: const Timeout(Duration(minutes: 3)));

  test('refuses another host before looking for a bundled module', () {
    service = start(operatingSystem: 'linux');
    bundle('cuda');

    expect(load, throwsA(isA<LlamaUnsupportedException>()));
  });

  test('a model load uses cudaRuntimeDir and does not fall back', () {
    host.elevated = true;

    expect(
      () => service.loadModel(model, ModelParams(cudaRuntimeDir: runtime.path)),
      throwsA(
        isA<LlamaUnsupportedException>().having(
          (e) => e.message,
          'message',
          contains('elevated'),
        ),
      ),
    );
    expect(registered, isEmpty);
  });

  // llama.cpp prefers the backend registered first for a GPU that CUDA and
  // Vulkan both drive.
  test('a model load registers CUDA before the bundled modules', () {
    bundle('cpu');
    // Sets the module directory without touching the modules under test.
    service.debugTryLoadBackendModuleForTesting(
      'blas',
      moduleDirectory: modules.path,
    );
    String bundledAttempts() => service
        .getStartupDiagnostics()
        .where((line) => line.contains('module `cpu`'))
        .join('\n');
    String? attemptedBefore;
    onRegister = () => attemptedBefore = bundledAttempts();

    expect(
      () => service.loadModel(
        model,
        ModelParams(
          preferredBackend: GpuBackend.cuda,
          cudaRuntimeDir: runtime.path,
        ),
      ),
      throwsA(anything),
    );

    expect(attemptedBefore, isEmpty);
    expect(bundledAttempts(), isNotEmpty);
  });

  for (final (app, bundled) in [
    ('an app that bundles CUDA', ['cpu', 'cuda']),
    ('the default app', ['cpu']),
  ]) {
    test('$app lists the modules it bundles and no others', () {
      bundled.forEach(bundle);
      service.debugTryLoadBackendModuleForTesting(
        'cpu',
        moduleDirectory: modules.path,
      );

      expect(
        service.getAvailableBackendInfo().contains('CUDA'),
        bundled.contains('cuda'),
      );
      expect(host.calls, isEmpty);
    });
  }

  // The bundled-CUDA app, the default app asking for CUDA, hook-cache test
  // runs and the other platforms all leave cudaRuntimeDir unset.
  test('a model load without cudaRuntimeDir never consults the host', () {
    host.elevated = true;
    for (final params in [
      const ModelParams(),
      const ModelParams(preferredBackend: GpuBackend.cuda),
      const ModelParams(device: ComputeDevice.cpu),
    ]) {
      // The stand-in model has no tensors, so llama.cpp refuses it, after
      // the backends were prepared.
      expect(
        () => service.loadModel(model, params),
        throwsA(
          predicate((e) => '$e'.contains('Failed to load model (size=8')),
        ),
        reason: '${params.preferredBackend} ${params.device}',
      );
    }
    expect(host.calls, isEmpty);
    expect(registered, isEmpty);
  });
}
