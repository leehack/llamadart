@TestOn('vm')
library;

import 'dart:ffi';

import 'package:llamadart/src/backends/litert_lm/litert_lm_gpu_adapter.dart';
import 'package:llamadart/src/backends/llama_cpp/load_device_selection.dart';
import 'package:llamadart/src/backends/llama_cpp/vulkan_device_probe.dart';
import 'package:llamadart/src/backends/stable_diffusion/stable_diffusion_runtime_status.dart';
import 'package:llamadart/src/platform/io/native_diagnostics.dart';
import 'package:llamadart/src/platform/io/native_diagnostics_devices_probe.dart';
import 'package:test/test.dart';

const _metal = GgmlDeviceEntry(
  name: 'MTL0',
  type: 1,
  registry: 'Metal',
  description: 'Apple M4 Max',
);
const _cuda = GgmlDeviceEntry(
  name: 'CUDA0',
  type: 1,
  registry: 'CUDA',
  description: 'NVIDIA GeForce RTX 4090/PCIe/SSE2',
  deviceId: 'private-id',
);
const _vulkan = GgmlDeviceEntry(
  name: 'Vulkan1',
  type: 1,
  registry: 'Vulkan',
  description: 'NVIDIA GeForce RTX 4090',
  deviceId: 'private-id',
);
const _otherVulkan = GgmlDeviceEntry(
  name: 'Vulkan0',
  type: 1,
  registry: 'Vulkan',
  description: 'AMD Radeon RX 7900 XTX',
);
const _integrated = GgmlDeviceEntry(
  name: 'Vulkan2',
  type: 2,
  registry: 'Vulkan',
  description: 'Intel(R) Arc(TM) Graphics',
);
const _software = LiteRtLmVulkanAdapter(
  name: 'llvmpipe (LLVM 19.1.7, 256 bits)',
  deviceType: 4,
);
const _hardware = LiteRtLmVulkanAdapter(
  name: 'AMD Radeon RX 7900 XTX',
  deviceType: 2,
);
const _intel = LiteRtLmVulkanAdapter(
  name: 'Intel(R) Arc(TM) Graphics',
  deviceType: 1,
);

Map<String, Object?> _llama(
  List<GgmlDeviceEntry> registered, {
  Abi abi = Abi.macosArm64,
  List<String> modules = const [],
  List<String> compiled = const [],
  bool Function(String)? load,
  DiagnosticVulkanResult Function()? adapters,
  VulkanDeviceProbe Function()? facts,
  Map<String, String> environment = const {},
}) => probeLlamaCppDiagnosticDevices(
  abi: abi,
  bundledBackends: modules,
  compiledBackends: compiled,
  load: load ?? (_) => true,
  registered: () => registered,
  vulkan: adapters ?? () => const DiagnosticVulkanResult(devices: [_hardware]),
  vulkanFacts: facts ?? () => const VulkanDeviceProbe.devices([]),
  cudaDependency: () => 'libcuda.so.1',
  environment: environment,
);

Map _probe(Map<String, Object?> details) => details['device_probe'] as Map;
Map _selection(Map<String, Object?> details) =>
    _probe(details)['default_selection'] as Map;
List<Map> _devices(Map<String, Object?> details) =>
    (_probe(details)['devices'] as List).cast<Map>();

void main() {
  test('confirmed loader failures complete the probe even with a filter', () {
    for (final value in ['', '99', 'invalid', '-1']) {
      final result = _llama(
        [],
        abi: Abi.linuxX64,
        modules: ['vulkan', 'cuda'],
        adapters: () => const DiagnosticVulkanResult(
          reason: 'VULKAN_LOADER_MISSING',
          missingDependency: 'libvulkan.so.1',
        ),
        load: (_) => false,
        environment: {'GGML_VK_VISIBLE_DEVICES': value},
      );
      expect(_probe(result)['status'], 'checked');
      expect(_selection(result)['reason'], 'VULKAN_LOADER_MISSING');
      expect(_probe(result)['backend_failures'], [
        containsPair('code', 'VULKAN_LOADER_MISSING'),
        containsPair('code', 'CUDA_RUNTIME_MISSING'),
      ]);
    }
  });

  test('a failed CPU module leaves the default undetermined', () {
    final result = _llama([_cuda], modules: ['cpu'], load: (_) => false);
    expect(_probe(result)['status'], 'partial');
    expect(_selection(result)['backends'], ['unknown']);
    expect(_selection(result)['devices'], isEmpty);
    expect(_devices(result).single['selected_by_default'], isFalse);
    expect(_probe(result)['backend_failures'], [
      containsPair('backend', 'cpu'),
    ]);
  });

  test('a CUDA filter and a Vulkan driver failure both have reasons', () {
    final result = _llama(
      [],
      abi: Abi.linuxX64,
      modules: ['cuda', 'vulkan'],
      adapters: () =>
          const DiagnosticVulkanResult(reason: 'VULKAN_DRIVER_UNAVAILABLE'),
      environment: {'CUDA_VISIBLE_DEVICES': '-1'},
    );
    expect(_selection(result)['backends'], ['cpu']);
    expect(nativeDiagnosticDeviceReasons(result['device_probe']), [
      'VULKAN_DRIVER_UNAVAILABLE',
      'GPU_VISIBILITY_FILTER',
    ]);
  });

  test('a Vulkan module failure explains an unregistered hardware adapter', () {
    final result = _llama(
      [],
      abi: Abi.linuxX64,
      modules: ['vulkan'],
      load: (_) => false,
    );
    expect(_probe(result)['status'], 'partial');
    expect(_devices(result).single['reason'], 'BACKEND_MODULE_LOAD_FAILED');
  });

  test('a malformed filter entry stops parsing before later indices', () {
    final loaded = <String>[];
    final result = _llama(
      [_otherVulkan],
      abi: Abi.linuxX64,
      modules: ['vulkan'],
      load: (backend) {
        loaded.add(backend);
        return true;
      },
      environment: {'GGML_VK_VISIBLE_DEVICES': '0,malformed,99'},
    );
    expect(loaded, ['vulkan']);
    expect(_selection(result)['devices'], ['Vulkan0']);
    expect(_probe(result)['gpu_reason'], isNull);
  });

  test('an out-of-range Vulkan index never loads the module', () {
    for (final adapter in [_hardware, _software]) {
      _llama(
        [],
        abi: Abi.linuxX64,
        modules: ['vulkan'],
        load: (backend) => fail('Unexpected module load: $backend'),
        adapters: () => DiagnosticVulkanResult(devices: [adapter]),
        environment: {'GGML_VK_VISIBLE_DEVICES': '99'},
      );
    }
  });

  test('invalid registry slots are replaced before entering the report', () {
    final result = _llama([
      const GgmlDeviceEntry(
        name: 'private.example',
        registry: 'CUDA',
        type: 1,
        description: 'NVIDIA L4',
      ),
    ]);
    expect(_devices(result).single['slot'], 'cuda0');
    expect(_selection(result)['devices'], ['cuda0']);
  });

  test('BLAS failure is independent of GPU usability', () {
    final result = _llama([], modules: ['blas'], load: (_) => false);
    expect(result['gpu_usability'], 'unavailable');
    expect(_probe(result)['gpu_reason'], 'BACKEND_NOT_BUNDLED');
    expect(_probe(result)['backend_failures'], [
      containsPair('backend', 'blas'),
    ]);
  });

  test(
    'Vulkan filter advice requires hardware and distinguishes bad indices',
    () {
      const filter = 'GGML_VK_VISIBLE_DEVICES';
      for (final (adapter, value, reason) in [
        (
          const DiagnosticVulkanResult(devices: [_software]),
          '',
          'VULKAN_SOFTWARE_ONLY',
        ),
        (
          const DiagnosticVulkanResult(devices: [_software]),
          '99',
          'VULKAN_SOFTWARE_ONLY',
        ),
        (
          const DiagnosticVulkanResult(reason: 'VULKAN_DRIVER_UNAVAILABLE'),
          '',
          'VULKAN_DRIVER_UNAVAILABLE',
        ),
        (
          const DiagnosticVulkanResult(devices: [_hardware]),
          '99',
          'VULKAN_FILTER_INDEX_NOT_FOUND',
        ),
      ]) {
        final result = _llama(
          [],
          abi: Abi.linuxX64,
          modules: ['vulkan'],
          adapters: () => adapter,
          environment: {filter: value},
        );
        final image = probeStableDiffusionDiagnosticDevices(
          abi: Abi.linuxX64,
          enableLogging: () {},
          count: () => 0,
          list: () => [],
          memory: (_) => null,
          vulkan: () => adapter,
          environment: {filter: value},
        );
        for (final check in [result, image]) {
          expect(_selection(check)['reason'], reason);
        }
      }
    },
  );

  test(
    'an invalid image Vulkan index explains guarded enumeration failure',
    () {
      final image = probeStableDiffusionDiagnosticDevices(
        abi: Abi.linuxX64,
        enableLogging: () {},
        count: () => -1,
        list: () => fail('unguarded enumeration must stay skipped'),
        memory: (_) => null,
        vulkan: () => const DiagnosticVulkanResult(devices: [_hardware]),
        environment: {'GGML_VK_VISIBLE_DEVICES': '99'},
      );
      expect(_probe(image)['status'], 'failed');
      expect(image['gpu_usability'], 'unknown');
      expect(_probe(image)['gpu_reason'], 'VULKAN_FILTER_INDEX_NOT_FOUND');
    },
  );

  test('Vulkan hardware hidden by a software-only filter is annotated', () {
    const softwareSlot = GgmlDeviceEntry(
      name: 'Vulkan0',
      registry: 'Vulkan',
      description: 'llvmpipe (LLVM 19.1.7, 256 bits)',
      type: 1,
    );
    final result = _llama(
      [_cuda, softwareSlot],
      abi: Abi.linuxX64,
      modules: ['cuda', 'vulkan'],
      adapters: () =>
          const DiagnosticVulkanResult(devices: [_hardware, _software]),
      environment: {'GGML_VK_VISIBLE_DEVICES': '1'},
    );
    expect(_devices(result).last, containsPair('slot', 'VulkanAdapter0'));
    expect(
      _devices(result).last,
      containsPair('reason', 'VULKAN_ADAPTER_HIDDEN_BY_FILTER'),
    );
  });

  test('failed modules and unavailable Vulkan still select CPU', () {
    for (final (module, reason) in [
      ('vulkan', 'VULKAN_DRIVER_UNAVAILABLE'),
      ('cuda', 'CUDA_RUNTIME_MISSING'),
      ('hip', 'BACKEND_MODULE_LOAD_FAILED'),
    ]) {
      final result = _llama(
        [],
        abi: Abi.linuxX64,
        modules: [module],
        adapters: () =>
            const DiagnosticVulkanResult(reason: 'VULKAN_DRIVER_UNAVAILABLE'),
        load: (_) => false,
      );
      expect(_selection(result)['backends'], ['cpu']);
      expect(_selection(result)['reason'], reason);
      expect(
        _probe(result)['status'],
        module == 'cuda' ? 'checked' : 'partial',
      );
    }
  });

  test('empty visibility filter explains the CPU default for its backend', () {
    for (final (backend, variable, value) in [
      ('vulkan', 'GGML_VK_VISIBLE_DEVICES', ''),
      ('vulkan', 'GGML_VK_VISIBLE_DEVICES', '-1'),
      ('hip', 'CUDA_VISIBLE_DEVICES', '-1'),
      ('cuda', 'CUDA_VISIBLE_DEVICES', '-1'),
      ('hip', 'HIP_VISIBLE_DEVICES', ''),
    ]) {
      final result = _llama(
        [],
        abi: Abi.linuxX64,
        modules: [backend],
        environment: {variable: value},
      );
      expect(_selection(result)['backends'], ['cpu']);
      expect(_selection(result)['reason'], 'GPU_VISIBILITY_FILTER');
      expect(_probe(result)['env_filters_set'], [variable]);
    }
  });

  test('Metal and image Vulkan explain a hidden registry', () {
    final metal = _llama(
      [],
      compiled: ['cpu', 'metal'],
      environment: {'GGML_METAL_DEVICES': '0'},
    );
    final image = probeStableDiffusionDiagnosticDevices(
      abi: Abi.linuxX64,
      enableLogging: () {},
      count: () => 0,
      list: () => [],
      memory: (_) => null,
      vulkan: () => const DiagnosticVulkanResult(devices: [_hardware]),
      environment: {'GGML_VK_VISIBLE_DEVICES': ''},
    );
    for (final result in [metal, image]) {
      expect(_selection(result)['backends'], ['cpu']);
      expect(_selection(result)['reason'], 'GPU_VISIBILITY_FILTER');
    }
  });

  test(
    'forced software Vulkan is visible and usable in both ggml runtimes',
    () {
      const environment = {'GGML_VK_VISIBLE_DEVICES': '0'};
      const slot = 'Vulkan0';
      const name = 'llvmpipe (LLVM 19.1.7, 256 bits)';
      DiagnosticVulkanResult adapters() =>
          const DiagnosticVulkanResult(devices: [_software]);
      final loaded = <String>[];
      final llama = _llama(
        [
          const GgmlDeviceEntry(
            name: slot,
            type: 1,
            registry: 'Vulkan',
            description: name,
          ),
        ],
        abi: Abi.linuxX64,
        modules: ['vulkan'],
        adapters: adapters,
        environment: environment,
        load: (backend) {
          loaded.add(backend);
          return true;
        },
      );
      final image = probeStableDiffusionDiagnosticDevices(
        abi: Abi.linuxX64,
        enableLogging: () {},
        count: () => 1,
        list: () => [
          const StableDiffusionDevice(name: slot, description: name),
        ],
        memory: (_) => null,
        vulkan: adapters,
        environment: environment,
      );
      expect(loaded, ['vulkan']);
      for (final result in [llama, image]) {
        expect(result['gpu_usability'], 'available');
        expect(_probe(result)['gpu_reason'], isNull);
        expect(_devices(result).single['type'], 'software');
        expect(_devices(result).single['usable'], isTrue);
        expect(_selection(result)['devices'], [slot]);
      }
    },
  );

  test(
    'two Vulkan drivers for a card retain the unused alias in every list',
    () {
      const radv = LiteRtLmVulkanAdapter(
        name: 'AMD Radeon (RADV)',
        deviceType: 2,
        physicalId: 'private-card-a',
      );
      const amdvlk = LiteRtLmVulkanAdapter(
        name: 'AMD Radeon (AMDVLK)',
        deviceType: 2,
        physicalId: 'private-card-a',
      );
      DiagnosticVulkanResult adapters() =>
          const DiagnosticVulkanResult(devices: [radv, amdvlk]);
      final llama = _llama(
        [
          const GgmlDeviceEntry(
            name: 'Vulkan0',
            type: 1,
            registry: 'Vulkan',
            description: 'AMD Radeon (RADV)',
          ),
        ],
        abi: Abi.linuxX64,
        modules: ['vulkan'],
        adapters: adapters,
      );
      final image = probeStableDiffusionDiagnosticDevices(
        abi: Abi.linuxX64,
        enableLogging: () {},
        count: () => 1,
        list: () => [
          const StableDiffusionDevice(
            name: 'Vulkan0',
            description: 'AMD Radeon (RADV)',
          ),
        ],
        memory: (_) => null,
        vulkan: adapters,
        environment: const {},
      );
      final lite = probeLiteRtLmDiagnosticDevices(
        abi: Abi.linuxX64,
        vulkan: adapters,
        osVersion: '',
      );
      for (final result in [llama, image, lite]) {
        expect(_devices(result), hasLength(2));
        final alias = _devices(
          result,
        ).singleWhere((d) => d['name'] == amdvlk.name);
        expect(alias['reason'], 'DUPLICATE_OF_SELECTED_DEVICE');
        expect(alias['selected_by_default'], isFalse);
        expect(result.toString(), isNot(contains('private-card-a')));
      }
    },
  );

  test(
    'matching adapter names with different physical identities remain usable',
    () {
      final details = probeLiteRtLmDiagnosticDevices(
        abi: Abi.linuxX64,
        osVersion: '',
        vulkan: () => const DiagnosticVulkanResult(
          devices: [
            LiteRtLmVulkanAdapter(
              name: 'Same GPU model',
              deviceType: 2,
              physicalId: 'device-a',
            ),
            LiteRtLmVulkanAdapter(
              name: 'Same GPU model',
              deviceType: 2,
              physicalId: 'device-b',
            ),
          ],
        ),
      );
      expect(_devices(details).map((device) => device['reason']), [null, null]);
      expect(_devices(details).map((device) => device['usable']), [true, true]);
    },
  );

  test('Metal is a generic GPU, and Intel Mac defaults to CPU', () {
    final apple = _llama([_metal]);
    expect(_selection(apple)['devices'], ['MTL0']);
    expect(_selection(apple)['backends'], ['metal']);
    expect(_devices(apple).single['type'], 'gpu');
    final intel = _llama([_metal], abi: Abi.macosX64);
    expect(_selection(intel)['backends'], ['cpu']);
    expect(_selection(intel)['reason'], 'MACOS_X64_METAL_DEFAULT_CPU');
  });

  for (final (registered, expected) in [
    ([_cuda, _vulkan], ['CUDA0']),
    ([_vulkan, _cuda], ['Vulkan1']),
    ([_cuda, _otherVulkan], ['CUDA0', 'Vulkan0']),
    ([_vulkan, _otherVulkan], ['Vulkan1', 'Vulkan0']),
    ([_integrated, _otherVulkan], ['Vulkan0']),
  ]) {
    test('auto select ${expected.join(",")} from ${registered.join(",")}', () {
      final result = _llama(registered, abi: Abi.linuxX64);
      expect(_selection(result)['devices'], expected);
      expect(_devices(result).length, registered.length);
      final observation = nativeDiagnosticObservation(
        'llama_cpp',
        'SURFACE_OBSERVED',
        details: result,
      );
      expect(
        observation['selected_gpu'],
        expected.length == 1 ? expected.single : 'multiple',
      );
      if (registered.contains(_cuda) && registered.contains(_vulkan)) {
        expect(
          _devices(
            result,
          ).singleWhere((d) => d['slot'] != expected.single)['reason'],
          'DUPLICATE_OF_SELECTED_DEVICE',
        );
        expect(result.toString(), isNot(contains('private-id')));
      }
      if (registered.contains(_cuda) && registered.contains(_otherVulkan)) {
        expect(_selection(result)['backends'], ['cuda', 'vulkan']);
        expect(observation['selected_backend'], 'multiple');
      }
    });
  }

  test(
    'module order follows production and excludes RPC, Hexagon, OpenVINO',
    () {
      final loaded = <String>[];
      final result = _llama(
        [_cuda],
        abi: Abi.linuxX64,
        modules: [
          'opencl',
          'vulkan',
          'cuda',
          'hexagon',
          'cpu',
          'blas',
          'rpc',
          'hip',
          'openvino',
        ],
        load: (backend) {
          loaded.add(backend);
          return backend != 'hip';
        },
      );
      expect(loaded, ['cpu', 'blas', 'cuda', 'hip', 'vulkan', 'opencl', 'hip']);
      expect(_probe(result)['backend_failures'], [
        {
          'backend': 'hip',
          'code': 'BACKEND_MODULE_LOAD_FAILED',
          'missing_dependency': null,
        },
      ]);
    },
  );

  test('software-only preflight skips Vulkan and reports a CPU fallback', () {
    final loaded = <String>[];
    final result = _llama(
      [],
      abi: Abi.linuxX64,
      modules: ['cpu', 'vulkan'],
      load: (backend) {
        loaded.add(backend);
        return true;
      },
      adapters: () => const DiagnosticVulkanResult(devices: [_software]),
    );
    expect(loaded, ['cpu']);
    expect(result['gpu_usability'], 'unavailable');
    expect(_probe(result)['gpu_reason'], 'VULKAN_SOFTWARE_ONLY');
    expect(_selection(result)['backends'], ['cpu']);
    expect(_devices(result).single['type'], 'software');
  });

  test('mixed Vulkan devices retain software and select the hardware slot', () {
    final result = _llama(
      [_otherVulkan, _integrated],
      abi: Abi.linuxX64,
      modules: ['vulkan'],
      adapters: () =>
          const DiagnosticVulkanResult(devices: [_software, _hardware, _intel]),
    );
    expect(
      _devices(result).map((d) => d['type']),
      containsAll(['software', 'gpu', 'integrated_gpu']),
    );
    expect(
      _devices(result).singleWhere((d) => d['type'] == 'software')['reason'],
      'VULKAN_SOFTWARE_ADAPTER_SKIPPED',
    );
    expect(_selection(result)['devices'], ['Vulkan0']);
    expect(
      _devices(
        result,
      ).where((d) => d['selected_by_default'] == true).single['slot'],
      'Vulkan0',
    );
  });

  for (final (reason, devices, expectedUsability) in [
    ('VULKAN_LOADER_MISSING', null, 'unavailable'),
    ('VULKAN_DRIVER_UNAVAILABLE', null, 'unknown'),
    (null, <LiteRtLmVulkanAdapter>[], 'unavailable'),
    (null, [_hardware], 'unavailable'),
  ]) {
    test('Vulkan preflight distinguishes ${reason ?? devices?.length}', () {
      final result = _llama(
        [],
        abi: Abi.windowsX64,
        modules: ['vulkan'],
        adapters: () => DiagnosticVulkanResult(
          devices: devices,
          reason: reason,
          missingDependency: reason == 'VULKAN_LOADER_MISSING'
              ? 'vulkan-1.dll'
              : null,
        ),
      );
      expect(result['gpu_usability'], expectedUsability);
      expect(
        _probe(result)['gpu_reason'],
        reason ??
            (devices!.isEmpty
                ? 'VULKAN_NO_HARDWARE_DEVICE'
                : 'VULKAN_DEVICE_REQUIREMENTS_NOT_MET'),
      );
      if (reason == 'VULKAN_LOADER_MISSING') {
        expect(_probe(result)['backend_failures'], [
          {
            'backend': 'vulkan',
            'code': reason,
            'missing_dependency': 'vulkan-1.dll',
          },
        ]);
      }
    });
  }

  test('Vulkan 1.1 loader cannot register an otherwise visible GPU', () {
    final result = _llama(
      [],
      abi: Abi.linuxX64,
      modules: ['cpu', 'vulkan'],
      adapters: () => const DiagnosticVulkanResult(
        devices: [_hardware],
        loaderVersion: 1 << 22 | 1 << 12,
      ),
      load: (backend) {
        expect(backend, 'cpu');
        return true;
      },
    );
    expect(_selection(result)['backends'], ['cpu']);
    expect(_selection(result)['reason'], 'VULKAN_BELOW_1_2');
  });

  test('Vulkan 1.1 refusal follows production selection', () {
    final result = _llama(
      [_otherVulkan],
      abi: Abi.linuxX64,
      facts: () => const VulkanDeviceProbe.devices([
        VulkanDeviceFacts(
          name: 'AMD Radeon RX 7900 XTX',
          deviceType: 2,
          instanceApiVersion: 1 << 22 | 3 << 12,
          apiVersion: 1 << 22 | 1 << 12,
          subgroupSize: 32,
        ),
      ]),
    );
    expect(_selection(result)['backends'], ['cpu']);
    expect(_selection(result)['reason'], 'VULKAN_BELOW_1_2');
    expect(_devices(result).single['vulkan_api_version'], '1.1');
  });

  test('missing CUDA and Adreno refusal are distinct', () {
    final cuda = _llama(
      [],
      abi: Abi.linuxX64,
      modules: ['cuda'],
      load: (_) => false,
    );
    expect(_probe(cuda)['backend_failures'], [
      {
        'backend': 'cuda',
        'code': 'CUDA_RUNTIME_MISSING',
        'missing_dependency': 'libcuda.so.1',
      },
    ]);
    final opencl = _llama([
      const GgmlDeviceEntry(
        name: 'GPUOpenCL',
        type: 1,
        registry: 'OpenCL',
        description: 'Adreno (TM) 750',
      ),
      const GgmlDeviceEntry(name: 'RPC0', type: 1, registry: 'RPC'),
    ]);
    expect(_selection(opencl)['reason'], 'OPENCL_ADRENO_750_REFUSED');
    expect(_devices(opencl).single['slot'], 'GPUOpenCL');
  });

  test('a filter distinguishes same-name Vulkan cards by loader index', () {
    const first = LiteRtLmVulkanAdapter(
      name: 'NVIDIA L4',
      deviceType: 2,
      physicalId: 'fixture-first',
    );
    const second = LiteRtLmVulkanAdapter(
      name: 'NVIDIA L4',
      deviceType: 2,
      physicalId: 'fixture-second',
    );
    final result = _llama(
      [
        const GgmlDeviceEntry(
          name: 'Vulkan0',
          type: 1,
          registry: 'Vulkan',
          description: 'NVIDIA L4',
        ),
      ],
      abi: Abi.linuxX64,
      modules: ['vulkan'],
      adapters: () => const DiagnosticVulkanResult(devices: [first, second]),
      environment: {'GGML_VK_VISIBLE_DEVICES': '1'},
    );
    expect(
      _devices(result).last,
      allOf(
        containsPair('slot', 'VulkanAdapter0'),
        containsPair('reason', 'VULKAN_ADAPTER_HIDDEN_BY_FILTER'),
      ),
    );
  });

  test('names keep common names without exposing path or identifier forms', () {
    expect(
      sanitizeNativeDiagnosticDeviceName(
        'AMD Ryzen 7 7840U w/ Radeon 780M Graphics',
      ),
      'AMD Ryzen 7 7840U w/ Radeon 780M Graphics',
    );
    expect(
      sanitizeNativeDiagnosticDeviceName('Intel® Arc™ [770]'),
      'Intel(R) Arc(TM) [770]',
    );
    for (final name in [
      'Intel(R) Arc(TM) Graphics',
      'Apple M4 Max',
      'llvmpipe (LLVM 19.1.7, 256 bits)',
      'NVIDIA GeForce RTX 4090',
      'AMD Radeon(TM) Graphics',
      'AMD Radeon(TM) Graphics w/ Radeon 780M',
    ]) {
      expect(sanitizeNativeDiagnosticDeviceName(name), name);
    }
    for (final name in [
      'NVIDIA GeForce RTX 4090/PCIe/SSE2',
      '/Users/alice/gpu',
      '550e8400-e29b-41d4-a716-446655440000',
      '0000:01:00.0',
      'deadbeef0123456789',
      'AMD GPU 1234567890',
      'AMD GPU 550e8400 e29b 41d4 a716 446655440000',
      'Vendor w/../secret',
      'AMD GPU 550e8400.e29b.41d4.a716.446655440000',
      'x.local',
      'Intel GPU gpu.example.org',
      'GPUSN-A2B4CD9876',
    ]) {
      expect(sanitizeNativeDiagnosticDeviceName(name), isNull);
    }
  });

  test('LiteRT-LM desktop policy reports only facts that can be probed', () {
    DiagnosticVulkanResult fail() => throw StateError('unexpected Vulkan');
    for (final (abi, backend, reason, usability) in [
      (Abi.macosArm64, 'gpu', 'DEVICE_PROBE_UNSUPPORTED', 'unknown'),
      (Abi.windowsX64, 'cpu', 'DEVICE_PROBE_UNSUPPORTED', 'unknown'),
      (Abi.linuxArm64, 'cpu', 'GPU_BACKEND_UNAVAILABLE_ON_ABI', 'unavailable'),
    ]) {
      final result = probeLiteRtLmDiagnosticDevices(
        abi: abi,
        vulkan: fail,
        osVersion: '14.1',
      );
      expect(_selection(result)['backends'], [backend]);
      expect(_probe(result)['gpu_reason'], reason);
      expect(result['gpu_usability'], usability);
    }
    final oldMac = probeLiteRtLmDiagnosticDevices(
      abi: Abi.macosArm64,
      vulkan: fail,
      osVersion: '13.1',
    );
    expect(_probe(oldMac)['gpu_reason'], 'MACOS_OS_TOO_OLD');
  });

  test(
    'LiteRT-LM distinguishes mixed, software, absent and unknown Vulkan',
    () {
      for (final (devices, reason, usability) in [
        ([_hardware, _software], null, 'available'),
        ([_software], 'VULKAN_SOFTWARE_ONLY', 'unavailable'),
        (<LiteRtLmVulkanAdapter>[], 'VULKAN_NO_HARDWARE_DEVICE', 'unavailable'),
        (null, 'VULKAN_LOADER_MISSING', 'unavailable'),
        (null, 'VULKAN_DRIVER_UNAVAILABLE', 'unknown'),
      ]) {
        final result = probeLiteRtLmDiagnosticDevices(
          abi: Abi.linuxX64,
          vulkan: () => DiagnosticVulkanResult(
            devices: devices,
            reason: devices == null ? reason : null,
          ),
          osVersion: '',
        );
        expect(_selection(result)['reason'], 'PLATFORM_DEFAULT_CPU');
        expect(_devices(result).length, devices?.length ?? 0);
        expect(_probe(result)['gpu_reason'], reason);
        expect(result['gpu_usability'], usability);
      }
    },
  );

  test('image probe leaves GPU unknown after guarded enumeration fails', () {
    final result = probeStableDiffusionDiagnosticDevices(
      abi: Abi.linuxX64,
      enableLogging: () {},
      count: () => -1,
      list: () =>
          throw StateError('unsafe retry after device initialization failure'),
      memory: (_) => throw StateError('unexpected GPU query'),
      vulkan: () => throw StateError('unexpected driver query'),
      environment: const {},
    );
    expect(result['gpu_usability'], 'unknown');
    expect(_probe(result)['gpu_reason'], 'DEVICE_PROBE_FAILED');
  });

  const imageMetal = StableDiffusionDevice(
    name: 'MTL0',
    description: 'Apple M4 Max',
  );
  const imageVulkan = StableDiffusionDevice(
    name: 'Vulkan0',
    description: 'Intel(R) Arc(TM) Graphics',
  );
  for (final (abi, devices, count, free, environment, backend, slots, reason)
      in [
        (
          Abi.macosArm64,
          [imageMetal],
          1,
          1024 << 20,
          <String, String>{},
          ['metal'],
          ['MTL0'],
          null,
        ),
        (
          Abi.macosArm64,
          [imageMetal],
          1,
          null,
          <String, String>{},
          ['metal'],
          ['MTL0'],
          null,
        ),
        (
          Abi.macosX64,
          [imageMetal],
          1,
          1024 << 20,
          <String, String>{},
          ['cpu'],
          <String>[],
          'MACOS_X64_METAL_DEFAULT_CPU',
        ),
        (
          Abi.linuxX64,
          [imageVulkan],
          1,
          512 << 20,
          <String, String>{},
          ['vulkan'],
          ['Vulkan0'],
          'GPU_CHOICE_DEPENDS_ON_MEMORY',
        ),
        (
          Abi.linuxX64,
          [imageVulkan],
          1,
          512 << 20,
          {'SD_VK_DEVICE': 'secret-value'},
          ['vulkan'],
          <String>[],
          'GPU_CHOICE_DEPENDS_ON_MEMORY',
        ),
        (
          Abi.linuxX64,
          [
            imageVulkan,
            const StableDiffusionDevice(name: 'Vulkan1', description: 'GPU 2'),
          ],
          2,
          1024 << 20,
          <String, String>{},
          ['vulkan'],
          <String>[],
          'GPU_CHOICE_DEPENDS_ON_MEMORY',
        ),
        (
          Abi.linuxX64,
          <StableDiffusionDevice>[],
          -2,
          null,
          <String, String>{},
          ['cpu'],
          <String>[],
          'BACKEND_NOT_BUNDLED',
        ),
        (
          Abi.linuxX64,
          <StableDiffusionDevice>[],
          0,
          null,
          <String, String>{},
          ['cpu'],
          <String>[],
          'VULKAN_SOFTWARE_ONLY',
        ),
      ]) {
    test(
      'stable diffusion selection and logging order $abi $count $free $environment',
      () {
        final calls = <String>[];
        final result = probeStableDiffusionDiagnosticDevices(
          abi: abi,
          enableLogging: () => calls.add('logging'),
          count: () {
            calls.add('count');
            return count;
          },
          list: () {
            calls.add('list');
            return devices;
          },
          memory: (index) {
            calls.add('memory');
            return free == null
                ? null
                : (
                    slot: devices[index].name,
                    integrated: abi == Abi.linuxX64,
                    total: 8 << 30,
                    free: free,
                  );
          },
          vulkan: () => const DiagnosticVulkanResult(devices: [_software]),
          environment: environment,
        );
        expect(calls.take(3), ['logging', 'count', 'list']);
        expect(_selection(result)['backends'], backend);
        expect(_selection(result)['devices'], slots);
        expect(_selection(result)['reason'], reason);
        if (environment.isNotEmpty) {
          expect(calls, isNot(contains('memory')));
          expect(_probe(result)['env_filters_set'], ['SD_VK_DEVICE']);
          expect(result.toString(), isNot(contains('secret-value')));
        }
      },
    );
  }
}
