@TestOn('vm')
library;

import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'dart:mirrors';

import 'package:ffi/ffi.dart';
import 'package:llamadart/src/backends/isolate_shutdown_releases.dart';
import 'package:llamadart/src/backends/llama_cpp/bindings.dart';
import 'package:llamadart/src/backends/llama_cpp/exit_teardown_api.dart';
import 'package:llamadart/src/backends/llama_cpp/llama_cpp_service.dart';
import 'package:llamadart/src/backends/llama_cpp/load_device_selection.dart';
import 'package:llamadart/src/backends/llama_cpp/model_fd_api.dart';
import 'package:llamadart/src/backends/llama_cpp/vulkan_device_probe.dart';
import 'package:llamadart/src/core/exceptions.dart';
import 'package:llamadart/src/core/models/config/gpu_backend.dart';
import 'package:llamadart/src/core/models/inference/generation_params.dart';
import 'package:llamadart/src/core/models/inference/model_params.dart';
import 'package:test/test.dart';

import '../../../support/host_module_loader.dart';
import '../../../support/posix_file_descriptors.dart';
import '../../../support/recording_exit_teardown.dart';
import '../../../support/synthetic_embedding_gguf.dart';

const _params = ModelParams(
  numberOfThreads: 2,
  numberOfThreadsBatch: 2,
  gpuLayers: 0,
  contextSize: 64,
);
const _greedy = GenerationParams(maxTokens: 4, temp: 0, topK: 1, seed: 1);

// Runs the real llama.cpp runtime on the CPU through a real descriptor.
void main() {
  if (Platform.isWindows) {
    test(
      'descriptors are POSIX only; Windows is covered by the unsupported '
      'tests',
      () {},
      skip: 'no descriptor loader on Windows',
    );
    return;
  }

  late Directory dir;
  late File model;
  late LlamaCppService service;
  final open = <int>[];

  int track(int fd) {
    open.add(fd);
    return fd;
  }

  setUp(() {
    dir = Directory.systemTemp.createTempSync('llamadart_model_fd_');
    model = writeSyntheticLlamaGguf('${dir.path}/model.gguf');
    service = LlamaCppService(isMacosX64: false)..initializeBackend();
  });

  tearDown(() {
    service.dispose();
    open.forEach(closeDescriptor);
    open.clear();
    dir.deleteSync(recursive: true);
  });

  Future<void> generate(int context) async {
    final cancel = calloc<Int8>();
    try {
      await service
          .generate(context, 'ab', _greedy, cancel.address)
          .drain<void>();
    } finally {
      calloc.free(cancel);
    }
  }

  test('loads a model from a descriptor that is then closed, and decodes '
      'from the mapped file', () async {
    final fd = openReadOnlyDescriptor(model.path);
    final handle = service.loadModelFromDescriptor(
      fd,
      _params,
      size: model.lengthSync(),
    );
    closeDescriptor(fd);
    // The mapping holds the file; the path is not needed either.
    model.deleteSync();

    final tokens = service.tokenize(handle, 'ab', true);
    expect(tokens, isNotEmpty);
    await generate(service.createContext(handle, _params));
  });

  test('loads with the weights read into memory when mmap is off', () async {
    final fd = openReadOnlyDescriptor(model.path);
    final handle = service.loadModelFromDescriptor(
      fd,
      _params.copyWith(useMmap: false),
    );
    closeDescriptor(fd);

    await generate(service.createContext(handle, _params));
  });

  test('keeps the caller descriptor open at its offset, on success and on '
      'failure', () {
    final fd = track(openReadOnlyDescriptor(model.path));
    seekDescriptor(fd, 5);

    service.loadModelFromDescriptor(fd, _params, size: model.lengthSync());
    expect(descriptorOffset(fd), 5);

    expect(
      () => service.loadModelFromDescriptor(fd, _params, size: 1),
      throwsA(isA<LlamaArgumentException>()),
    );
    expect(descriptorOffset(fd), 5);
  });

  test('holds the model for isolate shutdown until it is freed, like a '
      'path-loaded one', () {
    List<ShutdownStage> held() => [
      for (final entry in IsolateShutdownReleases.current.debugHeldForTesting)
        entry.stage,
    ];
    final before = held().length;
    final fd = openReadOnlyDescriptor(model.path);

    final handle = service.loadModelFromDescriptor(fd, _params);
    closeDescriptor(fd);

    expect(held().length, before + 1);
    expect(held().last, ShutdownStage.model);
    service.freeModel(handle);
    expect(held().length, before);
  });

  test('a model loaded from a descriptor is freed like a path-loaded one and '
      'leaves the service able to load a path', () {
    final fd = openReadOnlyDescriptor(model.path);
    final handle = service.loadModelFromDescriptor(fd, _params);
    closeDescriptor(fd);

    service.freeModel(handle);

    expect(service.loadModel(model.path, _params), isNot(handle));
  });

  group('refusals map to typed exceptions and load nothing', () {
    void expectRefused(int Function() load, Matcher exception) {
      Object? caught;
      try {
        load();
      } catch (error) {
        caught = error;
      }
      expect(caught, exception);
      final message = (caught! as LlamaException).message;
      expect(message, isNot(contains(dir.path)));
      expect(message, isNot(contains('model.gguf')));
      expect(service.loadModel(model.path, _params), isNonNegative);
    }

    test('a closed descriptor is an argument error naming it', () {
      final fd = openReadOnlyDescriptor(model.path);
      closeDescriptor(fd);

      expectRefused(
        () => service.loadModelFromDescriptor(fd, _params),
        isA<LlamaArgumentException>().having(
          (error) => error.name,
          'name',
          'fileDescriptor',
        ),
      );
    });

    test('a negative descriptor is an argument error', () {
      expectRefused(
        () => service.loadModelFromDescriptor(-1, _params),
        isA<LlamaArgumentException>(),
      );
    });

    test('a directory is not a regular file', () {
      final fd = track(openReadOnlyDescriptor(dir.path));

      expectRefused(
        () => service.loadModelFromDescriptor(fd, _params),
        isA<LlamaArgumentException>(),
      );
    });

    test(
      'a pipe, as a streaming content provider returns, is not seekable',
      () {
        final (read, write) = openPipeDescriptors();
        track(read);
        track(write);

        expectRefused(
          () => service.loadModelFromDescriptor(read, _params),
          isA<LlamaArgumentException>(),
        );
      },
    );

    test('a write-only descriptor is not readable', () {
      final fd = track(openWriteOnlyDescriptor(model.path));

      expectRefused(
        () => service.loadModelFromDescriptor(fd, _params),
        isA<LlamaArgumentException>(),
      );
    });

    test('a size that differs from the file is an argument error', () {
      final fd = track(openReadOnlyDescriptor(model.path));

      expectRefused(
        () => service.loadModelFromDescriptor(
          fd,
          _params,
          size: model.lengthSync() + 1,
        ),
        isA<LlamaArgumentException>().having(
          (error) => error.name,
          'name',
          'size',
        ),
      );
    });

    test('a file that is not a GGUF is a model failure', () {
      final text = File('${dir.path}/notes.txt')
        ..writeAsStringSync('not a model');
      final fd = track(openReadOnlyDescriptor(text.path));

      expectRefused(
        () => service.loadModelFromDescriptor(fd, _params),
        isA<LlamaModelException>(),
      );
    });

    test('a truncated GGUF is a model failure', () {
      final truncated = File('${dir.path}/truncated.gguf')
        ..writeAsBytesSync(model.readAsBytesSync().sublist(0, 64));
      final fd = track(openReadOnlyDescriptor(truncated.path));

      expectRefused(
        () => service.loadModelFromDescriptor(fd, _params),
        isA<LlamaModelException>(),
      );
    });
  });

  group('without the loader nothing loads and nothing succeeds', () {
    LlamaCppService withoutLoader({bool isWindows = false}) => LlamaCppService(
      isMacosX64: false,
      isWindows: isWindows,
      windowsModules: Platform.isWindows ? null : HostModuleLoader(),
      objectCalls: LlamaCppObjectCalls.tracked(
        ExitTeardownApi.tryResolve(isWindows: false)!,
        isWindows: isWindows,
        modelFdResolver: () => null,
      ),
    )..initializeBackend();

    test('a runtime without the descriptor loader throws unsupported '
        'naming v1.1.0-1 and still loads by path', () {
      final skewed = withoutLoader();
      addTearDown(skewed.dispose);
      final fd = track(openReadOnlyDescriptor(model.path));

      expect(
        () => skewed.loadModelFromDescriptor(fd, _params),
        throwsA(
          isA<LlamaUnsupportedException>().having(
            (error) => error.message,
            'message',
            allOf(
              contains('v1.1.0-1'),
              contains('Use the package-pinned native runtime'),
              contains('file descriptor'),
            ),
          ),
        ),
      );
      expect(skewed.loadModel(model.path, _params), isNonNegative);
    });

    test('a refusal does not wait for runtime admission, which a runtime '
        'without the loader may also fail', () {
      final unadmitted = LlamaCppService(
        isMacosX64: false,
        buildIdentity: () => null,
        objectCalls: LlamaCppObjectCalls.tracked(
          ExitTeardownApi.tryResolve(isWindows: false)!,
          modelFdResolver: () => null,
        ),
      )..initializeBackend();
      addTearDown(unadmitted.dispose);

      expect(
        () => unadmitted.loadModelFromDescriptor(3, _params),
        throwsA(
          isA<LlamaUnsupportedException>().having(
            (error) => error.message,
            'message',
            contains('file descriptor'),
          ),
        ),
      );
    });

    test('Windows throws unsupported naming the platform', () {
      final windows = withoutLoader(isWindows: true);
      addTearDown(windows.dispose);

      expect(
        () => windows.loadModelFromDescriptor(3, _params),
        throwsA(
          isA<LlamaUnsupportedException>().having(
            (error) => error.message,
            'message',
            contains('Windows'),
          ),
        ),
      );
    });
  });

  test('a GPU memory fit, which measures a path, is unsupported', () {
    final fd = track(openReadOnlyDescriptor(model.path));

    expect(
      () => service.loadModelFromDescriptor(
        fd,
        const ModelParams(
          numberOfThreads: 2,
          numberOfThreadsBatch: 2,
          contextSize: 64,
          gpuMemoryFit: GpuMemoryFit(),
        ),
      ),
      throwsA(
        isA<LlamaUnsupportedException>().having(
          (error) => error.message,
          'message',
          contains('gpuMemoryFit'),
        ),
      ),
    );
  });

  test('loads inside the worker owner when one is installed', () async {
    // A worker isolate owns its models: the owner variant is the one called,
    // with the token the parent created. The installed owner is global to an
    // isolate, so this runs in its own.
    final calls = await Isolate.run(() {
      final bootstrap = LlamaCppService.createOwnerBootstrap();
      if (bootstrap == null) return ['no owner API'];
      final calls = <String>[];
      final service = LlamaCppService(
        isMacosX64: false,
        objectCalls: LlamaCppObjectCalls.tracked(
          ExitTeardownApi.tryResolve(isWindows: false)!,
          modelFdResolver: () => ModelFdApi(
            load: (_, _, _, _) {
              calls.add('plain');
              return ModelFdStatus.loadFailed.value;
            },
            ownerLoad: (owner, _, _, _, _) {
              calls.add(
                owner.address == bootstrap.token.address ? 'owner' : 'other',
              );
              return ModelFdStatus.loadFailed.value;
            },
          ),
        ),
      )..initializeBackend();
      service.installWorkerOwner(bootstrap.token.address);
      try {
        service.loadModelFromDescriptor(3, _params);
      } on LlamaModelException {
        calls.add('refused');
      }
      return calls;
    });

    expect(calls, ['owner', 'refused']);
  });

  group('Android CPU projector rule on a model with no file name', () {
    // Fake placement keeps the chosen GPU while the native fixture loads on CPU.
    LlamaCppService projectorService({
      required bool android,
      required GpuBackend backend,
    }) {
      final realFd = ModelFdApi.tryResolve()!;
      final calls = RecordingExitTeardown(
        ExitTeardownApi.tryResolve(isWindows: false)!,
      );
      final realLoad = calls.real.modelLoadFromFile;
      calls.modelLoad = (file, params) {
        params.devices = nullptr;
        params.n_gpu_layers = 0;
        return realLoad(file, params);
      };
      final service = _ProjectorPlacementService(
        isAndroid: android,
        backend: backend,
        objectCalls: LlamaCppObjectCalls.tracked(
          calls.api,
          modelFdResolver: () => ModelFdApi(
            load: (fd, size, params, out) {
              params.devices = nullptr;
              params.n_gpu_layers = 0;
              return realFd.load(fd, size, params, out);
            },
            ownerLoad: realFd.ownerLoad,
          ),
        ),
      )..initializeBackend();
      addTearDown(service.dispose);
      return service;
    }

    bool projectorUsesGpu(LlamaCppService service, int handle) {
      final owner = reflectClass(LlamaCppService).owner as LibraryMirror;
      final uses =
          reflect(service)
                  .getField(MirrorSystem.getSymbol('_modelToMtmdUseGpu', owner))
                  .reflectee
              as Map<int, bool>;
      return uses[handle]!;
    }

    bool loadedProjectorUsesGpu({
      bool android = true,
      GpuBackend backend = GpuBackend.vulkan,
      Map<String, String> metadata = const {},
      bool byDescriptor = true,
      void Function(File file)? patch,
    }) {
      final file = writeSyntheticLlamaGguf(
        '${dir.path}/anonymous.gguf',
        stringMetadata: metadata,
      );
      patch?.call(file);
      final service = projectorService(android: android, backend: backend);
      final gpuParams = _params.copyWith(
        gpuLayers: ModelParams.maxGpuLayers,
        preferredBackend: backend,
      );
      if (!byDescriptor) {
        return projectorUsesGpu(
          service,
          service.loadModel(file.path, gpuParams),
        );
      }
      final fd = openReadOnlyDescriptor(file.path);
      try {
        return projectorUsesGpu(
          service,
          service.loadModelFromDescriptor(fd, gpuParams),
        );
      } finally {
        closeDescriptor(fd);
      }
    }

    for (final (publisher, metadata) in <(String, Map<String, String>)>[
      (
        'unsloth',
        {
          'general.name': 'Qwen3.5-0.8B',
          'general.basename': 'Qwen3.5-0.8B',
          'general.size_label': '0.8B',
        },
      ),
      (
        'ggml-org',
        {
          'general.name': 'Qwen3.5 0.8B',
          'general.basename': 'Qwen3.5',
          'general.size_label': '0.8B',
        },
      ),
      ('a name alone', {'general.name': 'Qwen3.5-0.8B'}),
      ('a basename alone', {'general.basename': 'Qwen3.5-0.8B'}),
      ('an underscored name', {'general.name': 'Qwen_Qwen3.5_0.8B'}),
      (
        'a basename and size label with another name',
        {
          'general.name': 'Edge Assistant',
          'general.basename': 'Qwen3.5',
          'general.size_label': '0.8B',
        },
      ),
    ]) {
      test('keeps the projector on the CPU for $publisher metadata', () {
        expect(loadedProjectorUsesGpu(metadata: metadata), isFalse);
      });
    }

    for (final (label, metadata) in <(String, Map<String, String>)>[
      (
        'Qwen3.5 2B',
        {
          'general.name': 'Qwen3.5 2B',
          'general.basename': 'Qwen3.5',
          'general.size_label': '2B',
        },
      ),
      (
        'Qwen3.5 9B',
        {
          'general.name': 'Qwen3.5-9B',
          'general.basename': 'Qwen3.5-9B',
          'general.size_label': '9B',
        },
      ),
      ('Qwen3.5 10.8B', {'general.name': 'Qwen3.5 10.8B'}),
      ('Llama 3.2 3B', {'general.name': 'Llama-3.2-3B'}),
      (
        'a 0.8B model of another family',
        {
          'general.name': 'Gemma 0.8B',
          'general.basename': 'Gemma',
          'general.size_label': '0.8B',
        },
      ),
    ]) {
      test('leaves $label on the GPU', () {
        expect(loadedProjectorUsesGpu(metadata: metadata), isTrue);
      });
    }

    test('leaves a descriptor model without names on the GPU', () {
      expect(loadedProjectorUsesGpu(), isTrue);
    });

    test('leaves a Qwen3.5-0.8B descriptor model on the GPU off Android', () {
      expect(
        loadedProjectorUsesGpu(
          android: false,
          metadata: {'general.name': 'Qwen3.5-0.8B'},
        ),
        isTrue,
      );
    });

    test('keeps the descriptor-loaded projector on RPC on Android', () {
      expect(
        loadedProjectorUsesGpu(
          backend: GpuBackend.rpc,
          metadata: {'general.name': 'Qwen3.5-0.8B'},
        ),
        isTrue,
      );
    });

    test('leaves a path-loaded model to the file-name rule', () {
      expect(
        loadedProjectorUsesGpu(
          metadata: {'general.name': 'Qwen3.5-0.8B'},
          byDescriptor: false,
        ),
        isTrue,
      );
    });

    for (final android in [true, false]) {
      test('a name that is not UTF-8 matches nothing and still loads '
          '(Android: $android)', () {
        expect(
          loadedProjectorUsesGpu(
            android: android,
            metadata: {'general.name': 'QQ'},
            patch: (file) {
              final bytes = file.readAsBytesSync();
              final at = _indexOf(bytes, 'QQ'.codeUnits);
              expect(at, isNonNegative);
              bytes.setRange(at, at + 2, [0xC3, 0x28]);
              file.writeAsBytesSync(bytes);
            },
          ),
          isTrue,
        );
      });
    }
  });
}

int _indexOf(List<int> bytes, List<int> pattern) {
  for (var i = 0; i + pattern.length <= bytes.length; i++) {
    var match = true;
    for (var j = 0; j < pattern.length && match; j++) {
      match = bytes[i + j] == pattern[j];
    }
    if (match) return i;
  }
  return -1;
}

class _ProjectorPlacementService extends LlamaCppService {
  _ProjectorPlacementService({
    required GpuBackend backend,
    super.isAndroid,
    super.objectCalls,
  }) : super(
         deviceTypes: (_) => [
           ggml_backend_dev_type.GGML_BACKEND_DEVICE_TYPE_GPU.value,
         ],
         registeredDevices: () => [
           GgmlDeviceEntry(
             name: backend == GpuBackend.rpc ? 'RPC0' : 'Vulkan0',
             registry: backend == GpuBackend.rpc ? 'RPC' : 'Vulkan',
             type: ggml_backend_dev_type.GGML_BACKEND_DEVICE_TYPE_GPU.value,
             device: backend == GpuBackend.rpc ? _rpcDevice : null,
           ),
         ],
         backendDevices: (requested) =>
             requested == GpuBackend.rpc ? [_rpcDevice] : null,
         vulkanDeviceProbe: () => VulkanDeviceProbe.devices([
           VulkanDeviceFacts(
             name: 'Mali-G715',
             deviceType: 1,
             instanceApiVersion: VulkanDeviceFacts.vulkan12,
             apiVersion: VulkanDeviceFacts.vulkan12,
             subgroupSize: 32,
           ),
         ]),
         linuxVulkanProbe: () => null,
       );

  static final _rpcDevice = ggml_backend_dev_t.fromAddress(0x1000);
}
