@TestOn('vm')
library;

import 'dart:convert';
import 'dart:ffi';

import 'package:llamadart/src/backends/llama_cpp/bindings.dart' as llama;
import 'package:llamadart/src/backends/stable_diffusion/stable_diffusion_bindings.dart'
    as sd;
import 'package:llamadart/src/platform/io/mobile_runtime_devices.dart';
import 'package:test/test.dart';

const _vk12 = 1 << 22 | 2 << 12;
const _vk11 = 1 << 22 | 1 << 12;

void main() {
  group('Android Vulkan', () {
    test('handles an empty selection without inferring a cause', () {
      final fixture = _VulkanFixture([]);
      final result = fixture.probe();
      expect(result.gpu, 'unavailable');
      expect(result.devices, isEmpty);
      expect(result.limitations, ['VULKAN_NO_DEVICES']);
      expect(fixture.calls, [-1]);
    });

    test('requires both exports before invoking the driver', () {
      final fixture = _VulkanFixture([])..omitInfo = true;
      expect(fixture.probe().limitations, ['DEVICE_PROBE_UNSUPPORTED']);
      expect(fixture.calls, isEmpty);
    });

    test(
      'distinguishes missing loader, failed driver, failed info and excessive count',
      () {
        for (final (count, infoStatus, expected) in [
          (-3, 0, 'VULKAN_LOADER_MISSING'),
          (-4, 0, 'VULKAN_DRIVER_UNAVAILABLE'),
          (1, -5, 'DEVICE_PROBE_FAILED'),
          (33, 0, 'DEVICE_PROBE_FAILED'),
        ]) {
          final fixture = _VulkanFixture([])
            ..countValue = count
            ..infoStatus = infoStatus;
          final result = fixture.probe();
          expect(result.limitations, [expected]);
          expect(result.gpu, count == -3 ? 'unavailable' : 'unknown');
          expect(fixture.calls, count == 1 ? [-1, 0] : [-1]);
        }
      },
    );

    test('honors vendor refusals across the Android Vulkan route', () {
      for (final (card, reason) in [
        (
          _Vk('Adreno (TM) 750', vendor: 0x5143),
          'ANDROID_QUALCOMM_VULKAN_REFUSED',
        ),
        (
          _Vk('PowerVR G-Series', vendor: 0x1010),
          'ANDROID_IMAGINATION_VULKAN_REFUSED',
        ),
      ]) {
        final fixture = _VulkanFixture([card, _Vk('Mali-G715')]);
        final result = fixture.probe();
        expect(result.gpu, 'unavailable');
        expect(result.devices.map((device) => device.usable), [false, false]);
        expect(result.devices.map((device) => device.reason), [reason, reason]);
        expect(fixture.calls, [-1, 0, 1]);
      }
    });

    for (final (bundled, gpu) in [
      (true, 'unknown'),
      (false, 'unavailable'),
      (null, 'unknown'),
    ]) {
      test('Adreno 830 reports GPU $gpu with OpenCL bundled=$bundled', () {
        final result = _VulkanFixture([
          _Vk('Adreno (TM) 830', vendor: 0x5143),
        ]).probe(openClBundled: bundled);
        expect(result.gpu, gpu);
        expect(result.devices.single.usable, isFalse);
        expect(result.devices.single.reason, 'ANDROID_QUALCOMM_VULKAN_REFUSED');
        expect(result.canTryAdrenoOpenCl, isTrue);
      });
    }

    test('Adreno 750 rules out both Vulkan and bundled OpenCL', () {
      final result = _VulkanFixture([
        _Vk('Adreno (TM) 750', vendor: 0x5143),
      ]).probe(openClBundled: true);
      expect(result.gpu, 'unavailable');
      expect(result.devices.single.usable, isFalse);
      expect(result.limitations, [
        'ANDROID_QUALCOMM_VULKAN_REFUSED',
        'OPENCL_ADRENO_750_REFUSED',
      ]);
      expect(result.canTryAdrenoOpenCl, isFalse);
    });

    test(
      'one possible OpenCL device leaves the runtime GPU outcome unknown',
      () {
        final result = _VulkanFixture([
          _Vk('Adreno (TM) 830', vendor: 0x5143),
          _Vk('Mali-G715', api: _vk11),
        ]).probe(openClBundled: true);
        expect(result.gpu, 'unknown');
        expect(result.devices.map((device) => device.usable), [false, false]);
      },
    );

    for (final (card, reason) in [
      (_Vk('Mali-G715', api: _vk11), 'VULKAN_BELOW_1_2'),
      (
        _Vk('PowerVR DXT', vendor: 0x1010),
        'ANDROID_IMAGINATION_VULKAN_REFUSED',
      ),
    ]) {
      test('${card.name} rules out bundled OpenCL after a Vulkan refusal', () {
        final result = _VulkanFixture([card]).probe(openClBundled: true);
        expect(result.gpu, 'unavailable');
        expect(result.devices.single.reason, reason);
        expect(result.canTryAdrenoOpenCl, isFalse);
      });
    }

    for (final (count, reason) in [
      (-3, 'VULKAN_LOADER_MISSING'),
      (0, 'VULKAN_NO_DEVICES'),
    ]) {
      test('$reason leaves GPU unknown with a possible OpenCL route', () {
        for (final bundled in [true, null]) {
          final fixture = _VulkanFixture([])..countValue = count;
          final result = fixture.probe(openClBundled: bundled);
          expect(result.gpu, 'unknown');
          expect(result.limitations, [reason]);
          expect(result.devices, isEmpty);
        }
      });
    }

    test('infers the Adreno 750 OpenCL refusal only for a bundled route', () {
      final fixture = _VulkanFixture([
        _Vk('Turnip Adreno 750', vendor: 0x5143),
      ]);
      expect(fixture.probe().limitations, isEmpty);
      final withOpenCl = fixture.probe(openClBundled: true);
      expect(withOpenCl.gpu, 'available');
      expect(withOpenCl.limitations, ['OPENCL_ADRENO_750_REFUSED']);
      expect(fixture.lookups.toSet(), {
        'llama_dart_vulkan_get_device_count',
        'llama_dart_vulkan_get_device_info',
      });
    });

    test('requires Vulkan 1.2 from both the driver and loader', () {
      for (final card in [
        _Vk('Mali-G715', api: _vk11),
        _Vk('Mali-G715', loader: _vk11),
      ]) {
        final result = _VulkanFixture([card]).probe();
        final device = result.devices.single;
        expect(device.usable, isFalse);
        expect(device.reason, 'VULKAN_BELOW_1_2');
        expect(device.vulkanApiVersion, card.api == _vk11 ? '1.1' : '1.2');
        expect(
          device.vulkanLoaderVersion,
          card.loader == _vk11 ? '1.1' : '1.2',
        );
        expect(result.gpu, 'unavailable');
      }
    });

    test('a reported software device is distinct from an empty selection', () {
      final software = _Vk('SwiftShader', type: 4);
      final only = _VulkanFixture([software]).probe();
      final mixed = _VulkanFixture([software, _Vk('Mali-G715')]).probe();
      expect(only.limitations, ['VULKAN_SOFTWARE_ONLY']);
      expect(only.devices.single.type, 'software');
      expect(only.gpu, 'unavailable');
      expect(mixed.gpu, 'available');
      expect(mixed.limitations, ['VULKAN_SOFTWARE_DEVICE']);
    });

    test('reports the Mali subgroup cap only on eligible affected devices', () {
      final result = _VulkanFixture([
        _Vk('Immortalis-G715', subgroup: 16),
        _Vk('Mali-G715', subgroup: 8),
        _Vk('Mali-G925', subgroup: 32),
        _Vk('Mali-G610', subgroup: 0),
        _Vk('PowerVR G-Series', subgroup: 16),
      ]).probe();
      expect(result.limitations, ['ANDROID_MALI_SUBGROUP_PROMPT_CAP']);
      expect(result.devices.map((device) => device.reason), [
        'ANDROID_MALI_SUBGROUP_PROMPT_CAP',
        null,
        null,
        null,
        null,
      ]);
      expect(result.devices.first.name, 'Immortalis-G715');
      expect(
        result.devices.map((device) => device.selectedByDefault),
        everyElement(false),
      );
    });

    test(
      'does not mark hardware usable without a verified bundled backend',
      () {
        for (final (bundled, gpu, reason) in [
          (false, 'unavailable', 'VULKAN_BACKEND_NOT_BUNDLED'),
          (null, 'unknown', 'VULKAN_BACKEND_UNVERIFIED'),
        ]) {
          final result = _VulkanFixture([
            _Vk('Mali-G715'),
          ]).probe(vulkanBundled: bundled);
          expect(result.gpu, gpu);
          expect(result.devices.single.usable, bundled);
          expect(result.limitations, [reason]);
        }
      },
    );

    test('filters driver strings, identifiers and out-of-grammar versions', () {
      final result = _VulkanFixture([
        _Vk('GPU /data/app/private'),
        _Vk('GPU 7F6A6C50-E293-4102-8BE8-F9D05B516BE6'),
        _Vk('Immortalis-G715\n'),
        _Vk('PowerVR GPU', api: 1 << 22 | 1023 << 12),
      ]).probe();
      final [path, uuid, multiline, version] = result.devices;
      expect([path.name, uuid.name, multiline.name], everyElement(isNull));
      expect(version.name, 'PowerVR GPU');
      expect(version.vulkanApiVersion, isNull);
      final wire = jsonEncode(
        result.devices.map((device) => device.toJson()).toList(),
      );
      expect(wire, isNot(contains('/data/app/')));
      expect(wire, isNot(contains('7F6A6C50')));
    });
  });

  group('Physical iOS llama.cpp Metal', () {
    test('requires both exports and leaves native logging alone', () {
      const exports = [
        'llama_dart_gpu_device_count',
        'llama_dart_gpu_device_get_info',
      ];
      for (final missing in exports) {
        final fixture = _LlamaMetalFixture([])..missing = missing;
        final result = fixture.probe();
        expect(result.gpu, 'unknown');
        expect(result.devices, isEmpty);
        expect(result.limitations, ['DEVICE_PROBE_UNSUPPORTED']);
        expect(fixture.calls, isEmpty);
      }
      final fixture = _LlamaMetalFixture([_Metal('MTL0', 'Apple A18 Pro GPU')]);
      final result = fixture.probe();
      expect(fixture.lookups, exports);
      expect(fixture.calls, [-1, 0]);
      expect(result.limitations, isEmpty);
      expect(result.gpu, 'available');
      expect(result.devices.single.toJson(), {
        'slot': 'MTL0',
        'backend': 'metal',
        'name': 'Apple A18 Pro GPU',
        'type': 'gpu',
        'usable': true,
        'selected_by_default': true,
        'reason': null,
        'memory_total_bytes': 8192,
        'memory_free_bytes': 32,
        'vulkan_api_version': null,
        'vulkan_loader_version': null,
      });
    });

    test('distinguishes missing backend, no GPU and query failures', () {
      for (final (count, gpu, code) in [
        (-1, 'unavailable', 'METAL_BACKEND_UNAVAILABLE'),
        (-2, 'unavailable', 'METAL_NO_DEVICES'),
        (0, 'unavailable', 'METAL_NO_DEVICES'),
        (-3, 'unknown', 'DEVICE_PROBE_FAILED'),
        (-4, 'unknown', 'DEVICE_PROBE_FAILED'),
        (-5, 'unknown', 'DEVICE_PROBE_FAILED'),
        (33, 'unknown', 'DEVICE_PROBE_FAILED'),
      ]) {
        final fixture = _LlamaMetalFixture([])..countValue = count;
        final result = fixture.probe();
        expect(result.gpu, gpu, reason: 'count=$count');
        expect(result.limitations, [code], reason: 'count=$count');
        expect(result.devices, isEmpty);
        expect(fixture.calls, [-1]);
      }
    });

    test('bounds fields and prefers a discrete GPU on a complete probe', () {
      final result = _LlamaMetalFixture([
        _Metal('MTL0', 'Apple A18 Pro GPU', type: 2),
        _Metal('MTL1', 'GPU /private/path', total: 1 << 51, free: 0),
      ]).probe();
      expect(result.limitations, isEmpty);
      final [integrated, discrete] = result.devices;
      expect(integrated.type, 'integrated_gpu');
      expect(integrated.selectedByDefault, isFalse);
      expect(discrete.type, 'gpu');
      expect(discrete.selectedByDefault, isTrue);
      expect(discrete.name, isNull);
      expect(discrete.memoryTotalBytes, isNull);
      expect(discrete.memoryFreeBytes, isNull);
      expect(jsonEncode(discrete.toJson()), isNot(contains('/private/path')));
    });

    test(
      'rejects unusable rows and leaves partial results without a default',
      () {
        final rejected = [
          _Metal('', 'Empty slot GPU'),
          _Metal('Vulkan0', 'Wrong backend GPU'),
          _Metal('MTL1', 'Invalid type GPU', type: 87),
          _Metal('MTL2', 'Failed read GPU', status: -4),
        ];
        final missing = _LlamaMetalFixture(rejected).probe();
        expect(missing.gpu, 'unknown');
        expect(missing.devices, isEmpty);
        expect(missing.limitations, ['DEVICE_PROBE_FAILED']);

        final partial = _LlamaMetalFixture([
          _Metal('MTL0', 'Apple A18 Pro GPU', type: 2),
          _Metal('MTL0', 'Duplicate GPU'),
          ...rejected,
        ]).probe();
        expect(partial.gpu, 'available');
        expect(partial.limitations, ['DEVICE_PROBE_FAILED']);
        expect(partial.devices.single.slot, 'MTL0');
        expect(partial.devices.single.selectedByDefault, isFalse);
      },
    );
  });

  group('Stable Diffusion Metal', () {
    test(
      'uses only guarded copy-out queries, with bounded memory and slots',
      () {
        final fixture = _MetalFixture([
          _Metal('MTL0', 'Apple A18 GPU', type: 2, free: 4096),
          _Metal('MTL1', 'GPU /private/path', total: 1 << 51, free: 0),
        ]);
        final result = fixture.probe();
        final [first, second] = result.devices;
        expect(result.gpu, 'available');
        expect(result.limitations, isEmpty);
        expect(first.name, 'Apple A18 GPU');
        expect(first.memoryTotalBytes, 8192);
        expect(first.memoryFreeBytes, 4096);
        expect(first.selectedByDefault, isFalse);
        expect(first.type, 'integrated_gpu');
        expect(second.name, isNull);
        expect(second.memoryTotalBytes, isNull);
        expect(second.memoryFreeBytes, isNull);
        expect(second.selectedByDefault, isTrue);
        expect(result.devices.map((device) => device.slot), ['MTL0', 'MTL1']);
        expect(fixture.calls, ['enable log', -1, 0, 1]);
        expect(fixture.lookups, [
          'sd_dart_gpu_device_count',
          'sd_dart_gpu_device_memory',
          'sd_dart_log_enable',
        ]);
      },
    );

    test(
      'an incomplete probe has no default slot and ignores invalid or stale rows',
      () {
        final fixture = _MetalFixture([
          _Metal('MTL0', 'Apple A18 GPU', type: 2),
          _Metal('MTL0', 'Duplicate GPU'),
          _Metal('MTL1\n', 'Invalid GPU'),
          _Metal('MTL2', 'Unknown GPU', type: 87),
          _Metal('MTL3', 'Failed GPU', status: -4),
        ]);
        final result = fixture.probe();
        expect(result.devices.single.slot, 'MTL0');
        expect(result.devices.single.selectedByDefault, isFalse);
        expect(result.limitations, ['DEVICE_PROBE_FAILED']);
      },
    );

    test(
      'empty, failed, excessive or incomplete exports do not report success',
      () {
        final missing = _MetalFixture([])..omitMemory = true;
        expect(missing.probe().limitations, ['DEVICE_PROBE_UNSUPPORTED']);
        expect(missing.calls, isEmpty);
        final missingRecorder = _MetalFixture([])..omitLog = true;
        expect(missingRecorder.probe().limitations, [
          'DEVICE_PROBE_UNSUPPORTED',
        ]);
        expect(missingRecorder.calls, isEmpty);
        for (final (count, gpu, code) in [
          (0, 'unavailable', 'METAL_NO_DEVICES'),
          (-4, 'unknown', 'DEVICE_PROBE_FAILED'),
          (33, 'unknown', 'DEVICE_PROBE_FAILED'),
        ]) {
          final fixture = _MetalFixture([])..countValue = count;
          final result = fixture.probe();
          expect(result.gpu, gpu);
          expect(result.limitations, [code]);
          expect(result.devices, isEmpty);
          expect(fixture.calls, ['enable log', -1]);
        }
      },
    );
  });
}

final class _Vk {
  _Vk(
    this.name, {
    this.type = 1,
    this.vendor = 0,
    this.subgroup = 32,
    this.api = _vk12,
    this.loader = _vk12,
  });
  final String name;
  final int type, vendor, subgroup, api, loader;
}

final class _VulkanFixture {
  _VulkanFixture(this.devices);
  final List<_Vk> devices;
  final calls = <int>[];
  final lookups = <String>[];
  bool omitInfo = false;
  int? countValue;
  int infoStatus = 0;

  MobileSetupDeviceProbe probe({
    bool? vulkanBundled = true,
    bool? openClBundled = false,
  }) {
    final count = NativeCallable<Int32 Function()>.isolateLocal(() {
      calls.add(-1);
      return countValue ?? devices.length;
    }, exceptionalReturn: -4);
    final info =
        NativeCallable<
          Int32 Function(Int32, Pointer<llama.llama_dart_vulkan_device_info>)
        >.isolateLocal((
          int index,
          Pointer<llama.llama_dart_vulkan_device_info> out,
        ) {
          calls.add(index);
          if (infoStatus != 0) return infoStatus;
          final card = devices[index];
          out.ref
            ..device_type = card.type
            ..vendor_id = card.vendor
            ..api_version = card.api
            ..instance_api_version = card.loader
            ..subgroup_size = card.subgroup;
          _write(out.ref.device_name, card.name);
          return 0;
        }, exceptionalReturn: -4);
    try {
      return probeMobileVulkan(
        (name) {
          lookups.add(name);
          return switch (name) {
            'llama_dart_vulkan_get_device_count' => count.nativeFunction,
            'llama_dart_vulkan_get_device_info' when !omitInfo =>
              info.nativeFunction,
            'llama_dart_vulkan_get_device_info' => throw ArgumentError(
              'private symbol error',
            ),
            _ => throw StateError('Unexpected native lookup $name'),
          };
        },
        vulkanBundled: vulkanBundled,
        openClBundled: openClBundled,
      );
    } finally {
      info.close();
      count.close();
    }
  }
}

final class _Metal {
  _Metal(
    this.slot,
    this.name, {
    this.type = 1,
    this.total = 8192,
    this.free = 32,
    this.status = 0,
  });
  final String slot, name;
  final int type, total, free, status;
}

final class _LlamaMetalFixture {
  _LlamaMetalFixture(this.devices);

  final List<_Metal> devices;
  final calls = <int>[];
  final lookups = <String>[];
  String? missing;
  int? countValue;

  MobileSetupDeviceProbe probe() {
    final count = NativeCallable<Int32 Function()>.isolateLocal(() {
      calls.add(-1);
      return countValue ?? devices.length;
    }, exceptionalReturn: -5);
    final info =
        NativeCallable<
          Int32 Function(Int32, Pointer<llama.llama_dart_gpu_device_info>)
        >.isolateLocal((
          int index,
          Pointer<llama.llama_dart_gpu_device_info> out,
        ) {
          calls.add(index);
          if (out.ref.struct_size != 344) return -3;
          final card = devices[index];
          if (card.status != 0) return card.status;
          out.ref
            ..type = card.type
            ..total_bytes = card.total
            ..free_bytes = card.free;
          _write(out.ref.name, card.slot);
          _write(out.ref.description, card.name);
          return 0;
        }, exceptionalReturn: -5);
    try {
      return probeMobileLlamaMetal((name) {
        lookups.add(name);
        if (name == missing) throw ArgumentError('private symbol error');
        return switch (name) {
          'llama_dart_gpu_device_count' => count.nativeFunction,
          'llama_dart_gpu_device_get_info' => info.nativeFunction,
          _ => throw StateError('Unexpected native lookup $name'),
        };
      });
    } finally {
      info.close();
      count.close();
    }
  }
}

final class _MetalFixture {
  _MetalFixture(this.devices);
  final List<_Metal> devices;
  final calls = <Object>[];
  final lookups = <String>[];
  bool omitMemory = false;
  bool omitLog = false;
  int? countValue;

  MobileSetupDeviceProbe probe() {
    final enableLog = NativeCallable<Void Function()>.isolateLocal(() {
      calls.add('enable log');
    });
    final count = NativeCallable<Int32 Function()>.isolateLocal(() {
      calls.add(-1);
      return countValue ?? devices.length;
    }, exceptionalReturn: -4);
    final info =
        NativeCallable<
          Int32 Function(Int32, Pointer<sd.sd_dart_gpu_device_memory_t>)
        >.isolateLocal((
          int index,
          Pointer<sd.sd_dart_gpu_device_memory_t> out,
        ) {
          calls.add(index);
          final card = devices[index];
          if (card.status != 0) return card.status;
          out.ref
            ..type = card.type
            ..total_bytes = card.total
            ..free_bytes = card.free;
          _write(out.ref.name, card.slot);
          _write(out.ref.description, card.name);
          return 0;
        }, exceptionalReturn: -4);
    try {
      return probeMobileImageMetal((name) {
        lookups.add(name);
        return switch (name) {
          'sd_dart_gpu_device_count' => count.nativeFunction,
          'sd_dart_gpu_device_memory' when !omitMemory => info.nativeFunction,
          'sd_dart_log_enable' when !omitLog => enableLog.nativeFunction,
          'sd_dart_gpu_device_memory' ||
          'sd_dart_log_enable' => throw ArgumentError('private symbol error'),
          _ => throw StateError('Unexpected native lookup $name'),
        };
      });
    } finally {
      enableLog.close();
      info.close();
      count.close();
    }
  }
}

void _write(Array<Char> buffer, String value) {
  final bytes = utf8.encode(value);
  for (final (index, byte) in bytes.indexed) {
    buffer[index] = byte;
  }
  buffer[bytes.length] = 0;
}
