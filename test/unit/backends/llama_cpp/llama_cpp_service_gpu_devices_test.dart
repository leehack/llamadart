@TestOn('vm')
library;

import 'dart:ffi';
import 'dart:io';
import 'dart:mirrors';

import 'package:ffi/ffi.dart';
import 'package:llamadart/llamadart.dart';
import 'package:llamadart/src/backends/llama_cpp/bindings.dart';
import 'package:llamadart/src/backends/llama_cpp/build_identity.dart';
import 'package:llamadart/src/backends/llama_cpp/exit_teardown_api.dart';
import 'package:llamadart/src/backends/llama_cpp/gpu_device_placement.dart';
import 'package:llamadart/src/backends/llama_cpp/llama_cpp_service.dart';
import 'package:llamadart/src/backends/llama_cpp/load_device_selection.dart';
import 'package:llamadart/src/backends/llama_cpp/vulkan_device_probe.dart';
import 'package:test/test.dart';

import '../../../support/host_module_loader.dart';
import '../../../support/recording_allocator.dart';
import '../../../support/recording_exit_teardown.dart';
import '../../../support/synthetic_decision_head.dart';
import '../../../support/synthetic_embedding_gguf.dart';

const _load = 'llama_dart_model_load_from_file';
final int _gpu = ggml_backend_dev_type.GGML_BACKEND_DEVICE_TYPE_GPU.value;

GgmlDeviceEntry _fake(String name, String registry, int address) =>
    GgmlDeviceEntry(
      name: name,
      registry: registry,
      description: name,
      type: _gpu,
      device: Pointer.fromAddress(address),
    );

Object? _private(LlamaCppService service, String field) {
  final owner = reflectClass(LlamaCppService).owner as LibraryMirror;
  return reflect(
    service,
  ).getField(MirrorSystem.getSymbol(field, owner)).reflectee;
}

T _invokePrivate<T>(
  LlamaCppService service,
  String method,
  List<Object?> args, [
  Map<Symbol, Object?> named = const {},
]) {
  final owner = reflectClass(LlamaCppService).owner as LibraryMirror;
  return reflect(
        service,
      ).invoke(MirrorSystem.getSymbol(method, owner), args, named).reflectee
      as T;
}

void _setPrivate(LlamaCppService service, String field, Object? value) {
  final owner = reflectClass(LlamaCppService).owner as LibraryMirror;
  reflect(service).setField(MirrorSystem.getSymbol(field, owner), value);
}

Object? _loadDraft(LlamaCppService service, int target, String model) {
  final owner = reflectClass(LlamaCppService).owner as LibraryMirror;
  return reflect(service)
      .invoke(
        MirrorSystem.getSymbol('_loadSpeculativeDraftModel', owner),
        [target, model, 'Draft model'],
        {#loadMtp: false},
      )
      .reflectee;
}

// Fake devices must never reach llama.cpp: tests either stop before the load
// or replace its device params at the recording boundary with a CPU load.
// The injected devices and loader availability describe the same synthetic host.
void main() {
  late Directory dir;
  late String model;
  late RecordingExitTeardown recorder;
  late LlamaCppService service;
  late RecordingAllocator allocator;

  void start({
    bool? isAndroid,
    bool registryUnavailable = false,
    List<GgmlDeviceEntry> Function()? registeredDevices,
    VulkanDeviceProbe probe = const VulkanDeviceProbe.unavailable('test'),
    bool Function(GgmlDeviceEntry device)? splitBufferTypeProbe,
    List<ggml_backend_dev_t>? Function(GpuBackend backend)? backendDevices,
    List<int> Function(GpuBackend backend)? deviceTypes,
  }) {
    allocator = RecordingAllocator();
    recorder = RecordingExitTeardown(
      ExitTeardownApi.tryResolve(isWindows: Platform.isWindows)!,
    );
    service = LlamaCppService(
      isAndroid: isAndroid,
      isWindows: registryUnavailable ? true : null,
      windowsModules: Platform.isWindows ? null : HostModuleLoader(),
      isMacosX64: false,
      // Only the registry lookup simulates Windows; native assets use the host.
      buildIdentity: registryUnavailable
          ? () => readNativeBuildIdentity(isWindows: Platform.isWindows)
          : null,
      objectCalls: LlamaCppObjectCalls.tracked(
        recorder.api,
        isWindows: Platform.isWindows,
      ),
      registeredDevices: registeredDevices,
      vulkanDeviceProbe: () => probe,
      linuxVulkanProbe: () => null,
      splitBufferTypeProbe: splitBufferTypeProbe,
      backendDevices: backendDevices,
      deviceTypes: deviceTypes,
      modelLoadAllocator: allocator,
    );
    if (registryUnavailable) {
      // Windows prefers the bound fallbacks, so the fixture can hide the
      // host's real devices without replacing the service's registry reader.
      _setPrivate(
        service,
        '_ggmlFallbackLookupSearchKey',
        'windows-code-assets',
      );
      _setPrivate(service, '_ggmlBackendRegCountFallback', () => 1);
      // The real registry can be empty, where ggml aborts on any index.
      _setPrivate(service, '_ggmlBackendRegGetFallback', (int _) => nullptr);
      _setPrivate(service, '_ggmlBackendDevCountFallback', () => 0);
      _invokePrivate<int>(service, '_ggmlRegistryFallbackOr', [
        0,
        () => throw ArgumentError('missing registry symbol'),
        () => null,
      ]);
    }
    service.initializeBackend();
  }

  Matcher refused(Object message) => throwsA(
    isA<LlamaUnsupportedException>().having(
      (e) => e.message,
      'message',
      allOf(contains('llama.cpp multi-GPU placement'), message),
    ),
  );

  setUp(() {
    dir = Directory.systemTemp.createTempSync('llamadart_gpu_devices_');
    model = writeSyntheticLlamaGguf('${dir.path}/model.gguf').path;
  });

  tearDown(() {
    service.dispose();
    dir.deleteSync(recursive: true);
  });

  test('a device index the host does not have is refused before the '
      'load', () {
    start(registeredDevices: () => [_fake('CUDA0', 'CUDA', 0x1000)]);
    expect(
      () => service.loadModel(model, const ModelParams(gpuDevices: [0, 1])),
      refused(contains('this host has 1 (CUDA0)')),
    );
    expect(recorder.calls, isNot(contains(_load)));
  });

  test('a split for another device count is refused before the load', () {
    start(
      registeredDevices: () => [
        _fake('CUDA0', 'CUDA', 0x1000),
        _fake('CUDA1', 'CUDA', 0x2000),
      ],
    );
    expect(
      () => service.loadModel(model, const ModelParams(tensorSplit: [1])),
      refused(contains('tensorSplit holds 1 proportions')),
    );
    expect(recorder.calls, isNot(contains(_load)));
  });

  test('several GPU backends under auto are refused before the load', () {
    start(
      registeredDevices: () => [
        _fake('CUDA0', 'CUDA', 0x1000),
        _fake('Vulkan0', 'Vulkan', 0x2000),
      ],
    );
    expect(
      () => service.loadModel(model, const ModelParams(gpuDevices: [0])),
      refused(contains('more than one GPU backend')),
    );
    expect(recorder.calls, isNot(contains(_load)));
  });

  test('a listed Vulkan device ggml-vulkan cannot drive is refused instead '
      'of left out', () {
    const vulkan11 = 1 << 22 | 1 << 12;
    start(
      registeredDevices: () => [
        _fake('Vulkan0', 'Vulkan', 0x1000),
        _fake('Vulkan1', 'Vulkan', 0x2000),
      ],
      probe: const VulkanDeviceProbe.devices([
        VulkanDeviceFacts(
          name: 'Vulkan0',
          deviceType: 2,
          instanceApiVersion: VulkanDeviceFacts.vulkan12,
          apiVersion: vulkan11,
          subgroupSize: 32,
        ),
        VulkanDeviceFacts(
          name: 'Vulkan1',
          deviceType: 2,
          instanceApiVersion: VulkanDeviceFacts.vulkan12,
          apiVersion: VulkanDeviceFacts.vulkan12,
          subgroupSize: 32,
        ),
      ]),
    );
    expect(
      () => service.loadModel(model, const ModelParams(gpuDevices: [0])),
      refused(contains('Vulkan 1.2')),
    );
    expect(recorder.calls, isNot(contains(_load)));
  });

  test('a load that falls back to the CPU is refused instead', () {
    const vulkan11 = 1 << 22 | 1 << 12;
    start(
      registeredDevices: () => [_fake('Vulkan0', 'Vulkan', 0x1000)],
      probe: const VulkanDeviceProbe.devices([
        VulkanDeviceFacts(
          name: 'Vulkan0',
          deviceType: 2,
          instanceApiVersion: VulkanDeviceFacts.vulkan12,
          apiVersion: vulkan11,
          subgroupSize: 32,
        ),
      ]),
    );
    expect(
      () => service.loadModel(model, const ModelParams(tensorSplit: [1])),
      refused(allOf(contains('no usable GPU'), contains('run on the CPU'))),
    );
    expect(recorder.calls, isNot(contains(_load)));
  });

  test('the listed devices and split reach llama.cpp and the backend '
      'name', () {
    start();
    final gpus = service.listGpuDevices();
    if (gpus.isEmpty) {
      markTestSkipped('No GPU device on this host.');
      return;
    }
    final first = gpus.first;
    final oneBackend = gpus.every(
      (gpu) =>
          gpu.backend == first.backend || gpu.type == GpuDeviceType.accelerator,
    );
    // Under auto without a list llama.cpp picks the devices itself, so the
    // load lists none; the placement must list the chosen one.
    service.loadModel(
      model,
      ModelParams(
        preferredBackend: oneBackend ? GpuBackend.auto : first.backend,
        gpuDevices: const [0],
        tensorSplit: const [2],
      ),
    );
    expect(recorder.loadDevices.single, hasLength(1));
    expect(recorder.loadDevices.single, isNot(contains(0)));
    expect(recorder.loadTensorSplits.single, [2.0]);
    expect(service.getActiveBackendName(), endsWith('(${first.name})'));

    service.loadModel(model, const ModelParams());
    expect(recorder.loadTensorSplits.last, isNull);
    allocator.expectAllFreed();
  });

  test(
    'a speculative draft model loads on the target devices and split',
    () async {
      start();
      final gpus = service.listGpuDevices();
      if (gpus.isEmpty) {
        markTestSkipped('No GPU device on this host.');
        return;
      }
      final params = ModelParams(
        contextSize: 256,
        preferredBackend: gpus.first.backend,
        gpuDevices: const [0],
        tensorSplit: const [2],
      );
      final target = service.loadModel(model, params);
      final context = service.createContext(target, params);
      final cancel = calloc<Int8>();
      try {
        await service
            .generate(
              context,
              'abababab',
              GenerationParams(
                maxTokens: 4,
                temp: 0,
                penalty: 1,
                speculativeDecodingConfig:
                    SpeculativeDecodingConfig.draftSimple(
                      // ignore: deprecated_member_use_from_same_package
                      draftModelPath: model,
                      draftTokenMax: 2,
                    ),
              ),
              cancel.address,
            )
            .drain<void>();
      } finally {
        calloc.free(cancel);
      }
      expect(recorder.loadDevices, hasLength(2));
      expect(recorder.loadDevices.last, recorder.loadDevices.first);
      expect(recorder.loadTensorSplits, [
        [2.0],
        [2.0],
      ]);
      allocator.expectAllFreed();
    },
  );

  test('a draft of a row-split target on the CPU loads on the CPU in layer '
      'mode with an empty device list', () {
    start();
    const target = 7;
    // A host with no GPU backend loads such a target with no device list and
    // reports the CPU; the draft load is all that is under test. A host with a
    // GPU stands in for one that registered it after the target loaded.
    (_private(service, '_modelLoadParams') as Map<int, ModelParams>)[target] =
        const ModelParams(gpuLayers: 0, splitMode: ModelSplitMode.row);
    (_private(service, '_modelBackendNames') as Map<int, String>)[target] =
        'CPU';
    _loadDraft(service, target, model);
    expect(recorder.loadDevices, [<int>[]]);
    expect(recorder.loadSplitModes, [ModelSplitMode.layer.llamaCppValue]);
    allocator.expectAllFreed();
  });

  test('on a host with no GPU, a row-split target reports 0 GPU layers and its '
      'draft loads', () {
    start();
    if (!_invokePrivate<bool>(service, '_registryShowsNoGpuDevice', const [])) {
      markTestSkipped('This host has a GPU, and row split is refused on it.');
      return;
    }
    final target = service.loadModel(
      model,
      const ModelParams(contextSize: 256, splitMode: ModelSplitMode.row),
    );
    expect(service.getResolvedGpuLayers(), 0);
    expect(_loadDraft(service, target, model), isNotNull);
    allocator.expectAllFreed();
  });

  group('the device list of an explicit backend is freed', () {
    const vulkan11 = 1 << 22 | 1 << 12;
    const target = 7;
    final v0 = _fake('Vulkan0', 'Vulkan', 0x1000);
    final v1 = _fake('Vulkan1', 'Vulkan', 0x2000);
    const tooOld = VulkanDeviceFacts(
      name: 'Vulkan0',
      deviceType: 2,
      instanceApiVersion: VulkanDeviceFacts.vulkan12,
      apiVersion: vulkan11,
      subgroupSize: 32,
    );
    const usable = VulkanDeviceFacts(
      name: 'Vulkan1',
      deviceType: 2,
      instanceApiVersion: VulkanDeviceFacts.vulkan12,
      apiVersion: VulkanDeviceFacts.vulkan12,
      subgroupSize: 32,
    );
    const vulkanLoad = ModelParams(
      contextSize: 256,
      preferredBackend: GpuBackend.vulkan,
      gpuLayers: 99,
    );

    void startOnVulkan(
      List<GgmlDeviceEntry> devices, {
      VulkanDeviceProbe probe = const VulkanDeviceProbe.unavailable('test'),
      List<int> Function(GpuBackend backend)? deviceTypes,
    }) {
      start(
        registeredDevices: () => devices,
        backendDevices: (backend) => backend == GpuBackend.vulkan
            ? [for (final device in devices) device.device!]
            : null,
        probe: probe,
        deviceTypes: deviceTypes,
      );
    }

    void seedVulkanTarget(ModelParams params) {
      (_private(service, '_modelLoadParams') as Map<int, ModelParams>)[target] =
          params;
      (_private(service, '_modelBackendNames') as Map<int, String>)[target] =
          'Vulkan';
      (_private(service, '_modelResolvedGpuLayers') as Map<int, int>)[target] =
          99;
    }

    tearDown(() => allocator.expectAllFreed());

    test('when ComputeDevice.gpu finds no GPU', () {
      startOnVulkan(
        [v0],
        deviceTypes: (_) => [
          ggml_backend_dev_type.GGML_BACKEND_DEVICE_TYPE_CPU.value,
        ],
      );
      expect(
        () => service.loadModel(
          model,
          vulkanLoad.copyWith(device: ComputeDevice.gpu),
        ),
        throwsA(isA<LlamaUnsupportedException>()),
      );
      expect(allocator.allocations, 1);
    });

    test('when Vulkan is refused and the load falls back to the CPU', () {
      startOnVulkan([v0], probe: const VulkanDeviceProbe.devices([tooOld]));
      service.loadModel(model, vulkanLoad);
      expect(recorder.loadGpuLayers, [0]);
    });

    test('when the usable Vulkan devices replace it', () {
      startOnVulkan([
        v0,
        v1,
      ], probe: const VulkanDeviceProbe.devices([tooOld, usable]));
      recorder.fail = (name) => name == _load;
      expect(() => service.loadModel(model, vulkanLoad), throwsException);
      expect(recorder.loadDevices, [
        [v1.device!.address],
      ]);
    });

    test('when the MoE cache is refused', () {
      startOnVulkan([v0]);
      expect(
        () => service.loadModel(
          model,
          vulkanLoad.copyWith(moeCacheBytes: 1 << 30),
        ),
        throwsA(
          isA<LlamaUnsupportedException>().having(
            (e) => e.message,
            'message',
            contains('moeCacheBytes'),
          ),
        ),
      );
    });

    test('when placement is refused', () {
      startOnVulkan([v0]);
      expect(
        () => service.loadModel(
          model,
          vulkanLoad.copyWith(gpuDevices: const [5]),
        ),
        refused(contains('this host has 1')),
      );
    });

    test('when the usable Vulkan devices replace it for a draft', () {
      startOnVulkan([
        v0,
        v1,
      ], probe: const VulkanDeviceProbe.devices([tooOld, usable]));
      seedVulkanTarget(vulkanLoad);
      recorder.fail = (name) => name == _load;
      expect(() => _loadDraft(service, target, model), throwsException);
      expect(recorder.loadDevices, [
        [v1.device!.address],
      ]);
    });

    test('and a draft of a row-split target on a GPU stays in row mode', () {
      startOnVulkan([v1]);
      seedVulkanTarget(vulkanLoad.copyWith(splitMode: ModelSplitMode.row));
      recorder.fail = (name) => name == _load;
      expect(() => _loadDraft(service, target, model), throwsException);
      expect(recorder.loadSplitModes, [ModelSplitMode.row.llamaCppValue]);
    });

    test('when placement is refused for a draft', () {
      startOnVulkan([v0]);
      seedVulkanTarget(vulkanLoad.copyWith(gpuDevices: const [5]));
      expect(
        () => _loadDraft(service, target, model),
        refused(contains('this host has 1')),
      );
      expect(recorder.calls, isNot(contains(_load)));
    });
  });

  test('a listed explicit backend keeps its layers on a host with no GPU, as '
      'BLAS does', () {
    final blas = _fake('BLAS', 'BLAS', 0x1000);
    start(
      registeredDevices: () => [blas],
      backendDevices: (backend) =>
          backend == GpuBackend.blas ? [blas.device!] : null,
      deviceTypes: (_) => [
        ggml_backend_dev_type.GGML_BACKEND_DEVICE_TYPE_ACCEL.value,
      ],
    );
    final modules = Directory('${dir.path}/modules')..createSync();
    _setPrivate(service, '_backendModuleDirectory', modules.path);
    recorder.fail = (name) => name == _load;
    expect(
      () => service.loadModel(
        model,
        const ModelParams(
          contextSize: 256,
          preferredBackend: GpuBackend.blas,
          gpuLayers: 99,
        ),
      ),
      throwsException,
    );
    expect(recorder.loadGpuLayers, [99]);
    expect(recorder.loadDevices, [
      [blas.device!.address],
    ]);
    allocator.expectAllFreed();
  });

  test('a load refused at placement allocates no tensor overrides', () {
    start(registeredDevices: () => [_fake('CUDA0', 'CUDA', 0x1000)]);
    expect(
      () => service.loadModel(
        model,
        const ModelParams(cpuMoeLayers: 1, gpuDevices: [0, 1]),
      ),
      refused(contains('this host has 1 (CUDA0)')),
    );
    expect(recorder.calls, isNot(contains(_load)));
    expect(allocator.allocations, 0);
  });

  test('tensor overrides and the model path are freed after the load', () {
    start();
    expect(
      () => service.loadModel(
        model,
        const ModelParams(gpuLayers: 0, cpuMoeLayers: 1),
      ),
      throwsA(isA<LlamaUnsupportedException>()),
    );
    expect(recorder.loadTensorOverrides.single, isNotEmpty);
    // The model path, the override list and its pattern.
    expect(allocator.allocations, 3);
    allocator.expectAllFreed();
  });

  group('row split', () {
    Matcher refusedRow(String device) => throwsA(
      isA<LlamaUnsupportedException>().having(
        (e) => e.message,
        'message',
        allOf(
          contains('ModelSplitMode.row'),
          contains('split buffer'),
          contains(device),
          contains('ModelSplitMode.layer'),
        ),
      ),
    );

    test('on a device whose backend has no split buffers is refused before '
        'the load', () {
      start();
      expect(
        () => service.loadModel(
          model,
          const ModelParams(
            preferredBackend: GpuBackend.cpu,
            splitMode: ModelSplitMode.row,
          ),
        ),
        refusedRow('CPU'),
      );
      expect(recorder.calls, isNot(contains(_load)));
      allocator.expectAllFreed();
    });

    test('on GPUs llama.cpp selects by itself is refused before the load', () {
      final probed = <String>[];
      start(
        registeredDevices: () => [
          _fake('Vulkan0', 'Vulkan', 0x1000),
          _fake('Vulkan1', 'Vulkan', 0x2000),
        ],
        splitBufferTypeProbe: (device) {
          probed.add(device.name);
          return false;
        },
      );
      expect(
        () => service.loadModel(
          model,
          const ModelParams(splitMode: ModelSplitMode.row),
        ),
        refusedRow('Vulkan0 (Vulkan)'),
      );
      expect(probed, ['Vulkan0']);
      expect(recorder.calls, isNot(contains(_load)));
    });

    test('on listed GPUs probes the listed ones before the split is '
        'allocated', () {
      final probed = <String>[];
      start(
        registeredDevices: () => [
          _fake('Vulkan0', 'Vulkan', 0x1000),
          _fake('Vulkan1', 'Vulkan', 0x2000),
        ],
        splitBufferTypeProbe: (device) {
          probed.add(device.name);
          return device.name == 'Vulkan1';
        },
      );
      expect(
        () => service.loadModel(
          model,
          const ModelParams(
            splitMode: ModelSplitMode.row,
            gpuDevices: [1, 0],
            tensorSplit: [1, 1],
          ),
        ),
        refusedRow('Vulkan0 (Vulkan)'),
      );
      expect(probed, ['Vulkan1', 'Vulkan0']);
      expect(recorder.calls, isNot(contains(_load)));
      // Only the device list, freed on the refusal: no split, no model path.
      expect(allocator.allocations, 1);
      allocator.expectAllFreed();
    });

    test('on GPUs llama.cpp selects by itself probes all of them, whatever '
        'the main GPU', () {
      final probed = <String>[];
      start(
        registeredDevices: () => [
          _fake('Vulkan0', 'Vulkan', 0x1000),
          _fake('Vulkan1', 'Vulkan', 0x2000),
        ],
        splitBufferTypeProbe: (device) {
          probed.add(device.name);
          return device.name == 'Vulkan0';
        },
      );
      expect(
        () => service.loadModel(
          model,
          const ModelParams(splitMode: ModelSplitMode.row, mainGpu: 1),
        ),
        refusedRow('Vulkan1 (Vulkan)'),
      );
      expect(probed, ['Vulkan0', 'Vulkan1']);
      expect(recorder.calls, isNot(contains(_load)));
    });

    test('leaves a device it cannot read to llama.cpp', () {
      start();
      for (final device in [null, nullptr]) {
        expect(
          _invokePrivate<bool>(service, '_hasSplitBufferType', [
            GgmlDeviceEntry(
              name: 'GPU0',
              registry: 'Vulkan',
              description: 'GPU0',
              type: _gpu,
              device: device,
            ),
          ]),
          isTrue,
        );
      }
    });

    test('on devices with split buffers goes on to the load', () {
      final gpu = _fake('CUDA0', 'CUDA', 0x1000);
      start(
        registeredDevices: () => [gpu],
        backendDevices: (_) => [gpu.device!],
        splitBufferTypeProbe: (_) => true,
      );
      recorder.fail = (name) => name == _load;
      expect(
        () => service.loadModel(
          model,
          const ModelParams(
            preferredBackend: GpuBackend.cuda,
            splitMode: ModelSplitMode.row,
          ),
        ),
        throwsA(isNot(isA<LlamaUnsupportedException>())),
      );
      expect(recorder.calls, contains(_load));
      allocator.expectAllFreed();
    });

    test('is not probed in layer mode', () {
      var listed = 0;
      start(
        registeredDevices: () {
          listed++;
          return const [];
        },
        splitBufferTypeProbe: (_) => fail('probed'),
      );
      service.loadModel(
        model,
        const ModelParams(preferredBackend: GpuBackend.cpu),
      );
      expect(recorder.calls, contains(_load));
      expect(listed, 0);
    });
  });

  group('non-finite tensor split sum', () {
    for (final initialList in [false, true]) {
      for (final draft in [false, true]) {
        test(
          '${draft ? 'draft' : 'main'} load frees '
          '${initialList ? 'a replaced' : 'a new'} device list before refusal',
          () {
            final devices = [
              _fake('CUDA0', 'CUDA', 0x1000),
              _fake('CUDA1', 'CUDA', 0x2000),
            ];
            start(
              registeredDevices: () => devices,
              backendDevices: (_) => initialList
                  ? [for (final entry in devices) entry.device!]
                  : const [],
              deviceTypes: (_) => [_gpu],
            );
            _setPrivate(service, '_backendModuleDirectory', null);
            recorder.fail = (name) => name == _load;
            final params = ModelParams(
              preferredBackend: GpuBackend.cuda,
              gpuDevices: const [0, 1],
              tensorSplit: const [1.7e308, 1.7e308],
              cpuMoeLayers: draft ? 0 : 1,
            );
            Object? failure;
            try {
              if (draft) {
                const target = 7;
                (_private(service, '_modelLoadParams')
                        as Map<int, ModelParams>)[target] =
                    params;
                (_private(service, '_modelBackendNames')
                        as Map<int, String>)[target] =
                    'CUDA';
                (_private(service, '_modelResolvedGpuLayers')
                        as Map<int, int>)[target] =
                    99;
                _loadDraft(service, target, model);
              } else {
                service.loadModel(model, params);
              }
            } catch (error) {
              failure = error;
            }
            expect(recorder.calls, isNot(contains(_load)));
            expect(
              allocator.byteCounts,
              List.filled(
                initialList ? 2 : 1,
                3 * sizeOf<ggml_backend_dev_t>(),
              ),
              reason:
                  'only device lists precede refusal; split, override '
                  'patterns and model path must not allocate',
            );
            allocator.expectAllFreed();
            expect(
              failure,
              isA<LlamaArgumentException>()
                  .having((error) => error.name, 'name', 'tensorSplit')
                  .having(
                    (error) => error.message,
                    'message',
                    contains('finite sum'),
                  ),
            );
          },
        );
      }
    }
  });

  test('the tensor split holds llama_max_devices() floats', () {
    start();
    final array = _invokePrivate<Pointer<Float>>(
      service,
      '_createTensorSplit',
      [
        GpuDevicePlacement(
          devices: [_fake('CUDA0', 'CUDA', 0x1000)],
          tensorSplit: const [2],
        ),
      ],
    );
    final maxDevices = llama_max_devices();
    try {
      expect(allocator.byteCounts, [maxDevices * sizeOf<Float>()]);
      expect(
        [for (var i = 0; i < maxDevices; i++) array[i]],
        [2, ...List.filled(maxDevices - 1, 0)],
      );
    } finally {
      allocator.free(array);
    }
    allocator.expectAllFreed();
  });

  group('decision heads and projectors of a placed model', () {
    const handle = 7;
    final cuda0 = _fake('CUDA0', 'CUDA', 0x1000);
    final cuda1 = _fake('CUDA1', 'CUDA', 0x2000);
    final cuda2 = _fake('CUDA2', 'CUDA', 0x3000);

    void place(ModelParams params, List<GgmlDeviceEntry> devices) {
      start(registeredDevices: () => [cuda0, cuda1, cuda2]);
      (_private(service, '_modelLoadParams') as Map<int, ModelParams>)[handle] =
          params;
      (_private(service, '_modelBackendNames') as Map<int, String>)[handle] =
          'CUDA (${devices.map((device) => device.name).join(', ')})';
      (_private(service, '_modelPlacements')
          as Map<int, GpuDevicePlacement>)[handle] = GpuDevicePlacement(
        devices: devices,
      );
      (_private(service, '_modelToMtmdUseGpu') as Map<int, bool>)[handle] =
          true;
    }

    ggml_backend_dev_t? headDevice() => _invokePrivate<ggml_backend_dev_t?>(
      service,
      '_decisionHeadDevice',
      [handle],
    );
    mtmd_context_params projectorParams() =>
        _invokePrivate<mtmd_context_params>(service, '_mtmdContextParamsFor', [
          handle,
        ]);

    test('run on the listed device mainGpu names', () {
      place(const ModelParams(gpuDevices: [2, 1], mainGpu: 1), [cuda2, cuda1]);
      expect(headDevice(), cuda1.device);
      expect(projectorParams().use_gpu, isTrue);
      expect(projectorParams().device, cuda1.device);
    });

    test('run on the first listed device, not on an excluded one', () {
      place(const ModelParams(gpuDevices: [2]), [cuda2]);
      expect(headDevice(), cuda2.device);
      expect(projectorParams().device, cuda2.device);
    });

    test('a projector the load keeps on the CPU names no device', () {
      place(const ModelParams(gpuDevices: [2]), [cuda2]);
      (_private(service, '_modelToMtmdUseGpu') as Map<int, bool>)[handle] =
          false;
      expect(projectorParams().use_gpu, isFalse);
      expect(projectorParams().device, nullptr);
    });

    test('without a listed GPU run on the CPU', () {
      final accel = GgmlDeviceEntry(
        name: 'ACCEL0',
        registry: 'CUDA',
        type: ggml_backend_dev_type.GGML_BACKEND_DEVICE_TYPE_ACCEL.value,
        device: Pointer.fromAddress(0x4000),
      );
      place(const ModelParams(gpuDevices: [0]), [accel]);
      expect(headDevice(), isNull);
      expect(projectorParams().use_gpu, isFalse);
      expect(projectorParams().device, nullptr);
    });

    test('forget the placement with the model', () {
      place(const ModelParams(gpuDevices: [2]), [cuda2]);
      service.freeModel(handle);
      expect(_private(service, '_modelPlacements'), isEmpty);
    });

    test('without a placement keep the default choice', () {
      start(registeredDevices: () => [cuda0, cuda1, cuda2]);
      (_private(service, '_modelLoadParams') as Map<int, ModelParams>)[handle] =
          const ModelParams(mainGpu: 1);
      (_private(service, '_modelBackendNames') as Map<int, String>)[handle] =
          'CUDA';
      expect(headDevice(), cuda1.device);
      expect(projectorParams().use_gpu, isTrue);
      expect(projectorParams().device, nullptr);
    });
  });

  group('placement retained by a successful load without a host GPU', () {
    final gpu = _fake('CUDA0', 'CUDA', 0x1000);
    final igpu = GgmlDeviceEntry(
      name: 'CUDA1',
      registry: 'CUDA',
      type: ggml_backend_dev_type.GGML_BACKEND_DEVICE_TYPE_IGPU.value,
      device: Pointer.fromAddress(0x2000),
    );
    final accel = GgmlDeviceEntry(
      name: 'ACCEL0',
      registry: 'CUDA',
      type: ggml_backend_dev_type.GGML_BACKEND_DEVICE_TYPE_ACCEL.value,
      device: Pointer.fromAddress(0x3000),
    );

    void cpuFixtureLoad() {
      start(
        registeredDevices: () => [gpu, igpu, accel],
        backendDevices: (_) => [gpu.device!, igpu.device!, accel.device!],
        deviceTypes: (_) => [_gpu],
      );
      recorder.modelLoad = (path, params) {
        // Preserve the real service's resolution and storage, but keep the
        // synthetic native fixture independent of GPU hardware and pointers.
        params.devices = nullptr;
        params.tensor_split = nullptr;
        params.n_gpu_layers = 0;
        return recorder.real.modelLoadFromFile(path, params);
      };
    }

    void expectAuxiliary(int handle, ggml_backend_dev_t? expected) {
      expect(
        _invokePrivate<ggml_backend_dev_t?>(service, '_decisionHeadDevice', [
          handle,
        ]),
        expected,
      );
      final projector = _invokePrivate<mtmd_context_params>(
        service,
        '_mtmdContextParamsFor',
        [handle],
      );
      expect(projector.use_gpu, expected != null);
      expect(projector.device, expected ?? nullptr);
    }

    for (final (label, indices, mainGpu, expected) in [
      ('GPU subset', [0], 1, gpu.device),
      ('iGPU reordered list', [1, 0], 0, igpu.device),
      ('negative mainGpu uses first listed GPU', [1, 0], -1, igpu.device),
      ('GPU after accelerator', [2, 0, 1], 0, gpu.device),
      ('iGPU after accelerator', [2, 0, 1], 1, igpu.device),
      ('accelerator-only CPU fallback', [2], 0, null),
      ('tensor split without device list', null, 1, igpu.device),
    ]) {
      test(label, () {
        cpuFixtureLoad();
        final handle = service.loadModel(
          model,
          ModelParams(
            preferredBackend: GpuBackend.cuda,
            gpuDevices: indices,
            tensorSplit: indices == null ? const [1, 2, 3] : null,
            mainGpu: mainGpu,
          ),
        );
        expect(recorder.loadDevices.single, [
          for (final index in indices ?? [0, 1, 2])
            [gpu, igpu, accel][index].device!.address,
        ]);
        expect(
          recorder.loadTensorSplits.single,
          indices == null ? [1, 2, 3] : null,
        );
        expectAuxiliary(handle, expected);
        allocator.expectAllFreed();
      });
    }

    test(
      'freeing one model preserves another and a reload stores its own list',
      () {
        cpuFixtureLoad();
        int load(List<int>? indices) => service.loadModel(
          model,
          ModelParams(preferredBackend: GpuBackend.cuda, gpuDevices: indices),
        );
        final first = load([1]);
        final second = load([0]);
        expectAuxiliary(first, igpu.device);
        expectAuxiliary(second, gpu.device);
        service.freeModel(first);
        expectAuxiliary(second, gpu.device);
        final reloaded = load([2]);
        expect(reloaded, isNot(first));
        expectAuxiliary(reloaded, null);
        service.freeModel(second);
        service.freeModel(reloaded);
        final unplaced = load(null);
        final projector = _invokePrivate<mtmd_context_params>(
          service,
          '_mtmdContextParamsFor',
          [unplaced],
        );
        expect(projector.use_gpu, isTrue);
        expect(projector.device, nullptr);
      },
    );
  });

  group('model and auxiliary device selection', () {
    final cpu = GgmlDeviceEntry(
      name: 'CPU',
      registry: 'CPU',
      type: ggml_backend_dev_type.GGML_BACKEND_DEVICE_TYPE_CPU.value,
    );
    final blas = GgmlDeviceEntry(
      name: 'BLAS',
      registry: 'BLAS',
      type: ggml_backend_dev_type.GGML_BACKEND_DEVICE_TYPE_ACCEL.value,
      device: Pointer.fromAddress(0x4000),
    );
    final htp = _fake('HTP0', 'HTP', 0x3000);
    final openCl = _fake('GPUOpenCL', 'OpenCL', 0x2000);
    final openClAccelerator = GgmlDeviceEntry(
      name: 'OpenCL accelerator',
      registry: 'OpenCL',
      type: blas.type,
      device: blas.device,
    );
    final vulkan = GgmlDeviceEntry(
      name: 'Vulkan0',
      registry: 'Vulkan',
      description: 'Mali-G720',
      type: ggml_backend_dev_type.GGML_BACKEND_DEVICE_TYPE_IGPU.value,
      device: Pointer.fromAddress(0x1000),
    );
    late List<GgmlDeviceEntry> registered;

    void loadCpuFixture() {
      _setPrivate(service, '_backendModuleDirectory', null);
      recorder.modelLoad = (path, params) {
        params.devices = nullptr;
        params.n_gpu_layers = 0;
        params.main_gpu = -1;
        params.split_modeAsInt = ModelSplitMode.layer.llamaCppValue;
        return recorder.real.modelLoadFromFile(path, params);
      };
    }

    void startWith(
      List<GgmlDeviceEntry> devices, {
      bool isAndroid = false,
      VulkanDeviceProbe probe = const VulkanDeviceProbe.unavailable('test'),
    }) {
      registered = devices;
      start(
        isAndroid: isAndroid,
        registeredDevices: () => registered,
        backendDevices: (backend) => [
          for (final device in registered)
            if (device.registry.toLowerCase() == backend.name) device.device!,
        ],
        deviceTypes: (backend) => [
          for (final device in registered)
            if (backend == GpuBackend.auto ||
                device.registry.toLowerCase() == backend.name)
              device.type,
        ],
        probe: probe,
      );
      loadCpuFixture();
    }

    mtmd_context_params projector(int handle) =>
        _invokePrivate<mtmd_context_params>(service, '_mtmdContextParamsFor', [
          handle,
        ]);

    ggml_backend_dev_t? headDevice(int handle) =>
        _invokePrivate<ggml_backend_dev_t?>(service, '_decisionHeadDevice', [
          handle,
        ]);

    void expectCpuAuxiliaries(int handle) {
      expect(projector(handle).use_gpu, isFalse);
      expect(projector(handle).device, nullptr);
      expect(headDevice(handle), isNull);
    }

    LlamaLoadReport reportFor(int handle, ModelParams params) =>
        service.getLoadReport(service.createContext(handle, params))!;

    const diagnosticParams = ModelParams(
      contextSize: 64,
      numberOfThreads: 2,
      numberOfThreadsBatch: 2,
    );

    group('Adreno 750 OpenCL refusal', () {
      GgmlDeviceEntry openClWithDescription(String description) =>
          GgmlDeviceEntry(
            name: openCl.name,
            registry: openCl.registry,
            type: openCl.type,
            device: openCl.device,
            description: description,
          );

      final adreno750 = openClWithDescription('QUALCOMM Adreno(TM) 750');
      final unsupported = throwsA(
        isA<LlamaUnsupportedException>().having(
          (e) => e.message,
          'message',
          allOf(
            contains('Adreno 750'),
            contains('incorrect output'),
            contains('llamadart-native/issues/367'),
          ),
        ),
      );

      for (final (device, openClDevice) in [
        (ComputeDevice.auto, adreno750),
        (ComputeDevice.gpu, adreno750),
        (ComputeDevice.gpu, openClWithDescription('ADRENO 750')),
      ]) {
        test('refuses explicit OpenCL under ${device.name} '
            'on ${openClDevice.description}', () {
          startWith([cpu, openClDevice], isAndroid: true);
          expect(
            () => service.loadModel(
              model,
              diagnosticParams.copyWith(
                device: device,
                preferredBackend: GpuBackend.opencl,
              ),
            ),
            unsupported,
          );
          expect(recorder.calls, isNot(contains(_load)));
          allocator.expectAllFreed();
        });
      }

      for (final description in [
        'QUALCOMM Adreno(TM)', // Tab S9's OpenCL device description.
        'QUALCOMM Adreno(TM) 740',
        'QUALCOMM Adreno(TM) 830',
        'QUALCOMM Adreno(TM) 7500',
        'Intel(R) Arc(TM) A750 Graphics',
      ]) {
        test('allows explicit OpenCL on $description', () {
          startWith([cpu, openClWithDescription(description)], isAndroid: true);
          service.loadModel(
            model,
            diagnosticParams.copyWith(
              device: ComputeDevice.gpu,
              preferredBackend: GpuBackend.opencl,
            ),
          );
          expect(service.getActiveBackendName(), 'OpenCL');
        });
      }

      test('Android auto still loads on CPU with OpenCL registered', () {
        startWith([cpu, adreno750], isAndroid: true);
        final handle = service.loadModel(model, diagnosticParams);
        expect(service.getActiveBackendName(), 'CPU');
        expectCpuAuxiliaries(handle);
      });

      test('refuses OpenCL selected from the registry', () {
        startWith([cpu, adreno750]);
        expect(() => service.loadModel(model, diagnosticParams), unsupported);
        expect(recorder.calls, isNot(contains(_load)));
      });

      test('checks the OpenCL device again before loading a draft', () {
        startWith([cpu, openCl], isAndroid: true);
        final handle = service.loadModel(
          model,
          diagnosticParams.copyWith(preferredBackend: GpuBackend.opencl),
        );
        registered = [cpu, adreno750];
        expect(() => _loadDraft(service, handle, model), unsupported);
        expect(recorder.loadDevices, hasLength(1));
        allocator.expectAllFreed();
      });

      test('refuses OpenCL selected by the projector default', () {
        final cuda = _fake('CUDA0', 'CUDA', 0x5000);
        startWith([cpu, adreno750, cuda]);
        final handle = service.loadModel(
          model,
          diagnosticParams.copyWith(splitMode: ModelSplitMode.none, mainGpu: 1),
        );
        expect(service.getActiveBackendName(), 'CUDA');
        expect(() => projector(handle), unsupported);
      });
    });

    group('auto backend diagnostics', () {
      final cuda = _fake('CUDA0', 'CUDA', 0x5000);

      test('reports unmapped RPC and SYCL registries by name', () {
        startWith([
          cpu,
          _fake('SYCL0', 'SYCL', 0x6000),
          _fake('RPC0', 'RPC', 0x7000),
        ]);
        final handle = service.loadModel(model, diagnosticParams);
        expect(service.getActiveBackendName(), 'RPC, SYCL');
        expect(reportFor(handle, diagnosticParams).backendName, 'RPC, SYCL');
      });

      test('auto reports the GPU named by gpuDevices', () {
        startWith([
          cpu,
          GgmlDeviceEntry(
            name: vulkan.name,
            registry: vulkan.registry,
            type: blas.type,
            device: vulkan.device,
          ),
          openCl,
        ]);
        final params = diagnosticParams.copyWith(gpuDevices: [0]);
        final handle = service.loadModel(model, params);
        expect(recorder.loadDevices.single, [openCl.device!.address]);
        expect(service.getActiveBackendName(), 'OpenCL (GPUOpenCL)');
        expect(reportFor(handle, params).backendName, 'OpenCL');
      });

      for (final mode in [ModelSplitMode.layer, ModelSplitMode.none]) {
        test('unlisted auto beside an iGPU with ${mode.name} split', () {
          startWith([cpu, vulkan, openCl]);
          final params = diagnosticParams.copyWith(splitMode: mode);
          final handle = service.loadModel(model, params);
          expect(recorder.loadDevices.single, isNull);
          expect(service.getActiveBackendName(), 'OpenCL');
          expect(reportFor(handle, params).backendName, 'OpenCL');
        });
      }

      for (final (mode, devices, expected) in [
        (ModelSplitMode.layer, [cpu, openCl, cuda], 'OpenCL, CUDA'),
        (ModelSplitMode.tensor, [cpu, vulkan, openCl], 'Vulkan, OpenCL'),
      ]) {
        test('mixed backends with ${mode.name} split', () {
          startWith(devices);
          final params = diagnosticParams.copyWith(splitMode: mode);
          final handle = service.loadModel(model, params);
          expect(recorder.loadSplitModes.single, mode.llamaCppValue);
          expect(service.getActiveBackendName(), expected);
          expect(reportFor(handle, params).backendName, expected);
        });
      }

      test('two registries for one physical GPU report the first', () {
        startWith([
          cpu,
          GgmlDeviceEntry(
            name: openCl.name,
            registry: openCl.registry,
            type: openCl.type,
            device: openCl.device,
            deviceId: 'pci:01:00.0',
          ),
          GgmlDeviceEntry(
            name: vulkan.name,
            registry: vulkan.registry,
            type: _gpu,
            device: vulkan.device,
            deviceId: 'pci:01:00.0',
          ),
        ]);
        final handle = service.loadModel(model, diagnosticParams);
        expect(service.getActiveBackendName(), 'OpenCL');
        expect(reportFor(handle, diagnosticParams).backendName, 'OpenCL');
      });

      test('Vulkan below 1.2 leaves only OpenCL in the diagnostic', () {
        startWith(
          [cpu, _fake('Vulkan0', 'Vulkan', 0x1000), openCl],
          probe: const VulkanDeviceProbe.devices([
            VulkanDeviceFacts(
              name: 'Vulkan0',
              deviceType: 2,
              instanceApiVersion: VulkanDeviceFacts.vulkan12,
              apiVersion: 1 << 22 | 1 << 12,
              subgroupSize: 32,
            ),
          ]),
        );
        final handle = service.loadModel(model, diagnosticParams);
        expect(recorder.loadDevices.single, [openCl.device!.address]);
        expect(service.getActiveBackendName(), 'OpenCL');
        expect(reportFor(handle, diagnosticParams).backendName, 'OpenCL');
      });

      for (final (registry, expected) in [('MTL', 'Metal'), ('ROCm', 'HIP')]) {
        test('reports $registry as $expected', () {
          startWith([
            cpu,
            htp,
            vulkan,
            _fake('${registry}0', registry, 0x5000),
          ]);
          final handle = service.loadModel(model, diagnosticParams);
          expect(service.getActiveBackendName(), expected);
          expect(reportFor(handle, diagnosticParams).backendName, expected);
        });
      }

      test('uses the loaded module when the registry cannot be read', () {
        start(isAndroid: false, registryUnavailable: true);
        loadCpuFixture();
        (_private(service, '_loadedBackendModules') as Set<String>).add(
          'opencl',
        );
        final handle = service.loadModel(model, diagnosticParams);
        expect(service.getActiveBackendName(), 'OpenCL');
        expect(reportFor(handle, diagnosticParams).backendName, 'OpenCL');
        expect(_private(service, '_modelDiagnosticBackends'), isEmpty);
      });

      test('negative main GPU in single-device split reports CPU', () {
        startWith([cpu, htp, vulkan, openCl]);
        final params = diagnosticParams.copyWith(
          splitMode: ModelSplitMode.none,
          mainGpu: -1,
        );
        final handle = service.loadModel(model, params);
        expect(service.getActiveBackendName(), 'CPU');
        expect(reportFor(handle, params).backendName, 'CPU');
        expect(_private(service, '_modelDiagnosticBackends'), isEmpty);
      });

      test('restores the remaining model diagnostic after freeing a model', () {
        startWith([cpu, htp, vulkan, openCl]);
        final gpuModel = service.loadModel(model, diagnosticParams);
        final cpuModel = service.loadModel(
          model,
          diagnosticParams.copyWith(gpuLayers: 0),
        );
        expect(service.getActiveBackendName(), 'CPU');
        service.freeModel(cpuModel);
        expect(service.getActiveBackendName(), 'OpenCL');
        service.freeModel(gpuModel);
        expect(service.getActiveBackendName(), 'CPU');
        expect(_private(service, '_modelDiagnosticBackends'), isEmpty);

        final next = service.loadModel(model, diagnosticParams);
        expect(_private(service, '_modelDiagnosticBackends'), {next: 'OpenCL'});
        service.dispose();
        expect(_private(service, '_modelDiagnosticBackends'), isEmpty);
      });
    });

    test('a layer-split decision head prefers a listed discrete GPU', () {
      final integrated = GgmlDeviceEntry(
        name: 'CUDA1',
        registry: 'CUDA',
        type: ggml_backend_dev_type.GGML_BACKEND_DEVICE_TYPE_IGPU.value,
        device: Pointer.fromAddress(0x5000),
      );
      final discrete = _fake('CUDA0', 'CUDA', 0x6000);
      startWith([cpu, discrete, integrated]);
      final handle = service.loadModel(
        model,
        const ModelParams(
          preferredBackend: GpuBackend.cuda,
          splitMode: ModelSplitMode.layer,
          mainGpu: 1,
        ),
      );

      expect(recorder.loadDevices.single, [
        discrete.device!.address,
        integrated.device!.address,
      ]);
      expect(headDevice(handle), discrete.device);
      allocator.expectAllFreed();
    });

    test(
      'native OpenCL offload count follows the split mode with mainGpu -1',
      () {
        startWith([cpu, openCl], isAndroid: true);
        recorder.fail = (name) => name == _load;
        for (final splitMode in [ModelSplitMode.none, ModelSplitMode.layer]) {
          expect(
            () => service.loadModel(
              model,
              ModelParams(
                preferredBackend: GpuBackend.opencl,
                gpuLayers: 31,
                splitMode: splitMode,
                mainGpu: -1,
              ),
            ),
            throwsException,
          );
        }
        expect(recorder.loadGpuLayers, [0, 31]);
      },
    );

    for (final (label, isAndroid, backend, hasVulkan) in [
      ('Android OpenCL only', true, GpuBackend.opencl, false),
      ('Android Mali Vulkan beside OpenCL', true, GpuBackend.opencl, true),
      ('desktop auto', false, GpuBackend.auto, true),
      ('desktop Vulkan', false, GpuBackend.vulkan, true),
    ]) {
      test('$label with none and negative mainGpu', () {
        startWith(
          [cpu, if (hasVulkan) vulkan, openCl],
          isAndroid: isAndroid,
          probe: VulkanDeviceProbe.devices(const [
            VulkanDeviceFacts(
              name: 'Mali-G720',
              apiVersion: VulkanDeviceFacts.vulkan12,
              instanceApiVersion: VulkanDeviceFacts.vulkan12,
              deviceType: 1,
              subgroupSize: 16,
              vendorId: 0x13b5,
            ),
          ]),
        );
        final params = ModelParams(
          preferredBackend: backend,
          splitMode: ModelSplitMode.none,
          mainGpu: -1,
          contextSize: 64,
        );
        final handle = service.loadModel(model, params);
        final report = service.getLoadReport(
          service.createContext(handle, params),
        )!;
        expect(report.device, ComputeDevice.cpu);
        expect(report.backendName, 'CPU');
        expect(report.gpuLayers, 0);
        expectCpuAuxiliaries(handle);
      });
    }

    test('layer split with negative mainGpu still uses OpenCL', () {
      startWith([cpu, openCl], isAndroid: true);
      final handle = service.loadModel(
        model,
        const ModelParams(preferredBackend: GpuBackend.opencl, mainGpu: -1),
      );
      expect(projector(handle).use_gpu, isTrue);
      expect(projector(handle).device, nullptr);
      expect(headDevice(handle), openCl.device);
    });

    test('an unlisted load preserves projector GPU use when the registry '
        'cannot be read', () {
      start(isAndroid: false, registryUnavailable: true);
      loadCpuFixture();
      final handle = service.loadModel(model, const ModelParams());

      // A missing registry cannot report the real GPU's name. Keep the
      // target's backend unknown to exercise the draft's unlisted branch.
      (_private(service, '_modelBackendNames') as Map<int, String>).remove(
        handle,
      );
      _loadDraft(service, handle, model);
      expect(recorder.loadDevices, [null, null]);
      expect(recorder.loadGpuLayers, [
        ModelParams.maxGpuLayers,
        ModelParams.maxGpuLayers,
      ]);
      expect(projector(handle).use_gpu, isTrue);
      allocator.expectAllFreed();
      expect(projector(handle).device, nullptr);
    });

    group('draft native offload count', () {
      const params = ModelParams(
        preferredBackend: GpuBackend.opencl,
        gpuLayers: 31,
        splitMode: ModelSplitMode.none,
      );

      for (final (splitMode, mainGpu, expected) in [
        (ModelSplitMode.none, -1, 0),
        (ModelSplitMode.none, -2, 0),
        (ModelSplitMode.none, 0, 31),
        (ModelSplitMode.layer, -1, 31),
      ]) {
        test('OpenCL ${splitMode.name} with mainGpu $mainGpu', () {
          startWith([cpu, openCl], isAndroid: true);
          final target = service.loadModel(
            model,
            params.copyWith(splitMode: splitMode, mainGpu: mainGpu),
          );
          _loadDraft(service, target, model);
          expect(recorder.loadGpuLayers, [expected, expected]);
        });
      }

      test('explicit gpuDevices can select no GPU for a draft', () {
        startWith([cpu, openCl]);
        final target = service.loadModel(
          model,
          params.copyWith(gpuDevices: [0], mainGpu: -1),
        );
        _loadDraft(service, target, model);
        expect(recorder.loadGpuLayers, [0, 0]);
        allocator.expectAllFreed();
      });

      for (final (mainGpu, expected) in [(0, 31), (-1, 0)]) {
        test('BLAS none with mainGpu $mainGpu', () {
          startWith([cpu, blas]);
          final target = service.loadModel(
            model,
            params.copyWith(
              preferredBackend: GpuBackend.blas,
              mainGpu: mainGpu,
            ),
          );
          _loadDraft(service, target, model);
          expect(recorder.loadGpuLayers, [expected, expected]);
        });
      }

      test('unlisted Android fallback filters HTP0 with negative mainGpu', () {
        startWith([cpu, htp, openCl], isAndroid: true);
        final target = service.loadModel(
          model,
          params.copyWith(preferredBackend: GpuBackend.vulkan, mainGpu: -1),
        );
        _loadDraft(service, target, model);
        final listed = [openCl.device!.address];
        expect(recorder.loadDevices, [listed, listed]);
        expect(recorder.loadGpuLayers, [0, 0]);
      });

      test('none with negative mainGpu and unavailable registry', () {
        start(isAndroid: false, registryUnavailable: true);
        loadCpuFixture();
        final target = service.loadModel(
          model,
          params.copyWith(preferredBackend: GpuBackend.auto, mainGpu: -1),
        );
        // Model backend reporting is independent of the draft offload count.
        (_private(service, '_modelBackendNames') as Map<int, String>).remove(
          target,
        );
        _loadDraft(service, target, model);
        expect(recorder.loadDevices, [null, null]);
        expect(recorder.loadGpuLayers, [0, 0]);
      });
    });

    group('loads after Hexagon registers HTP0', () {
      final cuda0 = _fake('CUDA0', 'CUDA', 0x5000);
      final cuda1 = _fake('CUDA1', 'CUDA', 0x6000);
      const fallback = ModelParams(
        preferredBackend: GpuBackend.vulkan,
        contextSize: 64,
        numberOfThreads: 2,
        numberOfThreadsBatch: 2,
      );
      final openClList = [openCl.device!.address];

      test('a decision head follows CUDA0 after excluding HTP0', () {
        startWith([cpu, htp, cuda0]);
        final handle = service.loadModel(
          model,
          const ModelParams(splitMode: ModelSplitMode.none),
        );

        expect(recorder.loadDevices.single, [cuda0.device!.address]);
        expect(headDevice(handle), cuda0.device);
        allocator.expectAllFreed();
      });

      test(
        'unlisted Android fallback uses OpenCL for the model and auxiliaries',
        () {
          startWith([cpu, htp, openCl], isAndroid: true);
          final params = fallback.copyWith(splitMode: ModelSplitMode.none);
          final handle = service.loadModel(model, params);
          final report = service.getLoadReport(
            service.createContext(handle, params),
          )!;
          expect(report.device, ComputeDevice.gpu);
          expect(report.backendName, 'OpenCL');
          expect(recorder.loadDevices.single, openClList);
          expect(projector(handle).use_gpu, isTrue);
          expect(projector(handle).device, openCl.device);
          expect(headDevice(handle), openCl.device);
          _loadDraft(service, handle, model);
          expect(recorder.loadDevices, [openClList, openClList]);
          allocator.expectAllFreed();
        },
      );

      test(
        'single-GPU Android fallback does not count HTP0 toward mainGpu',
        () {
          startWith([cpu, htp, openCl], isAndroid: true);
          final handle = service.loadModel(
            model,
            fallback.copyWith(splitMode: ModelSplitMode.none, mainGpu: 1),
          );
          expect(recorder.loadDevices.single, openClList);
          expectCpuAuxiliaries(handle);
          allocator.expectAllFreed();
        },
      );

      for (final splitMode in [ModelSplitMode.layer, ModelSplitMode.tensor]) {
        test('unlisted Android ${splitMode.name} filters main and draft', () {
          startWith([cpu, htp, openCl], isAndroid: true);
          final handle = service.loadModel(
            model,
            fallback.copyWith(splitMode: splitMode),
          );
          _loadDraft(service, handle, model);
          expect(recorder.loadDevices, [openClList, openClList]);
          allocator.expectAllFreed();
        });
      }

      for (final (label, devices, backend, mode) in [
        (
          'HTP0 first',
          [cpu, htp, cuda0, cuda1],
          GpuBackend.auto,
          ModelSplitMode.none,
        ),
        (
          'HTP0 last',
          [cpu, cuda0, cuda1, htp],
          GpuBackend.auto,
          ModelSplitMode.none,
        ),
        (
          'explicit CUDA',
          [cpu, cuda0, cuda1],
          GpuBackend.cuda,
          ModelSplitMode.none,
        ),
        (
          'layer split',
          [cpu, htp, cuda0, cuda1],
          GpuBackend.auto,
          ModelSplitMode.layer,
        ),
      ]) {
        test('$label follows CUDA1 with mainGpu 1', () {
          startWith(devices);
          final handle = service.loadModel(
            model,
            ModelParams(preferredBackend: backend, splitMode: mode, mainGpu: 1),
          );
          final listed = [cuda0.device!.address, cuda1.device!.address];
          expect(projector(handle).use_gpu, isTrue);
          expect(projector(handle).device, cuda1.device);
          expect(headDevice(handle), cuda1.device);
          _loadDraft(service, handle, model);
          expect(recorder.loadDevices, [listed, listed]);
          allocator.expectAllFreed();
        });
      }

      for (final (mainGpu, selected) in [openCl, cuda0].indexed) {
        test(
          'mixed backend list follows ${selected.name} with mainGpu $mainGpu',
          () {
            startWith([cpu, htp, openCl, cuda0]);
            final handle = service.loadModel(
              model,
              ModelParams(splitMode: ModelSplitMode.none, mainGpu: mainGpu),
            );
            expect(recorder.loadDevices.single, [
              openCl.device!.address,
              cuda0.device!.address,
            ]);
            expect(projector(handle).use_gpu, isTrue);
            expect(projector(handle).device, selected.device);
            expect(headDevice(handle), selected.device);
            final expected = mainGpu == 0 ? 'OpenCL' : 'CUDA';
            expect(service.getActiveBackendName(), expected);
            expect(reportFor(handle, diagnosticParams).backendName, expected);
            allocator.expectAllFreed();
          },
        );
      }

      for (final hasDiscreteGpu in [false, true]) {
        final selected = hasDiscreteGpu ? openCl : vulkan;
        test('HTP0 beside an iGPU selects ${selected.name}', () {
          startWith([cpu, htp, vulkan, if (hasDiscreteGpu) openCl]);
          final handle = service.loadModel(
            model,
            const ModelParams(splitMode: ModelSplitMode.none),
          );
          expect(recorder.loadDevices.single, [selected.device!.address]);
          expect(projector(handle).use_gpu, isTrue);
          expect(projector(handle).device, selected.device);
          expect(headDevice(handle), selected.device);
          final expected = hasDiscreteGpu ? 'OpenCL' : 'Vulkan';
          expect(service.getActiveBackendName(), expected);
          expect(reportFor(handle, diagnosticParams).backendName, expected);
          expect(_private(service, '_modelResolvedBackends'), {
            handle: 'Vulkan',
          });
          expect(_private(service, '_modelBackendNames'), {handle: 'Vulkan'});
          allocator.expectAllFreed();
        });
      }

      for (final splitMode in [
        ModelSplitMode.none,
        ModelSplitMode.layer,
        ModelSplitMode.tensor,
      ]) {
        test(
          'HTP0 without a GPU loads on CPU with ${splitMode.name} split',
          () {
            startWith([cpu, htp]);
            final params = fallback.copyWith(
              preferredBackend: GpuBackend.auto,
              splitMode: splitMode,
            );
            final handle = service.loadModel(model, params);
            expect(recorder.loadDevices.single, <int>[]);
            final report = service.getLoadReport(
              service.createContext(handle, params),
            )!;
            expect(recorder.loadGpuLayers.single, 0);
            expect(
              recorder.loadSplitModes.single,
              (splitMode == ModelSplitMode.tensor
                      ? ModelSplitMode.layer
                      : splitMode)
                  .llamaCppValue,
            );
            expectCpuAuxiliaries(handle);
            expect(report.device, ComputeDevice.cpu);
            expect(report.backendName, 'CPU');
            expect(report.gpuLayers, 0);
            allocator.expectAllFreed();
          },
        );
      }

      test(
        'frees the filtered device list after main and draft load failures',
        () {
          startWith([cpu, htp, openCl], isAndroid: true);
          recorder.fail = (name) => name == _load;
          expect(() => service.loadModel(model, fallback), throwsException);
          allocator.expectAllFreed();

          recorder.fail = null;
          final target = service.loadModel(model, fallback);
          recorder.fail = (name) => name == _load;
          expect(() => _loadDraft(service, target, model), throwsException);
          allocator.expectAllFreed();
          expect(recorder.loadDevices, [openClList, openClList, openClList]);
        },
      );
    });

    for (final devices in [
      [cpu],
      [cpu, htp],
      [cpu, blas],
    ]) {
      test('${devices.map((device) => device.name).join(' + ')} stays on CPU '
          'after OpenCL registers', () {
        startWith(devices);
        final handle = service.loadModel(model, const ModelParams());
        expectCpuAuxiliaries(handle);
        registered = [...devices, openCl];
        expectCpuAuxiliaries(handle);
      });
    }

    for (final explicit in [false, true]) {
      test('${explicit ? 'explicit BLAS' : 'auto without a GPU'} uses a CPU '
          'decision encoder', () {
        startWith([cpu, blas, if (explicit) openCl]);
        final encoder = writeSyntheticModernBertGguf(
          '${dir.path}/encoder.gguf',
          decisionTokens: true,
        ).path;
        final headPath = '${dir.path}/head.safetensors';
        SyntheticDecisionHead(d: 16, layers: 1, seed: 1).write(headPath);
        final configPath = '${dir.path}/config.json';
        File(configPath).writeAsStringSync('{"max_len": 64, "head_layers": 1}');
        final handle = service.loadModel(
          encoder,
          ModelParams(
            preferredBackend: explicit ? GpuBackend.blas : GpuBackend.auto,
          ),
        );
        if (explicit) {
          expect(service.getActiveBackendName(), 'BLAS');
          expect(service.getResolvedGpuLayers(), ModelParams.maxGpuLayers);
          expect(recorder.loadDevices.single, [blas.device!.address]);
        }
        final head = service.loadDecisionHead(handle, headPath, configPath);
        addTearDown(() => service.freeDecisionHead(head.handle));
        final offload = recorder.contextOffload.single;
        expect((offload.offloadKqv, offload.opOffload), (false, false));
      });
    }

    test(
      'unvalidated placed none with negative mainGpu uses CPU auxiliaries',
      () {
        startWith([cpu, openCl]);
        final handle = service.loadModel(
          model,
          const ModelParams(
            preferredBackend: GpuBackend.opencl,
            gpuDevices: [0],
            splitMode: ModelSplitMode.none,
            mainGpu: -1,
          ),
        );
        expectCpuAuxiliaries(handle);
      },
    );

    test('a placed model selecting an accelerator does not use a GPU head', () {
      startWith([cpu, openClAccelerator, openCl]);
      final handle = service.loadModel(
        model,
        const ModelParams(
          preferredBackend: GpuBackend.opencl,
          gpuDevices: [0, 1],
          splitMode: ModelSplitMode.none,
        ),
      );
      expect(headDevice(handle), isNull);
      expectCpuAuxiliaries(handle);
    });

    test('single-device split selects the listed GPU after an accelerator', () {
      startWith([cpu, openClAccelerator, openCl]);
      final handle = service.loadModel(
        model,
        const ModelParams(
          preferredBackend: GpuBackend.opencl,
          gpuDevices: [0, 1],
          splitMode: ModelSplitMode.none,
          mainGpu: 1,
        ),
      );

      expect(recorder.loadDevices.single, [
        openClAccelerator.device!.address,
        openCl.device!.address,
      ]);
      expect(projector(handle).use_gpu, isTrue);
      expect(projector(handle).device, openCl.device);
      expect(headDevice(handle), openCl.device);
    });
  });

  group('projector of a model loaded without a placement', () {
    final igpuType = ggml_backend_dev_type.GGML_BACKEND_DEVICE_TYPE_IGPU.value;
    GgmlDeviceEntry device(String name, String registry, int type, int at) =>
        GgmlDeviceEntry(
          name: name,
          registry: registry,
          type: type,
          device: Pointer.fromAddress(at),
        );
    // The Adreno registry: Vulkan is unified memory, so an integrated GPU.
    final vulkan = device('Vulkan0', 'Vulkan', igpuType, 0x1000);
    final openCl = device('GPUOpenCL', 'OpenCL', _gpu, 0x2000);
    late List<GgmlDeviceEntry> registered;

    int load(
      GpuBackend backend, {
      List<GgmlDeviceEntry>? listed,
      List<GgmlDeviceEntry>? devices,
    }) {
      registered = devices ?? [vulkan, openCl];
      start(
        registeredDevices: () => registered,
        backendDevices: (requested) => [
          for (final entry
              in listed ??
                  registered.where(
                    (entry) => entry.registry.toLowerCase() == requested.name,
                  ))
            entry.device!,
        ],
        deviceTypes: (_) => [_gpu],
      );
      recorder.modelLoad = (path, params) {
        params.devices = nullptr;
        params.n_gpu_layers = 0;
        return recorder.real.modelLoadFromFile(path, params);
      };
      return service.loadModel(model, ModelParams(preferredBackend: backend));
    }

    mtmd_context_params projector(int handle) =>
        _invokePrivate<mtmd_context_params>(service, '_mtmdContextParamsFor', [
          handle,
        ]);

    test('names the Vulkan device of a Vulkan model beside OpenCL', () {
      final handle = load(GpuBackend.vulkan);
      expect(recorder.loadDevices.single, [vulkan.device!.address]);
      expect(projector(handle).use_gpu, isTrue);
      expect(projector(handle).device, vulkan.device);
    });

    test('names it when OpenCL registers after the model load', () {
      final handle = load(GpuBackend.vulkan, devices: [vulkan]);
      expect(projector(handle).device, nullptr);
      registered = [vulkan, openCl];
      expect(projector(handle).device, vulkan.device);
    });

    test('takes a listed GPU before a listed integrated GPU', () {
      final discrete = device('Vulkan1', 'Vulkan', _gpu, 0x3000);
      final handle = load(
        GpuBackend.vulkan,
        devices: [openCl, vulkan, discrete],
      );
      expect(projector(handle).device, discrete.device);
    });

    test('leaves mtmd its choice when the model is on that device', () {
      final handle = load(GpuBackend.opencl);
      expect(recorder.loadDevices.single, [openCl.device!.address]);
      expect(projector(handle).use_gpu, isTrue);
      expect(projector(handle).device, nullptr);
    });

    test('keeps the projector on CPU for a BLAS list beside OpenCL', () {
      final accel = device(
        'BLAS',
        'BLAS',
        ggml_backend_dev_type.GGML_BACKEND_DEVICE_TYPE_ACCEL.value,
        0x4000,
      );
      final handle = load(GpuBackend.blas, devices: [openCl, accel]);
      expect(projector(handle).use_gpu, isFalse);
      expect(projector(handle).device, nullptr);
    });

    test('stays on the CPU for a CPU model', () {
      final handle = load(GpuBackend.cpu);
      expect(projector(handle).use_gpu, isFalse);
      expect(projector(handle).device, nullptr);
    });

    test('forgets the device list with the model', () {
      final handle = load(GpuBackend.vulkan);
      service.freeModel(handle);
      expect(_private(service, '_modelListedDevices'), isEmpty);
    });
  });

  group('Android loads beside a Qualcomm Vulkan device', () {
    const adrenoName = 'Adreno (TM) 750';
    final igpu = ggml_backend_dev_type.GGML_BACKEND_DEVICE_TYPE_IGPU.value;
    final cpu = GgmlDeviceEntry(
      name: 'CPU',
      registry: 'CPU',
      type: ggml_backend_dev_type.GGML_BACKEND_DEVICE_TYPE_CPU.value,
    );
    final openCl = _fake('GPUOpenCL', 'OpenCL', 0x2000);
    const openClParams = ModelParams(
      preferredBackend: GpuBackend.opencl,
      contextSize: 64,
      numberOfThreads: 2,
      numberOfThreadsBatch: 2,
    );

    void startOnAndroid({bool hasOpenCl = true, bool integrated = true}) {
      final vulkan = GgmlDeviceEntry(
        name: 'Vulkan0',
        registry: 'Vulkan',
        description: adrenoName,
        type: integrated ? igpu : _gpu,
        device: Pointer.fromAddress(0x1000),
      );
      final registered = [cpu, vulkan, if (hasOpenCl) openCl];
      Iterable<GgmlDeviceEntry> devicesFor(GpuBackend backend) =>
          backend == GpuBackend.auto
          ? registered
          : registered.where(
              (entry) => entry.registry.toLowerCase() == backend.name,
            );
      start(
        isAndroid: true,
        registeredDevices: () => registered,
        backendDevices: (backend) => [
          for (final entry in devicesFor(backend)) entry.device!,
        ],
        deviceTypes: (backend) => [
          for (final entry in devicesFor(backend)) entry.type,
        ],
        probe: VulkanDeviceProbe.devices([
          VulkanDeviceFacts(
            name: adrenoName,
            deviceType: integrated ? 1 : 2,
            instanceApiVersion: VulkanDeviceFacts.vulkan12,
            apiVersion: VulkanDeviceFacts.vulkan12,
            subgroupSize: 64,
            vendorId: 0x5143,
          ),
        ]),
      );
      // Test the injected registry even on hosts without an OpenCL module.
      _setPrivate(service, '_backendModuleDirectory', null);
      recorder.modelLoad = (path, params) {
        if (params.devices != nullptr && params.devices[0] != nullptr) {
          params.devices = nullptr;
        }
        params.n_gpu_layers = 0;
        return recorder.real.modelLoadFromFile(path, params);
      };
    }

    LlamaLoadReport loadReport(int handle, ModelParams params) =>
        service.getLoadReport(service.createContext(handle, params))!;

    Matcher unsupported(String message) => throwsA(
      isA<LlamaUnsupportedException>().having(
        (error) => error.message,
        'message',
        contains(message),
      ),
    );

    for (final (device, integrated) in [
      (ComputeDevice.auto, true),
      (ComputeDevice.gpu, true),
      (ComputeDevice.auto, false),
    ]) {
      test('${device.name} with OpenCL uses it for the model and auxiliaries '
          '(Vulkan ${integrated ? 'IGPU' : 'GPU'})', () {
        startOnAndroid(integrated: integrated);
        final params = openClParams.copyWith(device: device);
        final handle = service.loadModel(model, params);
        final report = loadReport(handle, params);
        expect(recorder.loadDevices.single, [openCl.device!.address]);
        expect(recorder.loadGpuLayers.single, greaterThan(0));
        expect(report.device, ComputeDevice.gpu);
        expect(report.backendName, 'OpenCL');
        expect(
          report.adjustments.map((item) => item.kind),
          isNot(contains(LlamaLoadAdjustmentKind.gpuDeviceRefused)),
        );
        final projector = _invokePrivate<mtmd_context_params>(
          service,
          '_mtmdContextParamsFor',
          [handle],
        );
        expect(projector.use_gpu, isTrue);
        expect(projector.device, integrated ? nullptr : openCl.device);
        expect(
          _invokePrivate<ggml_backend_dev_t?>(service, '_decisionHeadDevice', [
            handle,
          ]),
          openCl.device,
        );
      });
    }

    for (final backend in [GpuBackend.vulkan, GpuBackend.opencl]) {
      test(
        'auto with ${backend.name} refuses unsafe Vulkan and loads on CPU',
        () {
          startOnAndroid(hasOpenCl: backend == GpuBackend.vulkan);
          final params = openClParams.copyWith(preferredBackend: backend);
          final report = loadReport(service.loadModel(model, params), params);
          expect(recorder.loadGpuLayers.single, 0);
          expect(report.device, ComputeDevice.cpu);
          expect(report.backendName, 'CPU');
          final refusal = report.adjustments.singleWhere(
            (item) => item.kind == LlamaLoadAdjustmentKind.gpuDeviceRefused,
          );
          expect(refusal.message, contains(adrenoName));
        },
      );
    }

    for (final mainGpu in [-1, 1]) {
      test('OpenCL with no selected GPU keeps the projector on CPU '
          '(mainGpu $mainGpu)', () {
        startOnAndroid();
        final params = openClParams.copyWith(
          splitMode: ModelSplitMode.none,
          mainGpu: mainGpu,
        );
        final handle = service.loadModel(model, params);
        final report = loadReport(handle, params);
        final projector = _invokePrivate<mtmd_context_params>(
          service,
          '_mtmdContextParamsFor',
          [handle],
        );
        expect(projector.use_gpu, isFalse);
        expect(projector.device, nullptr);
        expect(recorder.loadDevices.single, isEmpty);
        expect(recorder.loadGpuLayers.single, 0);
        expect(report.device, ComputeDevice.cpu);
        expect(report.backendName, 'CPU');
        final refusal = report.adjustments.singleWhere(
          (item) => item.kind == LlamaLoadAdjustmentKind.gpuDeviceRefused,
        );
        expect(refusal.message, contains(adrenoName));
      });
    }

    for (final backend in [GpuBackend.vulkan, GpuBackend.auto]) {
      test('gpu with ${backend.name} still refuses the Qualcomm driver', () {
        startOnAndroid();
        expect(
          () => service.loadModel(
            model,
            openClParams.copyWith(
              device: ComputeDevice.gpu,
              preferredBackend: backend,
            ),
          ),
          unsupported(adrenoName),
        );
        expect(recorder.calls, isNot(contains(_load)));
      });
    }

    test('gpu with OpenCL and no OpenCL device names the missing backend', () {
      startOnAndroid(hasOpenCl: false);
      expect(
        () => service.loadModel(
          model,
          openClParams.copyWith(device: ComputeDevice.gpu),
        ),
        unsupported('the opencl backend'),
      );
      expect(recorder.calls, isNot(contains(_load)));
    });
  });

  test('a decision head and projector of a model on a listed GPU use that '
      'GPU', () {
    start();
    final gpus = service.listGpuDevices();
    if (gpus.isEmpty) {
      markTestSkipped('No GPU device on this host.');
      return;
    }
    final first = gpus.first;
    final encoder = writeSyntheticModernBertGguf(
      '${dir.path}/encoder.gguf',
      decisionTokens: true,
    ).path;
    final headPath = '${dir.path}/head.safetensors';
    SyntheticDecisionHead(d: 16, layers: 1, seed: 1).write(headPath);
    final configPath = '${dir.path}/config.json';
    File(configPath).writeAsStringSync('{"max_len": 64, "head_layers": 1}');
    final handle = service.loadModel(
      encoder,
      ModelParams(preferredBackend: first.backend, gpuDevices: const [0]),
    );
    final listed = recorder.loadDevices.single!.single;
    expect(
      _invokePrivate<mtmd_context_params>(service, '_mtmdContextParamsFor', [
        handle,
      ]).device.address,
      listed,
    );
    final head = service.loadDecisionHead(handle, headPath, configPath);
    addTearDown(() => service.freeDecisionHead(head.handle));
    expect(head.deviceName, first.name);
  });

  test(
    'OpenVINO is excluded from GPU listing, memory and available backends',
    () {
      final openVino = GgmlDeviceEntry(
        name: 'OPENVINO0',
        registry: 'OpenVINO',
        type: _gpu,
        memoryTotalBytes: 4096,
        memoryFreeBytes: 2048,
        device: Pointer.fromAddress(0x4000),
      );
      start(registeredDevices: () => [openVino]);
      expect(service.listGpuDevices(probeBackends: const []), isEmpty);
      expect(service.getVramInfo(), (total: 0, free: 0));
      expect(
        service.getAvailableBackendInfo(),
        isNot(contains('OpenVINO (OPENVINO0)')),
      );
    },
  );

  group('Hexagon HTP0 isolation from GPU selection and listing', () {
    final htp0 = _fake('HTP0', 'HTP', 0x4000);
    final vulkan0 = _fake('Vulkan0', 'Vulkan', 0x5000);
    final htp0WithVram = GgmlDeviceEntry(
      name: 'HTP0',
      registry: 'HTP',
      description: 'HTP0',
      type: _gpu,
      memoryFreeBytes: 4096,
      memoryTotalBytes: 8192,
      device: Pointer.fromAddress(0x4000),
    );
    final vulkan0WithVram = GgmlDeviceEntry(
      name: 'Vulkan0',
      registry: 'Vulkan',
      description: 'Vulkan0',
      type: _gpu,
      memoryFreeBytes: 1024,
      memoryTotalBytes: 2048,
      device: Pointer.fromAddress(0x5000),
    );

    test('getVramInfo excludes HTP0 alone and before GPU devices', () {
      start(registeredDevices: () => [htp0WithVram]);
      expect(service.getVramInfo(), (total: 0, free: 0));

      start(registeredDevices: () => [htp0WithVram, vulkan0WithVram]);
      expect(service.getVramInfo(), (total: 2048, free: 1024));
    });

    test(
      'listGpuDevices excludes HTP0 while keeping GPU ordinals and VRAM',
      () {
        start(registeredDevices: () => [htp0WithVram]);
        expect(service.listGpuDevices(), isEmpty);

        start(registeredDevices: () => [htp0WithVram, vulkan0WithVram]);
        final gpus = service.listGpuDevices();
        expect(gpus, hasLength(1));
        expect(gpus.single.name, 'Vulkan0');
        expect(gpus.single.backend, GpuBackend.vulkan);
        expect(gpus.single.mainGpu, 0);
        expect(gpus.single.memoryFreeBytes, 1024);
        expect(gpus.single.memoryTotalBytes, 2048);
      },
    );

    test('_registeredDeviceTypes, _hasGpuDevice and _registryShowsNoGpuDevice '
        'exclude HTP0', () {
      start(registeredDevices: () => [htp0WithVram]);
      expect(
        _invokePrivate<List<int>>(service, '_registeredDeviceTypes', [
          GpuBackend.auto,
        ]),
        isEmpty,
      );
      expect(
        _invokePrivate<bool>(service, '_hasGpuDevice', [GpuBackend.auto]),
        isFalse,
      );
      expect(
        _invokePrivate<bool>(service, '_registryShowsNoGpuDevice', const []),
        isTrue,
      );

      start(registeredDevices: () => [htp0WithVram, vulkan0WithVram]);
      expect(
        _invokePrivate<List<int>>(service, '_registeredDeviceTypes', [
          GpuBackend.auto,
        ]),
        [_gpu],
      );
    });

    test('_registeredGpuBackendOtherThan and _noGpuMessage ignore HTP0', () {
      start(registeredDevices: () => [htp0WithVram]);
      expect(
        _invokePrivate<GpuBackend?>(service, '_registeredGpuBackendOtherThan', [
          GpuBackend.vulkan,
        ]),
        isNull,
      );
      final msg = _invokePrivate<String>(
        service,
        '_noGpuMessage',
        [GpuBackend.vulkan],
        {#forcedCpuFallback: false},
      );
      expect(msg, contains('no GPU device is available'));
      expect(msg, isNot(contains('Use GpuBackend.')));

      start(registeredDevices: () => [htp0WithVram, vulkan0WithVram]);
      expect(
        _invokePrivate<GpuBackend?>(service, '_registeredGpuBackendOtherThan', [
          GpuBackend.cuda,
        ]),
        GpuBackend.vulkan,
      );
      expect(
        _invokePrivate<GpuBackend?>(service, '_registeredGpuBackendOtherThan', [
          GpuBackend.vulkan,
        ]),
        isNull,
      );
    });

    test('_decisionHeadDevice excludes HTP0', () {
      start(registeredDevices: () => [htp0WithVram, vulkan0WithVram]);
      (_private(service, '_modelBackendNames') as Map<int, String>)[1] =
          'Hexagon (HTP0)';
      (_private(service, '_modelLoadParams') as Map<int, ModelParams>)[1] =
          const ModelParams(device: ComputeDevice.npu);
      expect(
        _invokePrivate<ggml_backend_dev_t?>(service, '_decisionHeadDevice', [
          1,
        ]),
        isNull,
      );

      (_private(service, '_modelBackendNames') as Map<int, String>)[2] =
          'Vulkan';
      (_private(service, '_modelLoadParams') as Map<int, ModelParams>)[2] =
          const ModelParams(preferredBackend: GpuBackend.vulkan, mainGpu: 0);
      expect(
        _invokePrivate<ggml_backend_dev_t?>(service, '_decisionHeadDevice', [
          2,
        ]),
        vulkan0WithVram.device,
      );

      start(registeredDevices: () => [htp0WithVram]);
      (_private(service, '_modelBackendNames') as Map<int, String>)[1] =
          'Vulkan';
      (_private(service, '_modelLoadParams') as Map<int, ModelParams>)[1] =
          const ModelParams(preferredBackend: GpuBackend.vulkan, mainGpu: 0);
      expect(
        _invokePrivate<ggml_backend_dev_t?>(service, '_decisionHeadDevice', [
          1,
        ]),
        isNull,
      );
    });

    test('offloadDevicesOf and resolveGpuDevicePlacement exclude HTP0', () {
      expect(
        offloadDevicesOf(
          [htp0],
          GpuBackend.auto,
          LlamaCppService.gpuBackendFromRegName,
        ),
        isEmpty,
      );
      expect(
        offloadDevicesOf(
          [htp0, vulkan0],
          GpuBackend.vulkan,
          LlamaCppService.gpuBackendFromRegName,
        ),
        [vulkan0],
      );
      expect(
        () => resolveGpuDevicePlacement(
          const ModelParams(gpuDevices: [0]),
          backend: GpuBackend.auto,
          registered: [htp0],
          backendOf: LlamaCppService.gpuBackendFromRegName,
          maxDevices: 8,
          platform: 'android',
        ),
        throwsA(
          isA<LlamaUnsupportedException>().having(
            (e) => e.message,
            'message',
            contains('no GPU device'),
          ),
        ),
      );
    });

    test('ComputeDevice.gpu refuses rather than picking HTP0', () {
      start(registeredDevices: () => [htp0]);
      expect(
        () => service.loadModel(
          model,
          const ModelParams(device: ComputeDevice.gpu),
        ),
        throwsA(isA<LlamaUnsupportedException>()),
      );
      expect(
        () => service.loadModel(
          model,
          const ModelParams(
            device: ComputeDevice.gpu,
            preferredBackend: GpuBackend.vulkan,
          ),
        ),
        throwsA(
          isA<LlamaUnsupportedException>().having(
            (e) => e.message,
            'message',
            isNot(contains('Use GpuBackend.')),
          ),
        ),
      );
      expect(recorder.calls, isNot(contains(_load)));
    });
  });
}
