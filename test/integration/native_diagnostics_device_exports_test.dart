@TestOn('vm && (mac-os || linux)')
@Tags(['local-only'])
library;

import 'dart:ffi';
import 'dart:io';

import 'package:llamadart/src/platform/io/native_diagnostics.dart';
import 'package:llamadart/src/platform/io/native_diagnostics_devices_probe.dart';
import 'package:test/test.dart';

void main() {
  late Directory scratch;
  setUpAll(
    () => scratch = Directory.systemTemp.createTempSync(
      'doctor-devices-exports-',
    ),
  );
  tearDownAll(() => scratch.deleteSync(recursive: true));

  Future<DynamicLibrary> fixture(String name, List<String> flags) async {
    final output =
        '${scratch.path}/$name${Platform.isMacOS ? '.dylib' : '.so'}';
    final result = await Process.run('cc', [
      Platform.isMacOS ? '-dynamiclib' : '-shared',
      '-fPIC',
      for (final flag in flags) '-D$flag',
      'test/fixtures/native_diagnostics_device_exports.c',
      '-o',
      output,
    ]);
    expect(result.exitCode, 0, reason: '${result.stderr}');
    return DynamicLibrary.open(output);
  }

  for (final (abi, missingCore) in [
    (Abi.windowsX64, false),
    (Abi.windowsArm64, false),
    (Abi.linuxX64, false),
    (Abi.linuxX64, true),
  ]) {
    test(
      'device registry uses split exports for $abi, core absent=$missingCore',
      () async {
        final core = await fixture('registry-${abi}_$missingCore', [
          'REGISTRY',
        ]);
        final base = await fixture('properties-${abi}_$missingCore', [
          'PROPERTIES',
        ]);
        final probe = probeNativeDiagnosticDevices(
          'llama_cpp',
          const NativeDiagnosticTarget('', '', []),
          abi,
          primary: missingCore ? core : null,
          wrapper: null,
          ggmlCore: missingCore ? null : core,
          ggmlBase: base,
          compiledBackends: const [],
        );
        final result = nativeDiagnosticObservation(
          'llama_cpp',
          'SURFACE_OBSERVED',
          details: probe,
        );
        expect(result['selected_gpu'], 'CUDA0');
        final devices = (probe['device_probe'] as Map)['devices'] as List;
        expect(devices, hasLength(2));
        expect(devices.first['memory_total_bytes'], 2048);
        expect(devices.last['reason'], 'DUPLICATE_OF_SELECTED_DEVICE');
        expect(result.toString(), isNot(contains('private-card-id')));
      },
    );
  }

  test(
    'native module loading and Vulkan adapters use the declared entry points',
    () async {
      final core = await fixture('vulkan-registry', ['REGISTRY']);
      final base = await fixture('vulkan-properties', ['PROPERTIES']);
      final vulkan = await fixture('loader', ['VULKAN']);
      final module = File('${scratch.path}/libggml-vulkan.so')..createSync();
      final opened = <String>[];
      final details = probeNativeDiagnosticDevices(
        'llama_cpp',
        NativeDiagnosticTarget(
          '',
          '',
          [],
          backendFiles: {
            'vulkan': [module.path],
          },
        ),
        Abi.linuxX64,
        primary: null,
        wrapper: null,
        ggmlCore: core,
        ggmlBase: base,
        compiledBackends: const [],
        openLibrary: (name) {
          opened.add(name);
          return vulkan;
        },
      );
      expect(opened, ['libvulkan.so.1']);
      final probe = details['device_probe'] as Map;
      expect(probe['available_backends'], contains('vulkan'));
      expect(probe['backend_failures'], isEmpty);
      final adapters = probe['devices'] as List;
      expect(
        adapters.singleWhere(
          (d) => d['name'] == 'Fixture GPU (other driver)',
        )['reason'],
        'DUPLICATE_OF_SELECTED_DEVICE',
      );
    },
  );

  test(
    'native CUDA failure finds a missing runtime library after the driver opens',
    () async {
      final core = await fixture('no-cuda', ['REGISTRY', 'EMPTY_REGISTRY']);
      final module = File('${scratch.path}/libggml-cuda.so')..createSync();
      final opened = <String>[];
      final details = probeNativeDiagnosticDevices(
        'llama_cpp',
        NativeDiagnosticTarget(
          '',
          '',
          [],
          backendFiles: {
            'cuda': [module.path],
          },
        ),
        Abi.linuxX64,
        primary: null,
        wrapper: null,
        ggmlCore: core,
        ggmlBase: null,
        compiledBackends: const [],
        openLibrary: (name) {
          opened.add(name);
          if (name == 'libcuda.so.1') return core;
          throw ArgumentError(
            'libcudart.so.12: cannot open shared object file: No such file or directory',
          );
        },
      );
      expect(opened, ['libcuda.so.1', module.path]);
      expect((details['device_probe'] as Map)['backend_failures'], [
        {
          'backend': 'cuda',
          'code': 'CUDA_RUNTIME_MISSING',
          'missing_dependency': 'libcudart.so.12',
        },
      ]);
    },
  );

  test(
    'native HIP failure explains the CPU default when ROCm is absent',
    () async {
      final core = await fixture('no-hip', ['REGISTRY', 'EMPTY_REGISTRY']);
      final module = File('${scratch.path}/libggml-hip.so')..createSync();
      final details = probeNativeDiagnosticDevices(
        'llama_cpp',
        NativeDiagnosticTarget(
          '',
          '',
          [],
          backendFiles: {
            'hip': [module.path],
          },
        ),
        Abi.linuxX64,
        primary: null,
        wrapper: null,
        ggmlCore: core,
        ggmlBase: null,
        compiledBackends: const [],
        openLibrary: (_) => throw ArgumentError(
          'libamdhip64.so.6: cannot open shared object file: No such file or directory',
        ),
      );
      final probe = details['device_probe'] as Map;
      expect(probe['backend_failures'], [
        {
          'backend': 'hip',
          'code': 'ROCM_RUNTIME_MISSING',
          'missing_dependency': 'libamdhip64.so.6',
        },
      ]);
      expect(probe['default_selection'], containsPair('backends', ['cpu']));
      expect(
        probe['default_selection'],
        containsPair('reason', 'ROCM_RUNTIME_MISSING'),
      );
      expect(isNativeDiagnosticDeviceProbe(probe), isTrue);
    },
  );

  test('native image probe mutes logging before listing devices', () async {
    final image = await fixture('image', ['IMAGE']);
    final result = probeNativeDiagnosticDevices(
      'stable_diffusion',
      const NativeDiagnosticTarget('', '', []),
      Abi.macosArm64,
      primary: image,
      wrapper: image,
      ggmlCore: null,
      ggmlBase: null,
      compiledBackends: const [],
    );
    expect((result['device_probe'] as Map)['devices'], [
      containsPair('slot', 'MTL0'),
    ]);
  });
}
